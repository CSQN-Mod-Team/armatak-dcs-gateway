// armatak_sadl.dll -- Lua C module (require "armatak_sadl") for DCS World.
//
// Puts CAS 9-lines from ArmaTAK into the A-10C II SADL, with no radio
// check-in, and reports the pilot's WILCO/CANTCO back.
//
//   * A background thread receives UDP datagrams (ArmaTAK's cas_request JSON)
//     into a queue. Lua drains it from onSimulationFrame, so every call into
//     DCS code happens on the simulation thread.
//   * The jet's SADL device is found through CockpitBase's cockpit context
//     (device id 32) and checked against avSADL's exported vtable entries.
//   * Messages are handed to the exported avSADL::parseIncomingMsg, the same
//     entry the SADL uses for traffic from the net.
//   * WILCO/CANTCO: optional hook on the exported avSADL::processWilcoCantco
//     (patch-and-replay); otherwise Lua polls Wilco_Cntco_Avaiable.
// Every call into DCS is wrapped in SEH: a bad guess logs an error instead of
// taking the game down.
#define WIN32_LEAN_AND_MEAN
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <atomic>
#include <cstdarg>
#include <cstdint>
#include <cstdio>
#include <cmath>
#include <cstring>
#include <deque>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#include "../recon/edstr.h"
#include "../recon/lua51.h"

extern "C" __declspec(dllimport) void lua_rawseti(lua_State*, int, int);
extern "C" __declspec(dllimport) const char* luaL_optlstring(lua_State*, int, const char*, size_t*);
extern "C" __declspec(dllimport) void* lua_newuserdata(lua_State*, size_t);
extern "C" __declspec(dllimport) void lua_pushcclosure(lua_State*, lua_CFunction, int);
extern "C" __declspec(dllimport) int lua_setmetatable(lua_State*, int);
static constexpr int kLuaRegistryIndex = -10000;  // LUA_REGISTRYINDEX (Lua 5.1)

// ------------------------------------------------------------------ logging
static FILE* g_log = nullptr;
static std::mutex g_logMx;

static void logf(const char* fmt, ...) {
    std::lock_guard<std::mutex> lk(g_logMx);
    if (!g_log) return;
    SYSTEMTIME t; GetLocalTime(&t);
    fprintf(g_log, "%02d:%02d:%02d.%03d ", t.wHour, t.wMinute, t.wSecond, t.wMilliseconds);
    va_list ap; va_start(ap, fmt); vfprintf(g_log, fmt, ap); va_end(ap);
    fputc('\n', g_log); fflush(g_log);
}

// Link 16 marker (src/l16.cpp) logs through here.
void l16_logf(const char* fmt, ...) {
    char buf[1024];
    va_list ap; va_start(ap, fmt); vsnprintf(buf, sizeof buf, fmt, ap); va_end(ap);
    logf("%s", buf);
}
#ifndef ARMATAK_VIDEO_ONLY
void l16_open(lua_State* L);
void l16_unhook();
#endif
void proc_open(lua_State* L);    // video_proc.cpp
void proc_stop_all();
void rt_register(lua_State* L);  // rt_capture.cpp

// ------------------------------------------------------------------ UDP
// One shared queue. The gateway socket (start/stop) tags its datagrams
// "gateway"; named link listeners (listen/unlisten) tag theirs with their name.
struct Datagram { std::string data; std::string from; std::string via; ULONGLONG at; };
static std::mutex g_qMx;
static std::deque<Datagram> g_queue;
static SOCKET g_sock = INVALID_SOCKET;
static std::thread g_rx;
static std::atomic<bool> g_running{false};
static constexpr size_t kMaxQueue = 256;

static void rxLoop(SOCKET s, std::string via, std::atomic<bool>* running) {
    std::vector<char> buf(65536);
    while (*running) {
        sockaddr_in from{}; int fl = sizeof from;
        int n = recvfrom(s, buf.data(), (int)buf.size(), 0, (sockaddr*)&from, &fl);
        if (n == SOCKET_ERROR) {
            if (!*running) break;
            int e = WSAGetLastError();
            if (e == WSAETIMEDOUT || e == WSAECONNRESET || e == WSAEMSGSIZE) continue;
            logf("recvfrom error %d on %s", e, via.c_str());
            Sleep(100);
            continue;
        }
        char ip[64] = {}; inet_ntop(AF_INET, &from.sin_addr, ip, sizeof ip);
        std::lock_guard<std::mutex> lk(g_qMx);
        if (g_queue.size() >= kMaxQueue) g_queue.pop_front();
        g_queue.push_back({std::string(buf.data(), n), std::string(ip) + ":" + std::to_string(ntohs(from.sin_port)), via, GetTickCount64()});
    }
}

// start(bind_host, port) -> true | nil, err
static int l_start(lua_State* L) {
    const char* host = luaL_optlstring(L, 1, "127.0.0.1", nullptr);
    int port = (int)luaL_optnumber(L, 2, 17200);
    if (g_running) { lua_pushboolean(L, 1); return 1; }
    WSADATA wd; WSAStartup(MAKEWORD(2, 2), &wd);
    g_sock = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
    if (g_sock == INVALID_SOCKET) { lua_pushnil(L); lua_pushstring(L, "socket() failed"); return 2; }
    DWORD tmo = 500; setsockopt(g_sock, SOL_SOCKET, SO_RCVTIMEO, (const char*)&tmo, sizeof tmo);
    sockaddr_in a{}; a.sin_family = AF_INET; a.sin_port = htons((u_short)port);
    if (inet_pton(AF_INET, host, &a.sin_addr) != 1) { closesocket(g_sock); g_sock = INVALID_SOCKET; lua_pushnil(L); lua_pushstring(L, "bad bind address"); return 2; }
    if (bind(g_sock, (sockaddr*)&a, sizeof a) == SOCKET_ERROR) {
        int e = WSAGetLastError();
        closesocket(g_sock); g_sock = INVALID_SOCKET;
        lua_pushnil(L);
        char m[64]; snprintf(m, sizeof m, "bind failed (%d)", e); lua_pushstring(L, m); return 2;
    }
    g_running = true;
    g_rx = std::thread(rxLoop, g_sock, std::string("gateway"), &g_running);
    logf("listening on udp %s:%d", host, port);
    lua_pushboolean(L, 1);
    return 1;
}

// ------------------------------------------------------------------ link listeners
// Named UDP listeners for the datalink inputs (CoT multicast, and add-on inputs).
struct Listener {
    std::string name;
    SOCKET s = INVALID_SOCKET;
    std::thread th;
    std::atomic<bool> running{false};
};
static std::mutex g_lMx;
static std::vector<std::unique_ptr<Listener>> g_listeners;

static void stopListener(Listener& l) {
    l.running = false;
    if (l.s != INVALID_SOCKET) { closesocket(l.s); l.s = INVALID_SOCKET; }
    if (l.th.joinable()) l.th.join();
}

// Every local IPv4 address, for joining a multicast group on all interfaces
// (INADDR_ANY lets Windows pick one, often a VPN adapter).
static std::vector<in_addr> localIPv4() {
    std::vector<in_addr> out;
    char host[256] = {};
    if (gethostname(host, sizeof host) != 0) return out;
    addrinfo hints{}; hints.ai_family = AF_INET;
    addrinfo* res = nullptr;
    if (getaddrinfo(host, nullptr, &hints, &res) != 0) return out;
    for (addrinfo* p = res; p; p = p->ai_next) out.push_back(((sockaddr_in*)p->ai_addr)->sin_addr);
    freeaddrinfo(res);
    in_addr lo; lo.s_addr = htonl(INADDR_LOOPBACK); out.push_back(lo);
    return out;
}

static bool isLoopback(const char* s) {
    in_addr a{};
    return inet_pton(AF_INET, s, &a) == 1 && (ntohl(a.s_addr) >> 24) == 127;
}

