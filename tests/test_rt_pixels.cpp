// src\rt_pixels.h: crop box, pixel conversion and the probe's BMP.
#include "../src/rt_pixels.h"
#include <cstdio>

static int passed = 0, failed = 0;
static void check(const char* name, bool ok) {
    if (ok) ++passed;
    else { ++failed; printf("FAIL %s\n", name); }
}

static bool px(rtpx::Fmt f, const void* src, uint8_t b, uint8_t g, uint8_t r) {
    uint8_t d[4] = { 9, 9, 9, 9 };
    rtpx::rowToBgr0(static_cast<const uint8_t*>(src), d, 1, f);
    return d[0] == b && d[1] == g && d[2] == r && d[3] == 0;
}

int main() {
    using rtpx::Fmt;
    const float right[4] = { 0.5f, 0, 1, 1 }, all[4] = { 0, 0, 1, 1 }, bad[4] = { 1, 0, 0.5f, 1 };
    auto b = rtpx::cropBox(2048, 1024, right);
    check("right half", b.x == 1024 && b.y == 0 && b.w == 1024 && b.h == 1024);
    b = rtpx::cropBox(801, 401, all);
    check("even size", b.w == 800 && b.h == 400);
    b = rtpx::cropBox(100, 50, bad);
    check("bad crop is the whole picture", b.x == 0 && b.w == 100 && b.h == 50);

    check("formats", rtpx::fmtOf(28) == Fmt::rgba8 && rtpx::fmtOf(87) == Fmt::bgra8 && rtpx::fmtOf(24) == Fmt::rgb10a2
          && rtpx::fmtOf(10) == Fmt::rgba16f && rtpx::fmtOf(26) == Fmt::r11g11b10f && rtpx::fmtOf(71) == Fmt::none);
    const uint8_t rgba[4] = { 10, 20, 30, 40 };
    check("rgba8", px(Fmt::rgba8, rgba, 30, 20, 10));
    check("bgra8", px(Fmt::bgra8, rgba, 10, 20, 30));
    const uint32_t ten = 1023u | (512u << 10) | (4u << 20);
    check("rgb10a2", px(Fmt::rgb10a2, &ten, 1, 128, 255));
    const uint16_t halves[4] = { 0x3C00, 0x3800, 0xBC00, 0x3C00 };   // 1.0, 0.5, -1.0
    check("rgba16f", px(Fmt::rgba16f, halves, 0, 128, 255));
    // 11 bit: exponent 15 mantissa 0 = 1.0 (0x3C0); 14 = 0.5 (0x380); 10 bit 1.0 = 0x1E0
    const uint32_t pk = 0x3C0u | (0x380u << 11) | (0x1E0u << 22);
    check("r11g11b10f", px(Fmt::r11g11b10f, &pk, 255, 128, 255));

    // the sensor picture goes under the symbols: black lets it through, and it is scaled
    uint8_t top[16] = { 0, 0, 0, 0,  0, 255, 0, 0,  200, 200, 200, 0,  10, 10, 10, 0 };   // 4 x 1
    const uint8_t low[8] = { 50, 60, 70, 0,  90, 90, 90, 0 };                              // 2 x 1
    rtpx::under(top, 4, 1, low, 2, 1);
    check("under: black shows the picture", top[0] == 50 && top[1] == 60 && top[2] == 70);
    check("under: symbols stay", top[4] == 50 && top[5] == 255 && top[6] == 70 && top[8] == 200);
    check("under: scaled", top[12] == 90 && top[13] == 90);
    rtpx::under(top, 4, 1, low, 0, 0);
    check("under: no picture changes nothing", top[0] == 50);

    const uint8_t pic[8] = { 1, 2, 3, 0, 4, 5, 6, 0 };
    auto f = rtpx::bmp(pic, 2, 1);
    check("bmp", f.size() == 62 && f[0] == 'B' && f[1] == 'M' && f[18] == 2 && f[22] == 0xFF && f[54] == 1 && f[61] == 0);

    printf("%d passed, %d failed\n", passed, failed);
    return failed ? 1 : 0;
}
