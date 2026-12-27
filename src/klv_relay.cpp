// See klv_relay.h.
#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <winsock2.h>
#include <ws2tcpip.h>
#else
#include <arpa/inet.h>
#include <netdb.h>
#include <sys/select.h>
#include <sys/socket.h>
#include <unistd.h>
#endif
#include "klv_relay.h"

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstring>
#include <mutex>
#include <thread>

namespace klv {
namespace {

constexpr size_t TS = 188;
constexpr size_t DATAGRAM = 7 * TS;
constexpr uint64_t KLV_EVERY = 9000;   // of the 90 kHz clock: ten times a second at most

uint32_t crc32mpeg(const uint8_t* p, size_t n) {
    uint32_t c = 0xFFFFFFFFu;
    for (size_t i = 0; i < n; ++i) {
        c ^= static_cast<uint32_t>(p[i]) << 24;
        for (int b = 0; b < 8; ++b) c = (c & 0x80000000u) ? (c << 1) ^ 0x04C11DB7u : c << 1;
    }
    return c;
}

int pidOf(const uint8_t* p) { return ((p[1] & 0x1F) << 8) | p[2]; }
bool unitStart(const uint8_t* p) { return (p[1] & 0x40) != 0; }

// Where the payload starts, or TS when the packet has none.
size_t payload(const uint8_t* p) {
    const int afc = (p[3] >> 4) & 3;
    if (afc == 1) return 4;
    if (afc == 3) return std::min<size_t>(TS, 5 + p[4]);
    return TS;
}

// The section a PSI packet starts, when it is whole inside this one packet.
bool section(const uint8_t* p, size_t& at, size_t& len) {
    if (!unitStart(p)) return false;
    size_t o = payload(p);
    if (o >= TS) return false;
    at = o + 1 + p[o];   // pointer_field
    if (at + 3 > TS) return false;
    len = 3 + (((p[at + 1] & 0x0F) << 8) | p[at + 2]);
    return len >= 12 && at + len <= TS;
}

}  // namespace

void Injector::readPat(const uint8_t* p) {
    size_t at, len;
    if (!section(p, at, len) || p[at] != 0x00) return;
    for (size_t i = at + 8; i + 4 <= at + len - 4; i += 4) {
        const int program = (p[i] << 8) | p[i + 1];
        if (program != 0) { pmtPid_ = ((p[i + 2] & 0x1F) << 8) | p[i + 3]; return; }
    }
}

// The program map with one more stream. false: leave the packet as it is.
bool Injector::rewritePmt(const uint8_t* p, std::vector<uint8_t>& out) {
    size_t at, len;
    if (!section(p, at, len) || p[at] != 0x02) return false;
    const size_t info = ((p[at + 10] & 0x0F) << 8) | p[at + 11];
    for (size_t i = at + 12 + info; i + 5 <= at + len - 4; i += 5 + (((p[i + 3] & 0x0F) << 8) | p[i + 4])) {
        const uint8_t type = p[i];
        const int pid = ((p[i + 1] & 0x1F) << 8) | p[i + 2];
        if (type == 0x1B || type == 0x24 || type == 0x02) videoPid_ = pid;   // H.264, H.265, MPEG-2
        if (pid == KLV_PID) return false;
    }
    // stream_type 0x06 (private PES), registration descriptor 'KLVA': the
    // asynchronous KLV of MISB ST 1402
    const uint8_t entry[] = { 0x06, static_cast<uint8_t>(0xE0 | (KLV_PID >> 8)), static_cast<uint8_t>(KLV_PID & 0xFF),
                              0xF0, 0x06, 0x05, 0x04, 'K', 'L', 'V', 'A' };
    std::vector<uint8_t> s(p + at, p + at + len - 4);
    s.insert(s.end(), entry, entry + sizeof entry);
    const size_t body = s.size() + 4 - 3;
    s[1] = static_cast<uint8_t>((s[1] & 0xF0) | (body >> 8));
    s[2] = static_cast<uint8_t>(body & 0xFF);
    const uint32_t crc = crc32mpeg(s.data(), s.size());
    for (int sh = 24; sh >= 0; sh -= 8) s.push_back(static_cast<uint8_t>(crc >> sh));
    if (at + s.size() > TS) return false;   // would need a second packet
    uint8_t q[TS];
    std::memset(q, 0xFF, TS);
    std::memcpy(q, p, at);
    std::memcpy(q + at, s.data(), s.size());
    out.insert(out.end(), q, q + TS);
    return true;
}

void Injector::addKlv(uint64_t pts, std::vector<uint8_t>& out) {
    std::vector<uint8_t> pes = { 0x00, 0x00, 0x01, 0xBD };   // private_stream_1
    const size_t plen = 3 + 5 + klv_.size();
    if (plen > 0xFFFF) return;
    pes.push_back(static_cast<uint8_t>(plen >> 8));
    pes.push_back(static_cast<uint8_t>(plen & 0xFF));
    pes.push_back(0x84);   // data_alignment_indicator: a KLV packet starts here
    pes.push_back(0x80);   // PTS only
    pes.push_back(0x05);
    pes.push_back(static_cast<uint8_t>(0x21 | ((pts >> 29) & 0x0E)));
    pes.push_back(static_cast<uint8_t>(pts >> 22));
    pes.push_back(static_cast<uint8_t>(0x01 | ((pts >> 14) & 0xFE)));
    pes.push_back(static_cast<uint8_t>(pts >> 7));
    pes.push_back(static_cast<uint8_t>(0x01 | ((pts << 1) & 0xFE)));
    pes.insert(pes.end(), klv_.begin(), klv_.end());

    for (size_t off = 0; off < pes.size();) {
        const size_t left = pes.size() - off;
        const size_t take = std::min<size_t>(left, TS - 4);
        uint8_t q[TS];
        std::memset(q, 0xFF, TS);
        q[0] = 0x47;
        q[1] = static_cast<uint8_t>((off == 0 ? 0x40 : 0x00) | (KLV_PID >> 8));
        q[2] = static_cast<uint8_t>(KLV_PID & 0xFF);
        const size_t stuff = TS - 4 - take;
        q[3] = static_cast<uint8_t>((stuff ? 0x30 : 0x10) | (cc_++ & 0x0F));
        if (stuff) {   // an adaptation field of stuff bytes fills the packet
            q[4] = static_cast<uint8_t>(stuff - 1);
            if (stuff > 1) q[5] = 0x00;
        }
        std::memcpy(q + TS - take, pes.data() + off, take);
        out.insert(out.end(), q, q + TS);
        off += take;
    }
}

std::vector<uint8_t> Injector::process(const uint8_t* data, size_t n) {
    bool whole = n > 0 && n % TS == 0;
    for (size_t i = 0; whole && i < n; i += TS) whole = data[i] == 0x47;
    if (!whole) return std::vector<uint8_t>(data, data + n);
    std::vector<uint8_t> out;
    out.reserve(n + 2 * TS);
    for (size_t i = 0; i < n; i += TS) {
        const uint8_t* p = data + i;
        const int pid = pidOf(p);
        if (pid == 0) readPat(p);
        else if (pid == pmtPid_ && rewritePmt(p, out)) { announced_ = true; continue; }
        else if (pid == videoPid_ && unitStart(p) && announced_ && !klv_.empty()) {
            const size_t o = payload(p);
            if (o + 14 <= TS && p[o] == 0 && p[o + 1] == 0 && p[o + 2] == 1 && (p[o + 7] & 0x80)) {
                const uint8_t* t = p + o + 9;
                const uint64_t pts = (static_cast<uint64_t>(t[0] & 0x0E) << 29) | (static_cast<uint64_t>(t[1]) << 22) |
                                     (static_cast<uint64_t>(t[2] & 0xFE) << 14) | (static_cast<uint64_t>(t[3]) << 7) |
                                     (static_cast<uint64_t>(t[4]) >> 1);
                if (!haveLast_ || pts - lastPts_ >= KLV_EVERY || pts < lastPts_) {
                    addKlv(pts, out);
                    haveLast_ = true;
                    lastPts_ = pts;
                }
            }
        }
        out.insert(out.end(), p, p + TS);
    }
    return out;
}

// ------------------------------------------------------------------ sockets
namespace {
#ifdef _WIN32
using sock_t = SOCKET;
const sock_t BAD = INVALID_SOCKET;
void closeSock(sock_t s) { closesocket(s); }
#else
using sock_t = int;
const sock_t BAD = -1;
void closeSock(sock_t s) { ::close(s); }
#endif
// Metadata this old is not repeated: the jet has gone or the game has stopped.
constexpr auto STALE = std::chrono::seconds(3);
}  // namespace

struct Relay {
    sock_t in = BAD, out = BAD;
    sockaddr_in dest{};
    std::atomic<bool> running{ true };
    std::mutex mx;
    std::string packet;
    std::chrono::steady_clock::time_point at{};
    std::thread th;