// listen(name, bind_host, port [, mcast_group [, iface]]) -> true, info | nil, err
// With a group, binds 0.0.0.0:port (shared, SO_REUSEADDR) and joins the group
// on `iface`, or on every local IPv4 interface when iface is nil/"".
// A loopback bind_host and iface together stay on this PC: the offline tests
// listen that way, so Windows Firewall never asks about a new test program.
static int l_listen(lua_State* L) {
    std::string name = luaL_checklstring(L, 1, nullptr);
    const char* host = luaL_optlstring(L, 2, "0.0.0.0", nullptr);
    int port = (int)luaL_checknumber(L, 3);
    const char* group = luaL_optlstring(L, 4, "", nullptr);
    const char* iface = luaL_optlstring(L, 5, "", nullptr);
    std::lock_guard<std::mutex> lk(g_lMx);
    for (auto it = g_listeners.begin(); it != g_listeners.end();) {
        if ((*it)->name != name) { ++it; continue; }
        if ((*it)->running) { lua_pushboolean(L, 1); lua_pushstring(L, "already listening"); return 2; }
        // L6: a stopped listener of the same name (its thread ended) is cleared
        // before the new one, so send_from and unlisten see only one.
        stopListener(**it); it = g_listeners.erase(it);
    }
    WSADATA wd; WSAStartup(MAKEWORD(2, 2), &wd);
    SOCKET s = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
    if (s == INVALID_SOCKET) { lua_pushnil(L); lua_pushstring(L, "socket() failed"); return 2; }
    BOOL yes = TRUE; setsockopt(s, SOL_SOCKET, SO_REUSEADDR, (const char*)&yes, sizeof yes);
    DWORD tmo = 500; setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, (const char*)&tmo, sizeof tmo);
    int rcv = 1 << 20; setsockopt(s, SOL_SOCKET, SO_RCVBUF, (const char*)&rcv, sizeof rcv);
    sockaddr_in a{}; a.sin_family = AF_INET; a.sin_port = htons((u_short)port);
    const bool thisPc = isLoopback(host) && isLoopback(iface);
    const char* bindHost = *group && !thisPc ? "0.0.0.0" : host;
    auto fail = [&](const char* what) {
        int e = WSAGetLastError(); closesocket(s);
        char m[96]; snprintf(m, sizeof m, "%s (%d)", what, e);
        lua_pushnil(L); lua_pushstring(L, m); return 2;
    };
    if (inet_pton(AF_INET, bindHost, &a.sin_addr) != 1) { closesocket(s); lua_pushnil(L); lua_pushstring(L, "bad bind address"); return 2; }
    if (bind(s, (sockaddr*)&a, sizeof a) == SOCKET_ERROR) return fail("bind failed");
    std::string info = std::string(bindHost) + ":" + std::to_string(port);
    if (*group) {
        ip_mreq mr{};
        if (inet_pton(AF_INET, group, &mr.imr_multiaddr) != 1) { closesocket(s); lua_pushnil(L); lua_pushstring(L, "bad multicast group"); return 2; }
        std::vector<in_addr> ifs;
        if (*iface) {
            in_addr ia{};
            if (inet_pton(AF_INET, iface, &ia) != 1) { closesocket(s); lua_pushnil(L); lua_pushstring(L, "bad interface address"); return 2; }
            ifs.push_back(ia);
        } else {
            ifs = localIPv4();
        }
        int joined = 0;
        info += " group " + std::string(group) + " on";
        for (auto& ia : ifs) {
            mr.imr_interface = ia;
            if (setsockopt(s, IPPROTO_IP, IP_ADD_MEMBERSHIP, (const char*)&mr, sizeof mr) == 0) {
                char ip[64] = {}; inet_ntop(AF_INET, &ia, ip, sizeof ip);
                info += std::string(" ") + ip; ++joined;
            }
        }
        if (!joined) return fail("IP_ADD_MEMBERSHIP failed on every interface");
    }
    auto l = std::make_unique<Listener>();
    l->name = name; l->s = s; l->running = true;
    l->th = std::thread(rxLoop, s, name, &l->running);
    g_listeners.push_back(std::move(l));
    logf("link listener %s: udp %s", name.c_str(), info.c_str());
    lua_pushboolean(L, 1); lua_pushstring(L, info.c_str());
    return 2;
}

// send_from(name, host, port, data) -> true | nil, err
// Sends through listener `name`'s own socket, so the datagram's source port
// is that listener's port (for add-on outputs whose peer only accepts
// datagrams from the port it sends to). Unicast only.
static int l_send_from(lua_State* L) {
    std::string name = luaL_checklstring(L, 1, nullptr);
    const char* host = luaL_checklstring(L, 2, nullptr);
    int port = (int)luaL_checknumber(L, 3);
    size_t n = 0; const char* data = luaL_checklstring(L, 4, &n);
    sockaddr_in a{}; a.sin_family = AF_INET; a.sin_port = htons((u_short)port);
    if (inet_pton(AF_INET, host, &a.sin_addr) != 1) { lua_pushnil(L); lua_pushstring(L, "bad address"); return 2; }
    std::lock_guard<std::mutex> lk(g_lMx);
    for (auto& l : g_listeners) {
        if (l->name != name || !l->running || l->s == INVALID_SOCKET) continue;
        if (sendto(l->s, data, (int)n, 0, (sockaddr*)&a, sizeof a) == SOCKET_ERROR) {
            char m[48]; snprintf(m, sizeof m, "sendto failed (%d)", WSAGetLastError());
            lua_pushnil(L); lua_pushstring(L, m); return 2;
        }
        lua_pushboolean(L, 1); return 1;
    }
    lua_pushnil(L); lua_pushstring(L, "no listener");
    return 2;
}

// unlisten(name) -- stop one listener; unlisten() stops them all.
static int l_unlisten(lua_State* L) {
    const char* name = luaL_optlstring(L, 1, "", nullptr);
    std::lock_guard<std::mutex> lk(g_lMx);
    for (auto it = g_listeners.begin(); it != g_listeners.end();) {
        if (!*name || (*it)->name == name) { stopListener(**it); logf("link listener %s stopped", (*it)->name.c_str()); it = g_listeners.erase(it); }
        else ++it;
    }
    return 0;
}

static void stopGateway() {
    if (!g_running) return;
    g_running = false;
    if (g_sock != INVALID_SOCKET) { closesocket(g_sock); g_sock = INVALID_SOCKET; }
    if (g_rx.joinable()) g_rx.join();
}

static void stopRx() {  // gateway and every link listener
    {
        std::lock_guard<std::mutex> lk(g_lMx);
        for (auto& l : g_listeners) stopListener(*l);
        g_listeners.clear();
    }
    stopGateway();
}

static int l_stop(lua_State*) { stopGateway(); logf("listener stopped"); return 0; }

// poll() -> { {data=..., from=..., via=..., age_s=...}, ... }
// age_s: seconds since the datagram reached the socket.
static int l_poll(lua_State* L) {
    std::deque<Datagram> q;
    { std::lock_guard<std::mutex> lk(g_qMx); q.swap(g_queue); }
    lua_createtable(L, (int)q.size(), 0);
    int i = 1;
    ULONGLONG now = GetTickCount64();
    for (auto& d : q) {
        lua_createtable(L, 0, 4);
        lua_pushlstring(L, d.data.data(), d.data.size()); lua_setfield(L, -2, "data");
        lua_pushstring(L, d.from.c_str()); lua_setfield(L, -2, "from");
        lua_pushstring(L, d.via.c_str()); lua_setfield(L, -2, "via");
        lua_pushnumber(L, (now - d.at) / 1000.0); lua_setfield(L, -2, "age_s");
        lua_rawseti(L, -2, i++);
    }
    return 1;
}

