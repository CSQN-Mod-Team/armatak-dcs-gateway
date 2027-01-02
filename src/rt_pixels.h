// Pixel work for the in-game capture (rt_capture.cpp): crop box, conversion of a
// display picture to BGR0 for ffmpeg, and a BMP for the probe. No Windows and no
// DCS here, so it builds and is tested on its own.
#pragma once
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <vector>

namespace rtpx {

// The DXGI_FORMAT numbers the conversion knows (dxgiformat.h).
enum class Fmt { none, rgba8, bgra8, rgb10a2, rgba16f, r11g11b10f };

inline Fmt fmtOf(unsigned dxgi) {
    switch (dxgi) {
        case 27: case 28: case 29: return Fmt::rgba8;        // R8G8B8A8 typeless/unorm/srgb
        case 87: case 88: case 90: case 91: case 92: case 93: return Fmt::bgra8;
        case 23: case 24: return Fmt::rgb10a2;
        case 9: case 10: return Fmt::rgba16f;
        case 26: return Fmt::r11g11b10f;
        default: return Fmt::none;
    }
}
inline size_t bytesPerPixel(Fmt f) { return f == Fmt::rgba16f ? 8 : f == Fmt::none ? 0 : 4; }

struct Box { unsigned x, y, w, h; };

// A crop given as fractions x0, y0, x1, y1 of the picture -> pixels, with an
// even width and height (H.264 needs them). An unusable crop is the whole picture.
inline Box cropBox(unsigned w, unsigned h, const float c[4]) {
    float x0 = c[0], y0 = c[1], x1 = c[2], y1 = c[3];
    if (!(x0 >= 0 && y0 >= 0 && x1 <= 1 && y1 <= 1 && x0 < x1 && y0 < y1)) { x0 = y0 = 0; x1 = y1 = 1; }
    Box b;
    b.x = static_cast<unsigned>(x0 * w + 0.5f);
    b.y = static_cast<unsigned>(y0 * h + 0.5f);
    unsigned r = static_cast<unsigned>(x1 * w + 0.5f), t = static_cast<unsigned>(y1 * h + 0.5f);
    b.w = r > b.x ? (r - b.x) & ~1u : 0;
    b.h = t > b.y ? (t - b.y) & ~1u : 0;
    return b;
}

inline uint8_t unit8(float v) { return !(v > 0) ? 0 : v >= 1 ? 255 : static_cast<uint8_t>(v * 255 + 0.5f); }

// A small unsigned float (5 exponent bits, `mant` mantissa bits), or a half
// float without its sign bit (mant = 10).
inline float smallFloat(unsigned v, int mant) {
    const unsigned e = v >> mant, m = v & ((1u << mant) - 1);
    if (e == 0) return static_cast<float>(m) / static_cast<float>(1u << mant) / 16384.0f;
    if (e == 31) return m ? 0.0f : 1.0f;
    const uint32_t bits = ((e + 112) << 23) | (m << (23 - mant));
    float f;
    std::memcpy(&f, &bits, sizeof f);
    return f;
}
inline float half(uint16_t h) { return (h & 0x8000) ? 0.0f : smallFloat(h, 10); }

// The float formats' values as bytes, worked out once: the sum is too slow to do
// for every pixel of a large display 25 times a second.
struct Tables {
    uint8_t f11[2048], f10[1024], f16[32768];
    Tables() {
        for (unsigned v = 0; v < 2048; ++v) f11[v] = unit8(smallFloat(v, 6));
        for (unsigned v = 0; v < 1024; ++v) f10[v] = unit8(smallFloat(v, 5));
        for (unsigned v = 0; v < 32768; ++v) f16[v] = unit8(smallFloat(v, 10));
    }
    uint8_t half16(uint16_t v) const { return (v & 0x8000) ? 0 : f16[v]; }
};
inline const Tables& tables() {
    static const Tables t;
    return t;
}

// One row of `n` pixels -> B, G, R, 0.
inline void rowToBgr0(const uint8_t* src, uint8_t* dst, size_t n, Fmt f) {
    // each case turns a pixel into 0x00RRGGBB, which is B, G, R, 0 in memory
    auto row = [&](auto pixel) {
        for (size_t i = 0; i < n; ++i) {
            const uint32_t v = pixel(i);
            std::memcpy(dst + i * 4, &v, 4);
        }
    };
    auto word = [&](size_t i) {
        uint32_t v;
        std::memcpy(&v, src + i * 4, 4);
        return v;
    };
    auto rgb = [](uint32_t r, uint32_t g, uint32_t b) { return b | (g << 8) | (r << 16); };
    switch (f) {
        case Fmt::bgra8: row([&](size_t i) { return word(i) & 0x00FFFFFFu; }); break;
        case Fmt::rgba8:
            row([&](size_t i) { const uint32_t v = word(i); return rgb(v & 255, (v >> 8) & 255, (v >> 16) & 255); });
            break;
        case Fmt::rgb10a2:
            row([&](size_t i) { const uint32_t v = word(i); return rgb((v >> 2) & 255, (v >> 12) & 255, (v >> 22) & 255); });
            break;
        case Fmt::rgba16f: {
            const Tables& t = tables();
            row([&](size_t i) {
                uint16_t c[3];
                std::memcpy(c, src + i * 8, 6);
                return rgb(t.half16(c[0]), t.half16(c[1]), t.half16(c[2]));
            });
            break;
        }
        case Fmt::r11g11b10f: {
            const Tables& t = tables();
            row([&](size_t i) { const uint32_t v = word(i); return rgb(t.f11[v & 2047], t.f11[(v >> 11) & 2047], t.f10[v >> 22]); });
            break;
        }
        case Fmt::none: row([](size_t) { return 0u; }); break;
    }
}

// Puts the sensor picture `under` (BGR0, uw x uh) beneath the symbols in `top`
// (BGR0, w x h): it is scaled to `top`, and the brighter of the two wins, so
// black in the symbol picture lets the sensor picture through.
inline void under(uint8_t* top, unsigned w, unsigned h, const uint8_t* pic, unsigned uw, unsigned uh) {
    if (!w || !h || !uw || !uh) return;
    std::vector<size_t> col(w);   // the byte of each column of `top` in a row of `pic`
    for (unsigned x = 0; x < w; ++x) col[x] = static_cast<size_t>(static_cast<uint64_t>(x) * uw / w) * 4;
    for (unsigned y = 0; y < h; ++y) {
        const uint8_t* row = pic + static_cast<size_t>(static_cast<uint64_t>(y) * uh / h) * uw * 4;
        uint8_t* d = top + static_cast<size_t>(y) * w * 4;
        for (unsigned x = 0; x < w; ++x, d += 4) {
            const uint8_t* s = row + col[x];
            d[0] = s[0] > d[0] ? s[0] : d[0];
            d[1] = s[1] > d[1] ? s[1] : d[1];
            d[2] = s[2] > d[2] ? s[2] : d[2];
        }
    }
}

// A display picture as the GPU hands it over: h rows of w pixels, no padding.
struct Picture {
    std::vector<uint8_t> px;
    unsigned w = 0, h = 0;   // 0 x 0: none
    Fmt fmt = Fmt::none;
};

inline void toBgr0(const Picture& p, std::vector<uint8_t>& out) {
    out.resize(static_cast<size_t>(p.w) * p.h * 4);
    const size_t line = static_cast<size_t>(p.w) * bytesPerPixel(p.fmt);
    for (unsigned y = 0; y < p.h; ++y)
        rowToBgr0(p.px.data() + y * line, out.data() + static_cast<size_t>(y) * p.w * 4, p.w, p.fmt);
}

// The frame for the stream: `top`, with `low` (if there is one) beneath its
// symbols. `scratch` holds low's pixels, so that it is not made afresh each time.
inline void compose(const Picture& top, const Picture& low, std::vector<uint8_t>& out, std::vector<uint8_t>& scratch) {
    toBgr0(top, out);
    if (!low.w || !low.h) return;
    toBgr0(low, scratch);
    under(out.data(), top.w, top.h, scratch.data(), low.w, low.h);
}

// A 32-bit top-down BMP file of a BGR0 picture.
inline std::vector<uint8_t> bmp(const uint8_t* bgr0, unsigned w, unsigned h) {
    const uint32_t pixels = w * h * 4, off = 54;
    std::vector<uint8_t> out(off + pixels, 0);
    auto put = [&](size_t at, uint32_t v, int n) { for (int i = 0; i < n; ++i) out[at + i] = static_cast<uint8_t>(v >> (8 * i)); };
    out[0] = 'B'; out[1] = 'M';
    put(2, off + pixels, 4);
    put(10, off, 4);
    put(14, 40, 4);
    put(18, w, 4);
    put(22, static_cast<uint32_t>(-static_cast<int32_t>(h)), 4);
    put(26, 1, 2);
    put(28, 32, 2);
    put(34, pixels, 4);
    if (pixels) std::memcpy(out.data() + off, bgr0, pixels);
    return out;
}

}  // namespace rtpx