    void run() {
        Injector inj;
        std::vector<uint8_t> buf(65536);
        while (running) {
            fd_set fds;
            FD_ZERO(&fds);
            FD_SET(in, &fds);
            timeval tv{ 0, 100000 };
            if (select(static_cast<int>(in) + 1, &fds, nullptr, nullptr, &tv) <= 0) continue;
            const auto got = recv(in, reinterpret_cast<char*>(buf.data()), static_cast<int>(buf.size()), 0);
            if (got <= 0) continue;
            {
                std::lock_guard<std::mutex> lk(mx);
                inj.set(std::chrono::steady_clock::now() - at < STALE ? packet : std::string());
            }
            const std::vector<uint8_t> o = inj.process(buf.data(), static_cast<size_t>(got));
            for (size_t off = 0; off < o.size(); off += DATAGRAM) {
                const size_t k = std::min(DATAGRAM, o.size() - off);
                sendto(out, reinterpret_cast<const char*>(o.data() + off), static_cast<int>(k), 0,
                       reinterpret_cast<const sockaddr*>(&dest), sizeof dest);
            }
        }
    }
};

namespace {
// A UDP port on 127.0.0.1 that nothing holds right now (0: none). Whoever is
// to listen there binds it a moment later.
int freePort() {
    const sock_t s = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
    if (s == BAD) return 0;
    sockaddr_in a{};
    a.sin_family = AF_INET;
    a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    socklen_t len = sizeof a;
    const bool ok = bind(s, reinterpret_cast<sockaddr*>(&a), sizeof a) == 0 &&
                    getsockname(s, reinterpret_cast<sockaddr*>(&a), &len) == 0;
    closeSock(s);
    return ok ? ntohs(a.sin_port) : 0;
}
}  // namespace

Relay* open(const std::string& host, int& port, int ttl, const std::string& iface, int& localPort, std::string& err) {
#ifdef _WIN32
    WSADATA wd;
    WSAStartup(MAKEWORD(2, 2), &wd);
#endif
    if (port == 0) port = freePort();
    addrinfo hints{}, *res = nullptr;
    hints.ai_family = AF_INET;
    hints.ai_socktype = SOCK_DGRAM;
    if (port < 1 || port > 65535 || getaddrinfo(host.c_str(), std::to_string(port).c_str(), &hints, &res) != 0 || !res) {
        err = "no address for " + host;
        return nullptr;
    }
    Relay* r = new Relay;
    std::memcpy(&r->dest, res->ai_addr, sizeof r->dest);
    freeaddrinfo(res);
    r->in = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
    r->out = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
    sockaddr_in local{};
    local.sin_family = AF_INET;
    local.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    socklen_t len = sizeof local;
    if (r->in == BAD || r->out == BAD || bind(r->in, reinterpret_cast<sockaddr*>(&local), sizeof local) != 0 ||
        getsockname(r->in, reinterpret_cast<sockaddr*>(&local), &len) != 0) {
        err = "no socket";
        if (r->in != BAD) closeSock(r->in);
        if (r->out != BAD) closeSock(r->out);
        delete r;
        return nullptr;
    }
    localPort = ntohs(local.sin_port);
    const int big = 4 * 1024 * 1024;   // a key frame arrives in one burst
    setsockopt(r->in, SOL_SOCKET, SO_RCVBUF, reinterpret_cast<const char*>(&big), sizeof big);
    setsockopt(r->out, SOL_SOCKET, SO_SNDBUF, reinterpret_cast<const char*>(&big), sizeof big);
#ifdef _WIN32
    const DWORD hops = static_cast<DWORD>(ttl);
#else
    const int hops = ttl;
#endif
    setsockopt(r->out, IPPROTO_IP, IP_MULTICAST_TTL, reinterpret_cast<const char*>(&hops), sizeof hops);
    in_addr from{};
    if (!iface.empty() && inet_pton(AF_INET, iface.c_str(), &from) == 1)
        setsockopt(r->out, IPPROTO_IP, IP_MULTICAST_IF, reinterpret_cast<const char*>(&from), sizeof from);
    r->th = std::thread([r] { r->run(); });
    return r;
}

void set(Relay* r, const std::string& packet) {
    std::lock_guard<std::mutex> lk(r->mx);
    r->packet = packet;
    r->at = std::chrono::steady_clock::now();
}

void close(Relay* r) {
    r->running = false;
    if (r->th.joinable()) r->th.join();
    closeSock(r->in);
    closeSock(r->out);
    delete r;
}

}  // namespace klv