// send(host, port, data) -> true | nil, err
static int l_send(lua_State* L) {
    const char* host = luaL_checklstring(L, 1, nullptr);
    int port = (int)luaL_checknumber(L, 2);
    size_t n = 0; const char* data = luaL_checklstring(L, 3, &n);
    SOCKET s = g_sock;
    bool own = false;
    if (s == INVALID_SOCKET) {
        WSADATA wd; WSAStartup(MAKEWORD(2, 2), &wd);
        s = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP); own = true;
    }
    sockaddr_in a{}; a.sin_family = AF_INET; a.sin_port = htons((u_short)port);
    if (inet_pton(AF_INET, host, &a.sin_addr) != 1) { if (own) closesocket(s); lua_pushnil(L); lua_pushstring(L, "bad address"); return 2; }
    int r = sendto(s, data, (int)n, 0, (sockaddr*)&a, sizeof a);
    if (own) closesocket(s);
    if (r == SOCKET_ERROR) { lua_pushnil(L); lua_pushstring(L, "sendto failed"); return 2; }
    lua_pushboolean(L, 1);
    return 1;
}

// ------------------------------------------------------------------ link sender
// send_to(host, port, data [, iface [, ttl]]) -> count | nil, err
// Like send(), for the datalink outputs. For a multicast host the datagram
// goes out on `iface` (local IPv4), or on every local interface when iface is
// nil/"" (Windows would otherwise pick one, often a VPN adapter); multicast
// loopback stays on so ATAK/WinTAK on this PC sees it. Returns how many
// sends succeeded.
static SOCKET g_out = INVALID_SOCKET;
static std::mutex g_outMx;

static int l_send_to(lua_State* L) {
    const char* host = luaL_checklstring(L, 1, nullptr);
    int port = (int)luaL_checknumber(L, 2);
    size_t n = 0; const char* data = luaL_checklstring(L, 3, &n);
    const char* iface = luaL_optlstring(L, 4, "", nullptr);
    int ttl = (int)luaL_optnumber(L, 5, 1);
    sockaddr_in a{}; a.sin_family = AF_INET; a.sin_port = htons((u_short)port);
    if (inet_pton(AF_INET, host, &a.sin_addr) != 1) { lua_pushnil(L); lua_pushstring(L, "bad address"); return 2; }
    std::lock_guard<std::mutex> lk(g_outMx);
    if (g_out == INVALID_SOCKET) {
        WSADATA wd; WSAStartup(MAKEWORD(2, 2), &wd);
        g_out = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
        if (g_out == INVALID_SOCKET) { lua_pushnil(L); lua_pushstring(L, "socket() failed"); return 2; }
    }
    bool mcast = (ntohl(a.sin_addr.s_addr) >> 28) == 0xE;
    int sent = 0;
    if (!mcast) {
        if (sendto(g_out, data, (int)n, 0, (sockaddr*)&a, sizeof a) != SOCKET_ERROR) ++sent;
    } else {
        DWORD t = (DWORD)ttl; setsockopt(g_out, IPPROTO_IP, IP_MULTICAST_TTL, (const char*)&t, sizeof t);
        DWORD loop = 1; setsockopt(g_out, IPPROTO_IP, IP_MULTICAST_LOOP, (const char*)&loop, sizeof loop);
        std::vector<in_addr> ifs;
        if (*iface) {
            in_addr ia{};
            if (inet_pton(AF_INET, iface, &ia) != 1) { lua_pushnil(L); lua_pushstring(L, "bad interface address"); return 2; }
            ifs.push_back(ia);
        } else {
            for (auto& ia : localIPv4()) if (ntohl(ia.s_addr) != INADDR_LOOPBACK) ifs.push_back(ia);
        }
        for (auto& ia : ifs) {
            if (setsockopt(g_out, IPPROTO_IP, IP_MULTICAST_IF, (const char*)&ia, sizeof ia) != 0) continue;
            if (sendto(g_out, data, (int)n, 0, (sockaddr*)&a, sizeof a) != SOCKET_ERROR) ++sent;
        }
    }
    if (!sent) {
        char m[48]; snprintf(m, sizeof m, "sendto failed (%d)", WSAGetLastError());
        lua_pushnil(L); lua_pushstring(L, m); return 2;
    }
    lua_pushnumber(L, sent);
    return 1;
}

// ------------------------------------------------------------------ CoT decoder
static void setNum(lua_State* L, const char* k, double v) { lua_pushnumber(L, v); lua_setfield(L, -2, k); }
static void setStr(lua_State* L, const char* k, const std::string& v) { lua_pushlstring(L, v.data(), v.size()); lua_setfield(L, -2, k); }

// --- protobuf (TAK protocol v1: bf 01 bf + TakMessage)
struct Pb { const uint8_t* p; size_t n; size_t i = 0; bool bad = false; };
static uint64_t pbVarint(Pb& b) {
    uint64_t v = 0; int s = 0;
    while (b.i < b.n && s < 64) {
        uint8_t c = b.p[b.i++]; v |= (uint64_t)(c & 0x7f) << s; s += 7;
        if (c < 0x80) return v;
    }
    b.bad = true; return 0;
}
struct PbField { uint32_t f = 0, wt = 0; uint64_t v = 0; const uint8_t* p = nullptr; size_t n = 0; };
static bool pbNext(Pb& b, PbField& o) {
    if (b.bad || b.i >= b.n) return false;
    uint64_t key = pbVarint(b); if (b.bad) return false;
    o.f = (uint32_t)(key >> 3); o.wt = (uint32_t)(key & 7); o.p = nullptr; o.n = 0; o.v = 0;
    switch (o.wt) {
    case 0: o.v = pbVarint(b); break;
    case 1: if (b.n - b.i < 8) { b.bad = true; return false; } o.p = b.p + b.i; o.n = 8; b.i += 8; break;
    case 2: { uint64_t len = pbVarint(b); if (b.bad || len > b.n - b.i) { b.bad = true; return false; }
              o.p = b.p + b.i; o.n = (size_t)len; b.i += (size_t)len; break; }
    case 5: if (b.n - b.i < 4) { b.bad = true; return false; } o.p = b.p + b.i; o.n = 4; b.i += 4; break;
    default: b.bad = true; return false;
    }
    return !b.bad;
}
static double pbDouble(const PbField& f) { double d; memcpy(&d, f.p, 8); return d; }

