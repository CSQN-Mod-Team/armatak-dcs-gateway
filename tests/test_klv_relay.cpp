// The KLV relay's TS rewriting on hand-made packets (src/klv_relay.h).
// usage: test_klv_relay
#include "../src/klv_relay.h"
#include <cstdio>
#include <cstring>

static int passed = 0, failed = 0;
static void check(const char* name, bool ok) {
    if (ok) ++passed;
    else { ++failed; std::printf("FAIL %s\n", name); }
}

using Bytes = std::vector<uint8_t>;

static Bytes packet(int pid, const Bytes& payload) {   // unit start, payload only
    Bytes p(188, 0xFF);
    p[0] = 0x47; p[1] = static_cast<uint8_t>(0x40 | (pid >> 8)); p[2] = static_cast<uint8_t>(pid); p[3] = 0x10;
    std::memcpy(p.data() + 4, payload.data(), payload.size());
    return p;
}
static uint32_t crc(const uint8_t* p, size_t n) {   // MPEG-2: 0 over a section with its CRC
    uint32_t c = 0xFFFFFFFFu;
    for (size_t i = 0; i < n; ++i) {
        c ^= static_cast<uint32_t>(p[i]) << 24;
        for (int b = 0; b < 8; ++b) c = (c & 0x80000000u) ? (c << 1) ^ 0x04C11DB7u : c << 1;
    }
    return c;
}
static Bytes video(uint32_t pts) {
    return packet(0x100, { 0, 0, 1, 0xE0, 0, 0, 0x80, 0x80, 5,
        static_cast<uint8_t>(0x21 | ((pts >> 29) & 0x0E)), static_cast<uint8_t>(pts >> 22),
        static_cast<uint8_t>(0x01 | ((pts >> 14) & 0xFE)), static_cast<uint8_t>(pts >> 7),
        static_cast<uint8_t>(0x01 | ((pts << 1) & 0xFE)), 0x00 });
}
static Bytes run(klv::Injector& inj, const Bytes& in) { return inj.process(in.data(), in.size()); }
static int pidOf(const Bytes& b, size_t i) { return ((b[i * 188 + 1] & 0x1F) << 8) | b[i * 188 + 2]; }

int main() {
    const Bytes pat = packet(0, { 0, 0x00, 0xB0, 0x0D, 0, 1, 0xC1, 0, 0, 0, 1, 0xF0, 0x00, 1, 2, 3, 4 });
    const Bytes pmt = packet(0x1000, { 0, 0x02, 0xB0, 0x12, 0, 1, 0xC1, 0, 0, 0xE1, 0x00, 0xF0, 0x00,
                                       0x1B, 0xE1, 0x00, 0xF0, 0x00, 1, 2, 3, 4 });
    klv::Injector inj;
    check("PAT unchanged", run(inj, pat) == pat);
    check("video before the program map: no metadata", (inj.set("abc"), run(inj, video(0)).size() == 188));

    const Bytes m = run(inj, pmt);
    const size_t len = 3 + (((m[6] & 0x0F) << 8) | m[7]);
    check("program map is one packet", m.size() == 188 && pidOf(m, 0) == 0x1000);
    check("its CRC", crc(m.data() + 5, len) == 0);
    const uint8_t entry[] = { 0x06, 0xE1, 0xF0, 0xF0, 0x06, 0x05, 0x04, 'K', 'L', 'V', 'A' };
    check("video stream kept", m[17] == 0x1B && m[19] == 0x00);
    check("KLVA stream added", std::memcmp(m.data() + 22, entry, sizeof entry) == 0);

    Bytes o = run(inj, video(90000));
    check("metadata goes in before the picture", o.size() == 376 && pidOf(o, 0) == klv::KLV_PID && pidOf(o, 1) == 0x100);
    check("picture untouched", Bytes(o.begin() + 188, o.end()) == video(90000));
    const size_t start = 5 + o[4];   // after the adaptation field
    check("PES private_stream_1", o[start] == 0 && o[start + 1] == 0 && o[start + 2] == 1 && o[start + 3] == 0xBD);
    // asynchronous KLV (ST 1402): no PTS or DTS, so no optional header bytes
    check("no time stamp", (o[start + 7] & 0xC0) == 0 && o[start + 8] == 0);
    check("length", ((o[start + 4] << 8) | o[start + 5]) == 3 + 3);
    check("the bytes", std::memcmp(o.data() + start + 9, "abc", 3) == 0 && start + 12 == 188);
    check("sent once", run(inj, video(90000 + 90000)).size() == 188);
    inj.set("abc");
    o = run(inj, video(90000 + 90100));
    check("the next one goes at the next picture, counting on", o.size() == 376 && (o[3] & 0x0F) == 1);

    inj.set(std::string(300, 'x'));
    o = run(inj, video(200000));
    check("a long one takes two packets", o.size() == 3 * 188 && pidOf(o, 0) == klv::KLV_PID && pidOf(o, 1) == klv::KLV_PID
          && (o[1] & 0x40) && !(o[189] & 0x40));
    check("and ends with its last byte", o[2 * 188 - 1] == 'x');

    inj.set("abc");
    inj.set("");
    check("taken back: nothing added", run(inj, video(300000)).size() == 188);
    // For a second ffmpeg on this PC (the video lease), which holds the video
    // back without a stamp and takes it off again when it publishes.
    klv::Injector fwd(true);
    run(fwd, pat); run(fwd, pmt);
    fwd.set("abc");
    o = run(fwd, video(90000));
    const size_t at = 5 + o[4];
    check("for ffmpeg: stamped with the picture's time", o[at + 7] == 0x80 && o[at + 8] == 5
          && std::memcmp(o.data() + at + 9, video(90000).data() + 13, 5) == 0);
    check("for ffmpeg: length and bytes", ((o[at + 4] << 8) | o[at + 5]) == 3 + 5 + 3 && std::memcmp(o.data() + at + 14, "abc", 3) == 0);

    const Bytes junk = { 1, 2, 3 };
    check("not TS: unchanged", run(inj, junk) == junk);

    int port = 0, local = 0;
    std::string err;
    klv::Relay* r = klv::open("127.0.0.1", port, 1, "", local, err);
    check("port 0: a free one is chosen", r != nullptr && port > 0 && local > 0 && port != local);
    if (r) klv::close(r);

    std::printf("klv_relay: %d passed, %d failed\n", passed, failed);
    return failed ? 1 : 0;
}