// takproto_decode(datagram) -> table | nil, err
//   { type, uid, how, access, lat, lon, hae, ce, le, send_ms, start_ms,
//     stale_ms, callsign, detail = "<xmlDetail>",
//     group_name, group_role, takv = true, speed (m/s), course (deg) }
static int l_takproto_decode(lua_State* L) {
    size_t n = 0; const uint8_t* d = (const uint8_t*)luaL_checklstring(L, 1, &n);
    if (n < 4 || d[0] != 0xbf || d[1] != 0x01 || d[2] != 0xbf) { lua_pushnil(L); lua_pushstring(L, "not TAK protocol v1"); return 2; }
    Pb top{d + 3, n - 3}; PbField f; const uint8_t* ev = nullptr; size_t evn = 0;
    while (pbNext(top, f)) if (f.f == 2 && f.wt == 2) { ev = f.p; evn = f.n; }
    if (!ev) { lua_pushnil(L); lua_pushstring(L, top.bad ? "bad protobuf" : "no CotEvent"); return 2; }
    lua_createtable(L, 0, 16);
    Pb e{ev, evn};
    while (pbNext(e, f)) {
        if (f.wt == 2) {
            std::string s((const char*)f.p, f.n);
            switch (f.f) {
            case 1: setStr(L, "type", s); break;
            case 2: setStr(L, "access", s); break;
            case 5: setStr(L, "uid", s); break;
            case 9: setStr(L, "how", s); break;
            case 15: {
                Pb dt{f.p, f.n}; PbField g;
                while (pbNext(dt, g)) {
                    if (g.f == 1 && g.wt == 2) setStr(L, "detail", std::string((const char*)g.p, g.n));
                    else if (g.f == 2 && g.wt == 2) {      // Contact { endpoint=1, callsign=2 }
                        Pb c{g.p, g.n}; PbField h;
                        while (pbNext(c, h)) if (h.f == 2 && h.wt == 2) setStr(L, "callsign", std::string((const char*)h.p, h.n));
                    }
                    else if (g.f == 3 && g.wt == 2) {      // Group { name=1, role=2 }: an ATAK/WinTAK client
                        Pb c{g.p, g.n}; PbField h;
                        while (pbNext(c, h)) {
                            if (h.f == 1 && h.wt == 2) setStr(L, "group_name", std::string((const char*)h.p, h.n));
                            else if (h.f == 2 && h.wt == 2) setStr(L, "group_role", std::string((const char*)h.p, h.n));
                        }
                    }
                    else if (g.f == 6 && g.wt == 2) {      // Takv: sent by TAK clients only
                        lua_pushboolean(L, 1); lua_setfield(L, -2, "takv");
                    }
                    else if (g.f == 7 && g.wt == 2) {      // Track { speed=1 (m/s), course=2 (deg) }
                        Pb c{g.p, g.n}; PbField h;
                        while (pbNext(c, h)) {
                            if (h.f == 1 && h.wt == 1) setNum(L, "speed", pbDouble(h));
                            else if (h.f == 2 && h.wt == 1) setNum(L, "course", pbDouble(h));
                        }
                    }
                }
                break;
            }
            default: break;
            }
        } else if (f.wt == 1) {
            static const char* names[] = {"lat", "lon", "hae", "ce", "le"};
            if (f.f >= 10 && f.f <= 14) setNum(L, names[f.f - 10], pbDouble(f));
        } else if (f.wt == 0) {
            if (f.f == 6) setNum(L, "send_ms", (double)f.v);
            else if (f.f == 7) setNum(L, "start_ms", (double)f.v);
            else if (f.f == 8) setNum(L, "stale_ms", (double)f.v);
        }
    }
    if (e.bad) { lua_settop(L, -2); lua_pushnil(L); lua_pushstring(L, "bad CotEvent"); return 2; }
    return 1;
}

// ------------------------------------------------------------------ DCS exports
static const char* kSym_binding = "?binding_context@cockpit@@YAPEAVccCockpitContext@1@XZ";
static const char* kSym_sadlVft = "??_7avSADL@A10C@cockpit@@6BccContextRelatedObject@2@@";
static const char* kSym_sadlUpdate = "?update@avSADL@A10C@cockpit@@UEAAXXZ";
static const char* kSym_parse = "?parseIncomingMsg@avSADL@A10C@cockpit@@AEAAXAEBV?$basic_string@D@ed@@@Z";
static const char* kSym_joined = "?getIsJoined@avSADL@A10C@cockpit@@QEBA_NXZ";
static const char* kSym_wilcoAvail = "?Wilco_Cntco_Avaiable@avSADL@A10C@cockpit@@QEBA_NXZ";
static const char* kSym_ownTN = "?getOwnTN@avSADL@A10C@cockpit@@QEAA?AV?$basic_string@D@ed@@XZ";
static const char* kSym_wilco = "?processWilcoCantco@avSADL@A10C@cockpit@@QEAAX_N@Z";
static constexpr int kSadlDeviceId = 32;  // A-10C(II) Cockpit\Scripts\devices.lua: devices["SADL"]

static FARPROC a10(const char* sym) {
    HMODULE m = GetModuleHandleA("Cockpit_A10C.dll");
    return m ? GetProcAddress(m, sym) : nullptr;
}

static void* g_sadl = nullptr;
static thread_local bool t_injecting = false;  // inject() is calling parseIncomingMsg (tap skips it)

// MSVC x64 RTTI: vtable[-1] -> CompleteObjectLocator {sig, off, cdOff,
// typeDesc rva, classHierarchy rva, self rva}; hierarchy {sig, attr, numBases,
// baseArray rva}; base descriptor {typeDesc rva, ...}; TypeDescriptor name at
// +0x10 (".?AVavSADL@A10C@cockpit@@"). True if the object's class is `name` or
// derives from it -- the A-10C II uses subclasses defined in Cockpit_A10C_2.
static bool derivesFrom(void** vt, const char* name) {
    const uint32_t* col = (const uint32_t*)vt[-1];
    if (col[0] != 1) return false;                 // x64 COL signature
    const char* base = (const char*)col - col[5];  // module base via pSelf rva
    const uint32_t* chd = (const uint32_t*)(base + col[4]);
    uint32_t n = chd[2];
    if (n > 64) return false;
    const uint32_t* arr = (const uint32_t*)(base + chd[3]);
    for (uint32_t i = 0; i < n; ++i) {
        const uint32_t* bcd = (const uint32_t*)(base + arr[i]);
        const char* nm = base + bcd[0] + 0x10;
        if (strcmp(nm, name) == 0) return true;
    }
    return false;
}
static bool derivesFromSadl(void** vt) { return derivesFrom(vt, ".?AVavSADL@A10C@cockpit@@"); }

// Most-derived class name of a polymorphic object, e.g. "avTGP_Interface".
static bool classNameSeh(const void* obj, char* out, size_t n) {
    __try {
        void** vt = *(void***)obj;
        const uint32_t* col = (const uint32_t*)vt[-1];
        if (col[0] != 1) return false;
        const char* base = (const char*)col - col[5];
        const char* nm = base + col[3] + 0x10;       // ".?AVname@ns@@"
        if (strncmp(nm, ".?AV", 4) == 0) nm += 4;
        size_t i = 0;
        for (; nm[i] && nm[i] != '@' && i + 1 < n; ++i) out[i] = nm[i];
        out[i] = 0;
        return i > 0;
    } __except (EXCEPTION_EXECUTE_HANDLER) { return false; }
}

// Reads device[id] from the active cockpit context and checks it is a SADL.
// 0 ok, >0 reason.
static int findSadlSeh(void* (*binding)(), void* vft, void* upd, void** out) {
    __try {
        char* ctx = (char*)binding();
        if (!ctx) return 1;
        void** begin = *(void***)(ctx + 0x30);
        void** end = *(void***)(ctx + 0x38);
        if ((size_t)(end - begin) <= (size_t)kSadlDeviceId) return 2;
        void* dev = begin[kSadlDeviceId];
        if (!dev) return 3;
        void** vt = *(void***)dev;
        if (vt == vft) { *out = dev; return 0; }
        for (int i = 0; i < 48; ++i)
            if (vt[i] == upd) { *out = dev; return 0; }
        if (derivesFromSadl(vt)) { *out = dev; return 0; }
        return 4;
    } __except (EXCEPTION_EXECUTE_HANDLER) { return 5; }
}

static bool readDevice32Seh(void* (*binding)(), void** obj, void** vptr) {
    __try {
        char* ctx = (char*)binding();
        if (!ctx) return false;
        void** begin = *(void***)(ctx + 0x30);
        void** end = *(void***)(ctx + 0x38);
        if ((size_t)(end - begin) <= (size_t)kSadlDeviceId) return false;
        *obj = begin[kSadlDeviceId];
        *vptr = *obj ? *(void**)*obj : nullptr;
        return true;
    } __except (EXCEPTION_EXECUTE_HANDLER) { return false; }
}

// find_sadl() -> true, changed | nil, reason
// Cheap: the hook calls it on every poll tick while a SADL is in use, because
// a death, respawn or slot change in multiplayer builds a new cockpit without
// a simulation stop, and the old object is freed. `changed` is true when the
// SADL is not the one found last time; the log notes only changes.
static void* g_sadlLogged = nullptr;
static int l_find_sadl(lua_State* L) {
    static const char* why[] = {"ok", "no cockpit context", "device list too short", "no device 32",
                                "device 32 is not a SADL (not an A-10C?)", "exception"};
    HMODULE cb = GetModuleHandleA("CockpitBase.dll");
    auto binding = cb ? (void* (*)())GetProcAddress(cb, kSym_binding) : nullptr;
    void* vft = (void*)a10(kSym_sadlVft);
    void* upd = (void*)a10(kSym_sadlUpdate);
    g_sadl = nullptr;
    if (!binding || !vft || !upd) { lua_pushnil(L); lua_pushstring(L, "A-10C cockpit not loaded"); return 2; }
    void* dev = nullptr;
    int r = findSadlSeh(binding, vft, upd, &dev);
    if (r == 4 || r == 5) {
        // RTTI check failed or faulted. Fall back to the device-id contract
        // (devices.lua: SADL = 32) when device 32's vtable lives in the A-10C II
        // cockpit module, as seen on 2.9.30 (Cockpit_A10C_2.dll+0xbda28).
        HMODULE a2 = GetModuleHandleA("Cockpit_A10C_2.dll");
        void* d = nullptr; void* vp = nullptr;
        if (a2 && readDevice32Seh(binding, &d, &vp) && d) {
            HMODULE owner = nullptr;
            if (GetModuleHandleExA(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
                                   (LPCSTR)vp, &owner) && owner == a2) {
                if (d != g_sadlLogged)
                    logf("find_sadl: RTTI check %s; using device 32 by module (vptr %p)", r == 4 ? "no match" : "faulted", vp);
                dev = d; r = 0;
            }
        }
    }
    if (r == 0) {
        bool changed = dev != g_sadlLogged;
        if (changed) logf("find_sadl: SADL at %p%s", dev, g_sadlLogged ? " (changed)" : "");
        g_sadl = g_sadlLogged = dev;
        lua_pushboolean(L, 1); lua_pushboolean(L, changed); return 2;
    }
    g_sadlLogged = nullptr;
    lua_pushnil(L); lua_pushstring(L, why[r]);
    return 2;
}

static int callBoolSeh(bool (*f)(void*), void* self) {
    __try { return f(self) ? 1 : 0; } __except (EXCEPTION_EXECUTE_HANDLER) { return -1; }
}
static bool callStrSeh(void (*f)(void*, EdStr*), void* self, EdStr* out) {
    __try { f(self, out); return true; } __except (EXCEPTION_EXECUTE_HANDLER) { return false; }
}

// state() -> { joined=bool, wilco_available=bool, own_tn=string } | nil
static int l_state(lua_State* L) {
    if (!g_sadl) { lua_pushnil(L); return 1; }
    auto joined = (bool (*)(void*))a10(kSym_joined);
    auto wilco = (bool (*)(void*))a10(kSym_wilcoAvail);
    auto tn = (void (*)(void*, EdStr*))a10(kSym_ownTN);
    lua_createtable(L, 0, 3);
    if (joined) { int v = callBoolSeh(joined, g_sadl); if (v >= 0) { lua_pushboolean(L, v); lua_setfield(L, -2, "joined"); } }
    if (wilco) { int v = callBoolSeh(wilco, g_sadl); if (v >= 0) { lua_pushboolean(L, v); lua_setfield(L, -2, "wilco_available"); } }
    if (tn) { EdStr s; if (callStrSeh(tn, g_sadl, &s)) { lua_pushstring(L, s.str().c_str()); lua_setfield(L, -2, "own_tn"); } }
    return 1;
}

static bool parseSeh(void (*f)(void*, const EdStr&), void* self, const EdStr& s) {
    __try { f(self, s); return true; } __except (EXCEPTION_EXECUTE_HANDLER) { return false; }
}

// inject(raw) -> true | nil, err
static int l_inject(lua_State* L) {
    size_t n = 0; const char* raw = luaL_checklstring(L, 1, &n);
    if (!g_sadl) { lua_pushnil(L); lua_pushstring(L, "no SADL"); return 2; }
    auto parse = (void (*)(void*, const EdStr&))a10(kSym_parse);
    if (!parse) { lua_pushnil(L); lua_pushstring(L, "parseIncomingMsg not exported"); return 2; }
    EdStr s; s.assign(raw, n);
    t_injecting = true;
    bool ok = parseSeh(parse, g_sadl, s);
    t_injecting = false;
    logf("inject %s: %.*s", ok ? "ok" : "EXCEPTION", (int)n, raw);
    if (!ok) { lua_pushnil(L); lua_pushstring(L, "exception in parseIncomingMsg"); return 2; }
    lua_pushboolean(L, 1);
    return 1;
}

// ------------------------------------------------------------------ SPI
// The SPI is owned by the IFFCC (device 12): avIFFCC::getSPI() -> A10C_SPI,
// whose get_point() is the SPI in DCS world coordinates (x north, y up, z east,
// metres) and get_source() the sensor that made it. Whether the SADL is sending
// it comes from the SADL: get_SPI_broadcast_is_set() is the TAD OSB 6 "SPI ON"
// selection; get_SPI_broadcast_is_on() is the SADL actually broadcasting it.
// All of these are exported by name from Cockpit_A10C.dll.
static const char* kSym_getSPI = "?getSPI@avIFFCC@A10C@cockpit@@QEAAAEAVA10C_SPI@23@XZ";
static const char* kSym_spiPoint = "?get_point@A10C_SPI@A10C@cockpit@@QEBAAEBVVec3d@osg@@XZ";
static const char* kSym_spiSource = "?get_source@A10C_SPI@A10C@cockpit@@QEBAPEBVavDevice@3@XZ";
static const char* kSym_bcOn = "?get_SPI_broadcast_is_on@avSADL@A10C@cockpit@@QEBA_NXZ";
static const char* kSym_bcSet = "?get_SPI_broadcast_is_set@avSADL@A10C@cockpit@@QEBA_NXZ";
static constexpr int kIffccDeviceId = 12;  // devices.lua: devices["IFFCC"]

struct SpiRead {
    double p[3];
    const void* src;
    int srcDevice;  // device id whose object contains src, -1 if none
};

// 0 ok, 1 no context, 2 short list, 3 no IFFCC, 4 not an IFFCC, 5 exception
static int readSpiSeh(void* (*binding)(), void* (*getSPI)(void*), const double* (*point)(const void*),
                      const void* (*source)(const void*), SpiRead* out) {
    __try {
        char* ctx = (char*)binding();
        if (!ctx) return 1;
        void** begin = *(void***)(ctx + 0x30);
        void** end = *(void***)(ctx + 0x38);
        size_t count = (size_t)(end - begin);
        if (count <= (size_t)kIffccDeviceId) return 2;
        void* iffcc = begin[kIffccDeviceId];
        if (!iffcc) return 3;
        if (!derivesFrom(*(void***)iffcc, ".?AVavIFFCC@A10C@cockpit@@")) return 4;
        void* spi = getSPI(iffcc);
        const double* p = point(spi);
        out->p[0] = p[0]; out->p[1] = p[1]; out->p[2] = p[2];
        out->src = source ? source(spi) : nullptr;
        out->srcDevice = -1;
        if (out->src) {
            // the source may point at a base sub-object: take the nearest device
            // object at or below it
            size_t best = 0x1000;
            for (size_t i = 0; i < count; ++i) {
                const char* d = (const char*)begin[i];
                if (!d || (const char*)out->src < d) continue;
                size_t off = (size_t)((const char*)out->src - d);
                if (off < best) { best = off; out->srcDevice = (int)i; }
            }
        }
        return 0;
    } __except (EXCEPTION_EXECUTE_HANDLER) { return 5; }
}

// spi() -> { x=, y=, z=, source=class, source_device=id, broadcast_set=bool,
//            broadcast_on=bool } | nil, reason
// x/y/z are DCS world metres (x north, y altitude MSL, z east). broadcast_* are
// absent when the SADL has not been found (call find_sadl first).
static int l_spi(lua_State* L) {
    static const char* why[] = {"ok", "no cockpit context", "device list too short", "no IFFCC device",
                                "device 12 is not an IFFCC (not an A-10C?)", "exception reading SPI"};
    HMODULE cb = GetModuleHandleA("CockpitBase.dll");
    auto binding = cb ? (void* (*)())GetProcAddress(cb, kSym_binding) : nullptr;
    auto getSPI = (void* (*)(void*))a10(kSym_getSPI);
    auto point = (const double* (*)(const void*))a10(kSym_spiPoint);
    auto source = (const void* (*)(const void*))a10(kSym_spiSource);
    if (!binding || !getSPI || !point) { lua_pushnil(L); lua_pushstring(L, "A-10C cockpit not loaded"); return 2; }
    SpiRead r{};
    int rc = readSpiSeh(binding, getSPI, point, source, &r);
    if (rc != 0) { lua_pushnil(L); lua_pushstring(L, why[rc]); return 2; }
    lua_createtable(L, 0, 7);
    lua_pushnumber(L, r.p[0]); lua_setfield(L, -2, "x");
    lua_pushnumber(L, r.p[1]); lua_setfield(L, -2, "y");
    lua_pushnumber(L, r.p[2]); lua_setfield(L, -2, "z");
    char cls[96];
    if (r.src && classNameSeh(r.src, cls, sizeof cls)) { lua_pushstring(L, cls); lua_setfield(L, -2, "source"); }
    if (r.srcDevice >= 0) { lua_pushnumber(L, r.srcDevice); lua_setfield(L, -2, "source_device"); }
    if (g_sadl) {
        auto on = (bool (*)(void*))a10(kSym_bcOn);
        auto set = (bool (*)(void*))a10(kSym_bcSet);
        if (set) { int v = callBoolSeh(set, g_sadl); if (v >= 0) { lua_pushboolean(L, v); lua_setfield(L, -2, "broadcast_set"); } }
        if (on) { int v = callBoolSeh(on, g_sadl); if (v >= 0) { lua_pushboolean(L, v); lua_setfield(L, -2, "broadcast_on"); } }
    }
    return 1;
}

// ------------------------------------------------------------------ WILCO/CANTCO hook
// Patch-and-replay: the first 12 bytes of processWilcoCantco become
// "mov rax, stub; jmp rax". The stub records the answer, restores the bytes,
// calls the original and re-patches. The function only runs on the simulation
// thread (cockpit input). M10: restore/call/re-patch runs under a recursive
// mutex (a second thread waits instead of running through half-written bytes;
// a nested call on the same thread runs the restored original), and the
// re-patch happens in a destructor, so an exception in the original does not
// leave the hook off. A trampoline would remove the restore window altogether
// but needs the function's prologue checked on a live DCS (the hook logs it).
using WilcoFn = void (*)(void* self, bool wilco);
static WilcoFn g_wilcoFn = nullptr;
static unsigned char g_wilcoOrig[12];
static unsigned char g_wilcoPatch[12];
static std::mutex g_evMx;
static std::vector<int> g_events;  // 1 = WILCO, 0 = CANTCO

static bool writeCode(void* dst, const void* src, size_t n) {
    DWORD old;
    if (!VirtualProtect(dst, n, PAGE_EXECUTE_READWRITE, &old)) return false;
    memcpy(dst, src, n);
    VirtualProtect(dst, n, old, &old);
    FlushInstructionCache(GetCurrentProcess(), dst, n);
    return true;
}

// One replay of a patched function: restores the original bytes for the call
// and puts the patch back when it goes out of scope, unless the hook was
// removed meanwhile (*fn cleared by the unhook, under the same mutex).
static std::recursive_mutex g_hookMx;
struct Replay {
    void* const* fn; void* target; const unsigned char* patch; size_t n;
    Replay(void* const* f, const unsigned char* orig, const unsigned char* p, size_t len)
        : fn(f), target(*f), patch(p), n(len) { if (target) writeCode(target, orig, n); }
    ~Replay() { if (target && *fn == target) writeCode(target, patch, n); }
};

static void wilcoStub(void* self, bool wilco) {
    { std::lock_guard<std::mutex> lk(g_evMx); g_events.push_back(wilco ? 1 : 0); }
    logf("processWilcoCantco(this=%p, %d)", self, (int)wilco);
    std::lock_guard<std::recursive_mutex> hk(g_hookMx);
    WilcoFn f = g_wilcoFn;
    if (!f) return;   // unhooked while we waited: nothing to replay into
    Replay r((void* const*)&g_wilcoFn, g_wilcoOrig, g_wilcoPatch, sizeof g_wilcoOrig);
    f(self, wilco);
}

// hook_wilco() -> true | nil, err
static int l_hook_wilco(lua_State* L) {
    if (g_wilcoFn) { lua_pushboolean(L, 1); return 1; }
    auto f = (WilcoFn)a10(kSym_wilco);
    if (!f) { lua_pushnil(L); lua_pushstring(L, "processWilcoCantco not exported"); return 2; }
    memcpy(g_wilcoOrig, (void*)f, sizeof g_wilcoOrig);
    unsigned char p[12] = {0x48, 0xB8, 0, 0, 0, 0, 0, 0, 0, 0, 0xFF, 0xE0};  // mov rax, imm64; jmp rax
    void* stub = (void*)&wilcoStub;
    memcpy(p + 2, &stub, 8);
    memcpy(g_wilcoPatch, p, sizeof p);
    std::lock_guard<std::recursive_mutex> hk(g_hookMx);
    g_wilcoFn = f;
    char hex[64] = {};
    for (int i = 0; i < 12; ++i) snprintf(hex + i * 3, 4, "%02x ", g_wilcoOrig[i]);
    if (!writeCode((void*)f, g_wilcoPatch, sizeof g_wilcoPatch)) {
        g_wilcoFn = nullptr;
        lua_pushnil(L); lua_pushstring(L, "VirtualProtect failed"); return 2;
    }
    logf("hooked processWilcoCantco at %p (orig bytes %s)", (void*)f, hex);
    lua_pushboolean(L, 1);
    return 1;
}

static void unhookWilco() {
    std::lock_guard<std::recursive_mutex> hk(g_hookMx);
    if (g_wilcoFn) { writeCode((void*)g_wilcoFn, g_wilcoOrig, sizeof g_wilcoOrig); g_wilcoFn = nullptr; }
}
static int l_unhook_wilco(lua_State*) { unhookWilco(); logf("unhooked processWilcoCantco"); return 0; }

// wilco_events() -> { "WILCO" | "CANTCO", ... }
static int l_wilco_events(lua_State* L) {
    std::vector<int> ev;
    { std::lock_guard<std::mutex> lk(g_evMx); ev.swap(g_events); }
    lua_createtable(L, (int)ev.size(), 0);
    for (size_t i = 0; i < ev.size(); ++i) { lua_pushstring(L, ev[i] ? "WILCO" : "CANTCO"); lua_rawseti(L, -2, (int)i + 1); }
    return 1;
}

// ------------------------------------------------------------------ track store
// track(tn) -> { store = bool, id = n, tad = bool }: whether the SADL holds a
// datalink item under this TN (avSADL::getDL_Basic_ByTN, getID_ByTNIN) and
// whether the TAD (device 26) has a symbol for it
// (avTAD_Interface::getSADL_DisplayItemByTN). Used to check that an injected
// K05.01 ground PPLI became a track and a TAD symbol.
static const char* kSym_dlByTN = "?getDL_Basic_ByTN@avSADL@A10C@cockpit@@QEAAPEAVDL_Basic@23@AEBV?$basic_string@D@ed@@@Z";
static const char* kSym_idByTNIN = "?getID_ByTNIN@avSADL@A10C@cockpit@@QEAAHAEBV?$basic_string@D@ed@@@Z";
static const char* kSym_tadByTN = "?getSADL_DisplayItemByTN@avTAD_Interface@A10C@cockpit@@QEBAPEBV?$Ptr@VavTAD_TAG_symbol@A10C@cockpit@@UDefaultDeleter@ed@@@ed@@AEBV?$basic_string@D@5@@Z";
static const char* kSym_dlByTNIN = "?getDL_Basic_ByTNIN@avSADL@A10C@cockpit@@QEAAPEAVDL_Basic@23@AEBV?$basic_string@D@ed@@@Z";
static const char* kSym_dlByURN = "?getDL_Basic_ByURN@avSADL@A10C@cockpit@@QEAAPEAVDL_Basic@23@AEBV?$basic_string@D@ed@@@Z";
static const char* kSym_idByTN = "?getID_ByTNwoutOwnship@avSADL@A10C@cockpit@@QEAAHAEBV?$basic_string@D@ed@@@Z";
static const char* kSym_idByURN = "?getID_ByURNwoutOwnship@avSADL@A10C@cockpit@@QEAAHAEBV?$basic_string@D@ed@@@Z";
static const char* kSym_tadByID = "?getSADL_DisplayItemByID@avTAD_Interface@A10C@cockpit@@QEBAPEBV?$Ptr@VavTAD_TAG_symbol@A10C@cockpit@@UDefaultDeleter@ed@@@ed@@H@Z";
static constexpr int kTadDeviceId = 26;  // devices.lua: devices["TAD"]

static int callPtrStrSeh(void* (*f)(void*, const EdStr&), void* self, const EdStr& s, void** out) {
    __try { *out = f(self, s); return 1; } __except (EXCEPTION_EXECUTE_HANDLER) { return 0; }
}
static int callIntStrSeh(int (*f)(void*, const EdStr&), void* self, const EdStr& s, int* out) {
    __try { *out = f(self, s); return 1; } __except (EXCEPTION_EXECUTE_HANDLER) { return 0; }
}
static void* tadDeviceSeh(void* (*binding)()) {
    __try {
        char* ctx = (char*)binding();
        if (!ctx) return nullptr;
        void** begin = *(void***)(ctx + 0x30);
        void** end = *(void***)(ctx + 0x38);
        if ((size_t)(end - begin) <= (size_t)kTadDeviceId) return nullptr;
        void* dev = begin[kTadDeviceId];
        if (!dev || !derivesFrom(*(void***)dev, ".?AVavTAD_Interface@A10C@cockpit@@")) return nullptr;
        return dev;
    } __except (EXCEPTION_EXECUTE_HANDLER) { return nullptr; }
}
static int derefSeh(void* p, void** out) {
    __try { *out = *(void**)p; return 1; } __except (EXCEPTION_EXECUTE_HANDLER) { return 0; }
}

static void* callPtrIntSeh(void* (*f)(void*, int), void* self, int v) {
    __try { return f(self, v); } __except (EXCEPTION_EXECUTE_HANDLER) { return nullptr; }
}

// Which of the SADL's own lookups knows this track number. A ground PPLI
// (K05.01) is a K-series item: DCS 2.9.34 no longer finds it by TN
// (getDL_Basic_ByTN, getID_ByTNIN), so the URN and TN+IN lookups are asked too.
// -> { store, id, tad, by = 'tn' | 'tnin' | 'urn' | nil, detail = "tn=0/-2 ..." }
static int l_track(lua_State* L) {
    size_t n = 0; const char* tn = luaL_checklstring(L, 1, &n);
    if (!g_sadl) { lua_pushnil(L); lua_pushstring(L, "no SADL"); return 2; }
    EdStr s; s.assign(tn, n);
    lua_createtable(L, 0, 5);
    using PtrFn = void* (*)(void*, const EdStr&);
    using IntFn = int (*)(void*, const EdStr&);
    struct Way { const char* name; const char* item; const char* id; };
    static const Way ways[] = {
        {"tn", kSym_dlByTN, kSym_idByTNIN},
        {"tnin", kSym_dlByTNIN, kSym_idByTN},
        {"urn", kSym_dlByURN, kSym_idByURN},
    };
    bool store = false; int best = -1, first = -1; const char* by = nullptr; bool asked = false;
    std::string detail;
    for (const Way& w : ways) {
        auto itemFn = (PtrFn)a10(w.item);
        auto idFn = (IntFn)a10(w.id);
        void* item = nullptr; int id = -1;
        bool gotItem = itemFn && callPtrStrSeh(itemFn, g_sadl, s, &item);
        bool gotId = idFn && callIntStrSeh(idFn, g_sadl, s, &id);
        asked = asked || gotItem || gotId;
        char b[64];
        snprintf(b, sizeof b, "%s%s=%s/%s", detail.empty() ? "" : " ", w.name,
                 gotItem ? (item ? "1" : "0") : "?", gotId ? std::to_string(id).c_str() : "?");
        detail += b;
        if (first == -1 && gotId) first = id;              // what the TN lookup says (-2: not found)
        if ((gotItem && item) || (gotId && id >= 0)) {
            store = true;
            if (!by) by = w.name;
            if (best < 0 && gotId && id >= 0) best = id;
        }
    }
    if (best < 0) best = first;
    if (asked) { lua_pushboolean(L, store); lua_setfield(L, -2, "store"); lua_pushnumber(L, best); lua_setfield(L, -2, "id"); }
    if (by) { lua_pushstring(L, by); lua_setfield(L, -2, "by"); }
    lua_pushstring(L, detail.c_str()); lua_setfield(L, -2, "detail");
    HMODULE cb = GetModuleHandleA("CockpitBase.dll");
    auto binding = cb ? (void* (*)())GetProcAddress(cb, kSym_binding) : nullptr;
    auto tadTN = (PtrFn)a10(kSym_tadByTN);
    auto tadID = (void* (*)(void*, int))a10(kSym_tadByID);
    void* tad = binding ? tadDeviceSeh(binding) : nullptr;
    if (tad && (tadTN || tadID)) {
        void* sym = nullptr; void* inner = nullptr;
        bool on = false;
        if (tadTN && callPtrStrSeh(tadTN, tad, s, &sym))
            on = sym != nullptr && derefSeh(sym, &inner) && inner != nullptr;   // Ptr<> may be empty
        if (!on && tadID && store && best >= 0) {
            sym = callPtrIntSeh(tadID, tad, best); inner = nullptr;
            on = sym != nullptr && derefSeh(sym, &inner) && inner != nullptr;
        }
        lua_pushboolean(L, on); lua_setfield(L, -2, "tad");
    }
    return 1;
}

// ------------------------------------------------------------------ incoming tap (diagnostics)
// Optional: logs what reaches avSADL::parseIncomingMsg (the native datalink
// traffic, e.g. the K05.01 ground PPLI of an EPLRS vehicle) so injected text
// can be compared with it. Same patch-and-replay as the WILCO hook, under a
// mutex. Off unless the config asks for it (sadl_tap): parseIncomingMsg may
// run on more than one thread, and a thread in the patched bytes while they
// are rewritten would crash.
using ParseFn = void (*)(void* self, const EdStr& s);
static ParseFn g_tapFn = nullptr;
static unsigned char g_tapOrig[12];
static unsigned char g_tapPatch[12];
static std::mutex g_tapEvMx;
static std::vector<std::string> g_tapEvents;
static std::map<std::string, int> g_tapSeen;
static int g_tapPerType = 5;

static void tapStub(void* self, const EdStr& s) {
    std::lock_guard<std::recursive_mutex> lk(g_hookMx);
    ParseFn f = g_tapFn;
    if (!f) return;   // cannot happen while patched; defensive
    if (!t_injecting) {
        std::string m = s.str();
        std::string type = m.substr(0, m.find(','));
        std::lock_guard<std::mutex> ek(g_tapEvMx);
        int& seen = g_tapSeen[type];
        if (seen < g_tapPerType && g_tapEvents.size() < 512) { ++seen; g_tapEvents.push_back(m); }
    }
    Replay r((void* const*)&g_tapFn, g_tapOrig, g_tapPatch, sizeof g_tapOrig);
    f(self, s);
}

// hook_tap([per_type]) -> true | nil, err
static int l_hook_tap(lua_State* L) {
    g_tapPerType = (int)luaL_optnumber(L, 1, 5);
    if (g_tapFn) { lua_pushboolean(L, 1); return 1; }
    auto f = (ParseFn)a10(kSym_parse);
    if (!f) { lua_pushnil(L); lua_pushstring(L, "parseIncomingMsg not exported"); return 2; }
    memcpy(g_tapOrig, (void*)f, sizeof g_tapOrig);
    unsigned char p[12] = {0x48, 0xB8, 0, 0, 0, 0, 0, 0, 0, 0, 0xFF, 0xE0};
    void* stub = (void*)&tapStub;
    memcpy(p + 2, &stub, 8);
    memcpy(g_tapPatch, p, sizeof p);
    std::lock_guard<std::recursive_mutex> lk(g_hookMx);
    g_tapFn = f;
    char hex[64] = {};
    for (int i = 0; i < 12; ++i) snprintf(hex + i * 3, 4, "%02x ", g_tapOrig[i]);
    if (!writeCode((void*)f, g_tapPatch, sizeof g_tapPatch)) {
        g_tapFn = nullptr;
        lua_pushnil(L); lua_pushstring(L, "VirtualProtect failed"); return 2;
    }
    logf("hooked parseIncomingMsg at %p for the tap (orig bytes %s)", (void*)f, hex);
    lua_pushboolean(L, 1);
    return 1;
}
static void unhookTap() {
    std::lock_guard<std::recursive_mutex> lk(g_hookMx);
    if (g_tapFn) { writeCode((void*)g_tapFn, g_tapOrig, sizeof g_tapOrig); g_tapFn = nullptr; }
}
// tap_events() -> { "K05.01,...", ... } (first `per_type` of each message type)
static int l_tap_events(lua_State* L) {
    std::vector<std::string> ev;
    { std::lock_guard<std::mutex> lk(g_tapEvMx); ev.swap(g_tapEvents); }
    lua_createtable(L, (int)ev.size(), 0);
    for (size_t i = 0; i < ev.size(); ++i) { lua_pushlstring(L, ev[i].data(), ev[i].size()); lua_rawseti(L, -2, (int)i + 1); }
    return 1;
}

// release() -- called on simulation stop: drop the SADL pointer and unhook
// (the cockpit DLL may be unloaded before the next mission).
static int l_release(lua_State*) {
    unhookWilco(); unhookTap();
    { std::lock_guard<std::mutex> lk(g_tapEvMx); g_tapSeen.clear(); }
    g_sadl = nullptr; return 0;
}

// ------------------------------------------------------------------ misc
static int l_open_log(lua_State* L) {
    const char* path = luaL_checklstring(L, 1, nullptr);
    std::lock_guard<std::mutex> lk(g_logMx);
    if (g_log) fclose(g_log);
    g_log = _fsopen(path, "a", _SH_DENYNO);
    lua_pushboolean(L, g_log != nullptr);
    return 1;
}
static int l_log(lua_State* L) { logf("%s", luaL_checklstring(L, 1, nullptr)); return 0; }
#ifdef ARMATAK_VIDEO_ONLY
// DCS Video Downlink. Not "armatak_sadl x.y.z": the full gateway's installer
// would read that as the installed gateway version.
static int l_version(lua_State* L) { lua_pushstring(L, "video_downlink 1.1.0"); return 1; }
#else
static int l_version(lua_State* L) { lua_pushstring(L, "armatak_sadl 0.9.1"); return 1; }
#endif
// A clock for timing the hooks' own work: microseconds, steady, far finer than
// os.clock() (which moves in 1 ms steps inside DCS).
static int l_now_us(lua_State* L) {
    LARGE_INTEGER c, f;
    QueryPerformanceCounter(&c);
    QueryPerformanceFrequency(&f);
    lua_pushnumber(L, (double)c.QuadPart * 1e6 / (double)f.QuadPart);
    return 1;
}

// ------------------------------------------------------------------ hub link (WAN)
#ifndef ARMATAK_VIDEO_ONLY
#include "hub_ws.h"
#endif

// ------------------------------------------------------------------ shutdown
// The receive threads must be stopped (joined) before the C runtime destroys
// the static std::thread objects: destroying a joinable std::thread calls
// std::terminate, which ends the process with 0xC0000409. They cannot be
// joined from DllMain (the loader lock blocks the exiting thread), so:
//   * the module pins itself on first load, so a FreeLibrary (Lua 5.1's
//     lua_close unloads C modules) never unloads code a thread is running;
//   * a sentinel userdata in the Lua registry stops everything from its __gc,
//     which lua_close runs before it unloads libraries (outside the loader
//     lock), so a normal close joins every thread;
//   * at process exit without a lua_close (DCS quitting), DllMain detaches
//     whatever is still running: the OS has already ended those threads.
static int l_shutdown(lua_State*) {
#ifndef ARMATAK_VIDEO_ONLY
    unhookWilco();
    l16_unhook();
#endif
    proc_stop_all();
    stopRx();
#ifndef ARMATAK_VIDEO_ONLY
    wsCloseAll();
#endif
    logf("shutdown");
    return 0;
}

static void abandonThreadsAtExit() {
    g_running = false;
    if (g_rx.joinable()) g_rx.detach();
    for (auto& l : g_listeners) {
        l->running = false;
        if (l->th.joinable()) l->th.detach();
    }
}

static void pinModule() {
    HMODULE self = nullptr;
    GetModuleHandleExA(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_PIN,
                       reinterpret_cast<LPCSTR>(&pinModule), &self);
}

BOOL WINAPI DllMain(HINSTANCE, DWORD reason, LPVOID reserved) {
    if (reason == DLL_PROCESS_DETACH) {
        if (reserved != nullptr) abandonThreadsAtExit();   // process exit
#ifdef ARMATAK_VIDEO_ONLY
        else abandonThreadsAtExit();                       // unload (not expected: pinned)
#else
        else { unhookWilco(); abandonThreadsAtExit(); }    // unload (not expected: pinned)
#endif
    }
    return TRUE;
}

extern "C" __declspec(dllexport) int luaopen_armatak_sadl(lua_State* L) {
    static const luaL_Reg fns[] = {
#ifdef ARMATAK_VIDEO_ONLY
        // Nothing that writes to the jet or listens on the network. spi only reads.
        {"open_log", l_open_log}, {"log", l_log}, {"version", l_version}, {"now_us", l_now_us},
        {"send_to", l_send_to}, {"spi", l_spi},
#else
        {"open_log", l_open_log}, {"log", l_log}, {"version", l_version}, {"now_us", l_now_us},
        {"start", l_start}, {"stop", l_stop}, {"poll", l_poll}, {"send", l_send},
        {"listen", l_listen}, {"unlisten", l_unlisten}, {"send_to", l_send_to}, {"send_from", l_send_from},
        {"takproto_decode", l_takproto_decode},
        {"find_sadl", l_find_sadl}, {"state", l_state}, {"inject", l_inject},
        {"hook_wilco", l_hook_wilco}, {"unhook_wilco", l_unhook_wilco}, {"wilco_events", l_wilco_events},
        {"release", l_release}, {"spi", l_spi}, {"track", l_track},
        {"hook_tap", l_hook_tap}, {"tap_events", l_tap_events},
        {"ws_open", l_ws_open}, {"ws_send", l_ws_send}, {"ws_poll", l_ws_poll}, {"ws_close", l_ws_close},
#endif
        {nullptr, nullptr}};
    pinModule();
    luaL_register(L, "armatak_sadl", fns);
#ifndef ARMATAK_VIDEO_ONLY
    l16_open(L);   // adds the l16_* functions to the same table
#endif
    proc_open(L);  // proc_* (the TGP video streamer's ffmpeg)
    rt_register(L);   // rt_* (in-game capture of a cockpit display, prototype)
    // Sentinel: lua_close collects it and stops the threads (see shutdown).
    lua_newuserdata(L, 1);
    lua_createtable(L, 0, 1);
    lua_pushcclosure(L, l_shutdown, 0);
    lua_setfield(L, -2, "__gc");
    lua_setmetatable(L, -2);
    lua_setfield(L, kLuaRegistryIndex, "armatak_sadl.shutdown");
    return 1;
}
