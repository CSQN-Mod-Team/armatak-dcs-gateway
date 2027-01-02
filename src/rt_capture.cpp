// In-game capture of a cockpit display picture, for the pod video without a
// second or hidden screen. Used with tgp_video.capture = 'ingame' (DCS Video
// Downlink's default); the screen capture is the full gateway's default and the
// fallback.
//
// DCS draws each glass cockpit display into a picture in graphics memory. At
// every Present (the render thread) this asks DCS's renderer for that picture
// by name, copies the wanted part to a staging texture and reads it back a few
// frames later without waiting for the GPU. Nothing more is done there than
// copying the rows out: the conversion to the frame ffmpeg takes, and the
// mixing with a sensor picture, happen on the thread that writes it (latest).
//
// It leans on parts of DCS that Eagle Dynamics does not document: three exports
// of renderer.dll / dx11backend.dll, vtable slot 46 of DX11Renderer and two
// fields of its texture object. Each is checked before use, every call into DCS
// is inside SEH, and a check or a fault that fails ends the capture (the
// streamer then uses the screen). DCS on Vulkan would not have these at all.
//
// The way to the picture (the exports, the slot, the texture fields, the
// Present hook through a throwaway swapchain) is from DCS Advanced Recording
// System, https://github.com/Averil0814/DCS-Advanced-Recording-System
// (guncam_probe.cpp, guncam_hook.cpp), under the MIT licence:
//
// Copyright (c) 2026 Averil0814
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in
// all copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <d3d11.h>
#include <dxgi1_2.h>
#include <wrl/client.h>
#include <atomic>
#include <cstdio>
#include <cwchar>
#include <mutex>
#include <set>
#include <string>
#include <vector>
#include "../recon/lua51.h"
extern "C" __declspec(dllimport) const char* luaL_optlstring(lua_State*, int, const char*, size_t*);
#include "rt_capture.h"
#include "rt_pixels.h"

void l16_logf(const char* fmt, ...);   // armatak_sadl.cpp (the gateway log)

using Microsoft::WRL::ComPtr;

namespace {

// ---------------------------------------------------------------- DCS's renderer
struct EdPtr { void* p; };   // ed::Ptr<RenderAPI::ITexture>
typedef EdPtr* (*GetRtFn)(void* self, EdPtr* out, const char* name);
typedef bool (*ExistsFn)(void* self, const char* name);
constexpr int SLOT_GET_RT = 46;
constexpr size_t TEX_REFS = 8, TEX_RESOURCE = 0x88, TEX_DELETE_SLOT = 15, TEX_INIT_SLOT = 2;

struct Engine {
    HMODULE backend = nullptr;
    void** var = nullptr;        // RenderAPI::pRenderApi
    GetRtFn get = nullptr;
    ExistsFn exists = nullptr;
};

// -> nullptr, or why DCS's renderer cannot be used.
const char* resolve(Engine& e, void*& api) {
    if (!e.get) {
        HMODULE rend = GetModuleHandleW(L"renderer.dll");
        HMODULE back = GetModuleHandleW(L"dx11backend.dll");
        if (!rend || !back) return "DCS's Direct3D 11 renderer is not loaded";
        void** var = reinterpret_cast<void**>(GetProcAddress(rend, "?pRenderApi@RenderAPI@@3PEAUIRenderAPI@1@EA"));
        auto get = reinterpret_cast<GetRtFn>(GetProcAddress(back,
            "?getRenderTarget@DX11Renderer@RenderAPI@@UEAA?AV?$Ptr@UITexture@RenderAPI@@UDeleter@12@@ed@@PEBD@Z"));
        auto exists = reinterpret_cast<ExistsFn>(GetProcAddress(back,
            "?isRenderTargetExists@DX11Renderer@RenderAPI@@UEAA_NPEBD@Z"));
        if (!var || !get || !exists) return "this DCS version does not export what the capture needs";
        e = Engine{ back, var, get, exists };
    }
    api = *e.var;
    if (!api) return "DCS's renderer is not ready";
    return nullptr;
}

HMODULE moduleAt(const void* a) {
    HMODULE found = nullptr;
    return GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
                              static_cast<LPCWSTR>(a), &found) ? found : nullptr;
}
bool inModule(HMODULE m, const void* a) { return m && moduleAt(a) == m; }

// The object's class is Direct3D 11's own, or a wrapper's that goes by its name.
bool fromD3d11(const void* object) {
    const HMODULE m = moduleAt(*static_cast<void* const*>(object));
    wchar_t path[MAX_PATH];
    const DWORD n = m ? GetModuleFileNameW(m, path, MAX_PATH) : 0;
    if (!n || n >= MAX_PATH) return false;
    const wchar_t* base = wcsrchr(path, L'\\');
    return _wcsnicmp(base ? base + 1 : path, L"d3d11", 5) == 0;
}

// ---------------------------------------------------------------- state
struct Want {
    std::vector<std::string> names;
    float crop[4] = { 0, 0, 1, 1 };
    int fps = 25;
    std::string under;              // the sensor picture to put beneath, or empty
    unsigned open = 0;              // which rt_open this is
};

std::mutex g_mx;                    // want, state, the latest frame, probe request, seen names
Want g_want;
bool g_wanted = false;
std::string g_state = "off";        // off | waiting | ok | failed
std::string g_why;                  // of 'failed' and 'waiting'; the name while 'ok'
rtpx::Picture g_top, g_low;         // the newest pictures as read back; g_low 0 x 0: symbols only
unsigned g_w = 0, g_h = 0, g_opens = 0;
ULONGLONG g_frameAt = 0;
uint64_t g_copied = 0;
std::string g_probeDir;
std::vector<std::string> g_probeNames;
std::set<std::string> g_seen;       // names DCS itself asked for (rt_watch)
std::atomic<bool> g_work{false};    // something to do at Present
std::atomic<bool> g_faulted{false};
std::atomic<bool> g_stats{false};   // log frame rates while idle too (the probe)

void setState(const char* state, const std::string& why) {
    std::lock_guard<std::mutex> lk(g_mx);
    if (!g_wanted) return;
    if (g_state != state || g_why != why) l16_logf("rt: %s %s", state, why.c_str());
    g_state = state;
    g_why = why;
}

// ---------------------------------------------------------------- name watch (probe)
GetRtFn g_watched = nullptr;

void noteName(const char* name) {
    std::lock_guard<std::mutex> lk(g_mx);
    if (g_seen.size() >= 256) return;
    if (g_seen.insert(name).second) l16_logf("rt watch: DCS asked for render target '%s'", name);
}

EdPtr* hkGetRt(void* self, EdPtr* out, const char* name) {
    EdPtr* r = g_watched(self, out, name);
    if (name) { try { noteName(name); } catch (...) {} }
    return r;
}

// ---------------------------------------------------------------- render thread
constexpr int RING = 3;
struct Render {
    Engine eng;
    ComPtr<ID3D11Device> dev;
    ComPtr<ID3D11DeviceContext> ctx;
    ComPtr<ID3D11Texture2D> ring[RING];
    ComPtr<ID3D11Texture2D> low[RING];      // the sensor picture of the same frame
    bool lowSet[RING] = {};
    unsigned lw = 0, lh = 0;
    DXGI_FORMAT lfmt = DXGI_FORMAT_UNKNOWN;
    unsigned opened = 0;                    // the rt_open the next two belong to
    bool lowOff = false;                    // the sensor picture could not be read: not tried again
    std::string lowWhy;                     // why it is left out now, as last logged
    bool refsChecked = false;               // release() takes off the right count
    int head = 0, count = 0;
    rtpx::Box box{};
    unsigned tw = 0, th = 0;
    DXGI_FORMAT fmt = DXGI_FORMAT_UNKNOWN;
    LARGE_INTEGER freq{}, due{}, statsAt{};
    unsigned presents = 0, copies = 0;
    double sumUs = 0, maxUs = 0;
    rtpx::Picture rawTop, rawLow;           // the pictures being read back
};
// Never destroyed: a Present may come while the process is ending.
Render& R() { static Render* r = new Render; return *r; }

void dropRing(Render& r) {
    for (auto& t : r.ring) t.Reset();
    for (auto& t : r.low) t.Reset();
    for (auto& s : r.lowSet) s = false;
    r.lw = r.lh = 0;
    r.lfmt = DXGI_FORMAT_UNKNOWN;
    r.head = r.count = 0;
    r.tw = r.th = 0;
    r.fmt = DXGI_FORMAT_UNKNOWN;
    r.dev.Reset();
    r.ctx.Reset();
}

// The D3D11 texture behind DCS's texture object. false: not what was expected.
bool native(HMODULE backend, void* itex, ComPtr<ID3D11Texture2D>& out) {
    if (!itex) return false;
    void** vt = *static_cast<void***>(itex);
    // its own vtable, with the two functions in it that may be called
    if (!inModule(backend, vt) || !inModule(backend, vt[TEX_INIT_SLOT]) || !inModule(backend, vt[TEX_DELETE_SLOT])) return false;
    void* res = *reinterpret_cast<void**>(static_cast<char*>(itex) + TEX_RESOURCE);
    if (!res) res = reinterpret_cast<void* (*)(void*)>(vt[TEX_INIT_SLOT])(itex);
    if (!res || !fromD3d11(res)) return false;
    return SUCCEEDED(static_cast<IUnknown*>(res)->QueryInterface(IID_PPV_ARGS(&out)));
}

long* refsOf(void* itex) { return reinterpret_cast<long*>(static_cast<char*>(itex) + TEX_REFS); }

// Gives back the reference getRenderTarget took. false: the count is not where
// it should be, so nothing is touched (one reference is leaked instead).
bool release(void* itex) {
    long* refs = refsOf(itex);
    if (*refs < 1 || *refs > 100000) return false;
    if (InterlockedDecrement(refs) == 0) {
        void** vt = *static_cast<void***>(itex);
        reinterpret_cast<void (*)(void*)>(vt[TEX_DELETE_SLOT])(itex);
    }
    return true;
}

// Once per DCS run: looking a target up again must raise its count by exactly
// one, or release() is not taking one off the count. Tried three times, as DCS
// may touch it on another thread; each miss leaves one reference behind.
bool countsReferences(Render& r, void* api, const char* name, void* first) {
    for (int i = 0; i < 3; ++i) {
        const long before = *refsOf(first);
        EdPtr again{ nullptr };
        r.eng.get(api, &again, name);
        if (!again.p) return false;
        if (again.p != first) return true;   // a new object each time: nothing to compare
        if (*refsOf(first) == before + 1) return release(again.p);
    }
    return false;
}

// -> the texture of one named render target. nullptr result with why = nullptr:
// there is no target of that name now.
const char* target(Render& r, void* api, const char* name, ComPtr<ID3D11Texture2D>& out) {
    if (!r.eng.exists(api, name)) return nullptr;
    EdPtr o{ nullptr };
    r.eng.get(api, &o, name);
    if (!o.p) return nullptr;
    if (!native(r.eng.backend, o.p, out)) return "DCS's texture object is not as expected (DCS version changed?)";
    if (!r.refsChecked) r.refsChecked = countsReferences(r, api, name, o.p);
    if (!r.refsChecked || !release(o.p)) { out.Reset(); return "DCS's texture object is not as expected (reference count)"; }
    return nullptr;
}

void fail(const std::string& why) {
    setState("failed", why);
    std::lock_guard<std::mutex> lk(g_mx);
    g_wanted = false;
}

// The rows of a mapped staging texture, without their padding.
void copyRows(rtpx::Picture& p, const D3D11_MAPPED_SUBRESOURCE& m, unsigned w, unsigned h, DXGI_FORMAT format) {
    p.w = w;
    p.h = h;
    p.fmt = rtpx::fmtOf(static_cast<unsigned>(format));
    const size_t line = w * rtpx::bytesPerPixel(p.fmt);
    p.px.resize(line * h);
    for (unsigned y = 0; y < h; ++y)
        std::memcpy(p.px.data() + y * line, static_cast<const uint8_t*>(m.pData) + static_cast<size_t>(y) * m.RowPitch, line);
}

// Reads back the copies the GPU has finished.
void drain(Render& r) {
    while (r.count > 0) {
        D3D11_MAPPED_SUBRESOURCE m{};
        HRESULT hr = r.ctx->Map(r.ring[r.head].Get(), 0, D3D11_MAP_READ, D3D11_MAP_FLAG_DO_NOT_WAIT, &m);
        if (hr == DXGI_ERROR_WAS_STILL_DRAWING) return;
        D3D11_MAPPED_SUBRESOURCE l{};
        bool low = false;
        if (SUCCEEDED(hr) && r.lowSet[r.head]) {
            const HRESULT lhr = r.ctx->Map(r.low[r.head].Get(), 0, D3D11_MAP_READ, D3D11_MAP_FLAG_DO_NOT_WAIT, &l);
            if (lhr == DXGI_ERROR_WAS_STILL_DRAWING) { r.ctx->Unmap(r.ring[r.head].Get(), 0); return; }
            low = SUCCEEDED(lhr);
        }
        if (SUCCEEDED(hr)) {
            copyRows(r.rawTop, m, r.box.w, r.box.h, r.fmt);
            r.ctx->Unmap(r.ring[r.head].Get(), 0);
            r.rawLow.w = r.rawLow.h = 0;
            if (low) {
                copyRows(r.rawLow, l, r.lw, r.lh, r.lfmt);
                r.ctx->Unmap(r.low[r.head].Get(), 0);
            }
            std::lock_guard<std::mutex> lk(g_mx);
            std::swap(g_top, r.rawTop);   // the buffers go round: no copy, no new memory
            std::swap(g_low, r.rawLow);
            g_w = r.box.w;
            g_h = r.box.h;
            g_frameAt = GetTickCount64();
            ++g_copied;
        }
        r.head = (r.head + 1) % RING;
        --r.count;
    }
}

// Says once why the sensor picture is not under the symbols (nullptr: it is again).
void leftOut(Render& r, const std::string& name, const char* why) {
    const std::string now = why ? why : "";
    if (now == r.lowWhy) return;
    r.lowWhy = now;
    if (why) l16_logf("rt: sensor picture '%s' left out, the symbols go alone: %s", name.c_str(), why);
    else l16_logf("rt: sensor picture '%s' used again", name.c_str());
}

void capture(Render& r, const Want& w) {
    if (w.open != r.opened) {   // a new stream: try the sensor picture afresh
        r.opened = w.open;
        r.lowOff = false;
        r.lowWhy.clear();
    }
    void* api = nullptr;
    if (const char* why = resolve(r.eng, api)) { fail(why); return; }
    // still the function we know (or our own name watch in front of it)?
    void* slot = (*static_cast<void***>(api))[SLOT_GET_RT];
    if (slot != reinterpret_cast<void*>(r.eng.get) && slot != reinterpret_cast<void*>(&hkGetRt)) {
        fail("DCS's renderer is not as expected (DCS version changed, or another mod hooks it)");
        return;
    }
    if (r.ctx) drain(r);
    LARGE_INTEGER now;
    QueryPerformanceCounter(&now);
    if (now.QuadPart < r.due.QuadPart) return;
    const LONGLONG step = r.freq.QuadPart / (w.fps > 0 ? w.fps : 25);
    r.due.QuadPart = (now.QuadPart - r.due.QuadPart > step ? now.QuadPart : r.due.QuadPart) + step;

    ComPtr<ID3D11Texture2D> tex;
    std::string used;
    for (const auto& n : w.names) {
        if (const char* why = target(r, api, n.c_str(), tex)) { fail(why); return; }
        if (tex) { used = n; break; }
    }
    if (!tex) { setState("waiting", "DCS has no display picture of that name now"); return; }
    D3D11_TEXTURE2D_DESC d{};
    tex->GetDesc(&d);
    const rtpx::Fmt f = rtpx::fmtOf(static_cast<unsigned>(d.Format));
    char b[96];
    if (f == rtpx::Fmt::none) { snprintf(b, sizeof b, "picture format %d is not handled", static_cast<int>(d.Format)); fail(b); return; }
    if (d.SampleDesc.Count > 1) { fail("the display picture is multisampled"); return; }
    const rtpx::Box box = rtpx::cropBox(d.Width, d.Height, w.crop);
    if (box.w < 64 || box.h < 64) { setState("waiting", "the display picture is too small (not drawn yet?)"); return; }
    ComPtr<ID3D11Device> dev;
    tex->GetDevice(&dev);
    if (dev.Get() != r.dev.Get() || d.Width != r.tw || d.Height != r.th || d.Format != r.fmt
        || box.x != r.box.x || box.y != r.box.y || box.w != r.box.w || box.h != r.box.h) {
        dropRing(r);
        r.dev = dev;
        dev->GetImmediateContext(&r.ctx);
        D3D11_TEXTURE2D_DESC sd{};
        sd.Width = box.w; sd.Height = box.h; sd.MipLevels = 1; sd.ArraySize = 1; sd.Format = d.Format;
        sd.SampleDesc.Count = 1; sd.Usage = D3D11_USAGE_STAGING; sd.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
        for (auto& t : r.ring)
            if (FAILED(dev->CreateTexture2D(&sd, nullptr, &t))) { dropRing(r); fail("could not create a staging texture"); return; }
        r.tw = d.Width; r.th = d.Height; r.fmt = d.Format; r.box = box;
        l16_logf("rt: '%s' is %ux%u format %d; copying %ux%u at %u,%u", used.c_str(), d.Width, d.Height,
                 static_cast<int>(d.Format), box.w, box.h, box.x, box.y);
    }
    // The sensor picture, when this display has one apart from its symbols. None
    // (the pod is off), or one that cannot be used, leaves the symbols alone.
    ComPtr<ID3D11Texture2D> low;
    D3D11_TEXTURE2D_DESC ld{};
    if (!w.under.empty() && !r.lowOff) {
        if (const char* why = target(r, api, w.under.c_str(), low)) {
            // not looked up again in this stream: each failed try may leave a reference behind
            r.lowOff = true;
            low.Reset();
            leftOut(r, w.under, why);
        } else if (low) {
            low->GetDesc(&ld);
            ComPtr<ID3D11Device> owner;
            low->GetDevice(&owner);
            if (rtpx::fmtOf(static_cast<unsigned>(ld.Format)) == rtpx::Fmt::none || ld.SampleDesc.Count > 1
                || ld.Width < 64 || ld.Height < 64 || ld.Width > 4096 || ld.Height > 4096 || owner.Get() != r.dev.Get()) {
                low.Reset();
                leftOut(r, w.under, "its size or format cannot be used");
            } else {
                leftOut(r, w.under, nullptr);
            }
        }
    }
    if (low && (ld.Width != r.lw || ld.Height != r.lh || ld.Format != r.lfmt)) {
        D3D11_TEXTURE2D_DESC sd{};
        sd.Width = ld.Width; sd.Height = ld.Height; sd.MipLevels = 1; sd.ArraySize = 1; sd.Format = ld.Format;
        sd.SampleDesc.Count = 1; sd.Usage = D3D11_USAGE_STAGING; sd.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
        r.count = 0;    // copies waiting to be read were sized for the old one
        for (auto& s : r.lowSet) s = false;
        for (auto& t : r.low) {
            t.Reset();
            if (FAILED(r.dev->CreateTexture2D(&sd, nullptr, &t))) { dropRing(r); fail("could not create a staging texture"); return; }
        }
        r.lw = ld.Width; r.lh = ld.Height; r.lfmt = ld.Format;
        l16_logf("rt: sensor picture '%s' is %ux%u format %d", w.under.c_str(), ld.Width, ld.Height,
                 static_cast<int>(ld.Format));
    }
    if (r.count < RING) {
        const int slot = (r.head + r.count) % RING;
        r.lowSet[slot] = low != nullptr;
        if (low) r.ctx->CopySubresourceRegion(r.low[slot].Get(), 0, 0, 0, 0, low.Get(), 0, nullptr);
        const D3D11_BOX src{ box.x, box.y, 0, box.x + box.w, box.y + box.h, 1 };
        r.ctx->CopySubresourceRegion(r.ring[slot].Get(), 0, 0, 0, 0, tex.Get(), 0, &src);
        ++r.count;
        ++r.copies;
    }
    setState("ok", used);
}

// ---------------------------------------------------------------- probe
// Saves every candidate display picture as a BMP and logs its size and format.
// It waits for the GPU, so it costs a few frames each time: diagnostics only.
void probe(Render& r, const std::string& dir, const std::vector<std::string>& names) {
    void* api = nullptr;
    if (const char* why = resolve(r.eng, api)) { l16_logf("rt probe: %s", why); return; }
    CreateDirectoryA(dir.c_str(), nullptr);
    int saved = 0;
    for (const auto& n : names) {
        ComPtr<ID3D11Texture2D> tex;
        if (const char* why = target(r, api, n.c_str(), tex)) { l16_logf("rt probe: %s: %s", n.c_str(), why); continue; }   // others may still do
        if (!tex) continue;
        D3D11_TEXTURE2D_DESC d{};
        tex->GetDesc(&d);
        l16_logf("rt probe: '%s' %ux%u format %d samples %u", n.c_str(), d.Width, d.Height,
                 static_cast<int>(d.Format), d.SampleDesc.Count);
        const rtpx::Fmt f = rtpx::fmtOf(static_cast<unsigned>(d.Format));
        if (f == rtpx::Fmt::none || d.SampleDesc.Count > 1 || d.Width < 64 || d.Height < 64 || d.Width > 4096
            || d.Height > 4096 || saved >= 24) continue;
        ComPtr<ID3D11Device> dev;
        ComPtr<ID3D11DeviceContext> ctx;
        tex->GetDevice(&dev);
        dev->GetImmediateContext(&ctx);
        D3D11_TEXTURE2D_DESC sd = d;
        sd.MipLevels = 1; sd.ArraySize = 1; sd.Usage = D3D11_USAGE_STAGING; sd.BindFlags = 0;
        sd.CPUAccessFlags = D3D11_CPU_ACCESS_READ; sd.MiscFlags = 0;
        ComPtr<ID3D11Texture2D> stg;
        if (FAILED(dev->CreateTexture2D(&sd, nullptr, &stg))) continue;
        ctx->CopySubresourceRegion(stg.Get(), 0, 0, 0, 0, tex.Get(), 0, nullptr);
        D3D11_MAPPED_SUBRESOURCE m{};
        if (FAILED(ctx->Map(stg.Get(), 0, D3D11_MAP_READ, 0, &m))) continue;
        std::vector<uint8_t> px(static_cast<size_t>(d.Width) * d.Height * 4);
        for (unsigned y = 0; y < d.Height; ++y)
            rtpx::rowToBgr0(static_cast<const uint8_t*>(m.pData) + static_cast<size_t>(y) * m.RowPitch,
                            px.data() + static_cast<size_t>(y) * d.Width * 4, d.Width, f);
        ctx->Unmap(stg.Get(), 0);
        std::string file = n;
        for (auto& c : file) if (!isalnum(static_cast<unsigned char>(c)) && c != '_' && c != '-') c = '_';
        const auto bytes = rtpx::bmp(px.data(), d.Width, d.Height);
        FILE* fp = nullptr;
        if (fopen_s(&fp, (dir + "\\" + file + ".bmp").c_str(), "wb") == 0 && fp) {
            fwrite(bytes.data(), 1, bytes.size(), fp);
            fclose(fp);
            ++saved;
        }
    }
    l16_logf("rt probe: %d pictures saved to %s", saved, dir.c_str());
}

void present() {
    Render& r = R();
    LARGE_INTEGER t0, t1;
    QueryPerformanceCounter(&t0);
    ++r.presents;
    if (g_work.load()) {
        Want w;
        bool wanted;
        std::string dir;
        std::vector<std::string> names;
        {
            std::lock_guard<std::mutex> lk(g_mx);
            wanted = g_wanted;
            if (wanted) w = g_want;
            // cleared here, under the lock, so that an rt_open that comes now is not lost
            else g_work = false;
            dir.swap(g_probeDir);
            names.swap(g_probeNames);
            if (!dir.empty()) for (const auto& n : g_seen) names.push_back(n);
        }
        if (!dir.empty()) probe(r, dir, names);
        if (wanted) capture(r, w);
        else if (r.ctx) dropRing(r);   // idle: hold nothing of DCS's graphics device
    }
    QueryPerformanceCounter(&t1);
    const double us = static_cast<double>(t1.QuadPart - t0.QuadPart) * 1e6 / static_cast<double>(r.freq.QuadPart);
    r.sumUs += us;
    if (us > r.maxUs) r.maxUs = us;
    const double secs = static_cast<double>(t1.QuadPart - r.statsAt.QuadPart) / static_cast<double>(r.freq.QuadPart);
    if (secs >= 10) {
        if (r.copies || g_stats.load())
            l16_logf("rt stats: %.1f DCS frames/s, %.1f pictures/s copied, %.0f us a frame on average, %.0f us at most",
                     r.presents / secs, r.copies / secs, r.presents ? r.sumUs / r.presents : 0, r.maxUs);
        r.statsAt = t1;
        r.presents = r.copies = 0;
        r.sumUs = r.maxUs = 0;
    }
}

// ---------------------------------------------------------------- Present hook
typedef HRESULT(STDMETHODCALLTYPE* PresentFn)(IDXGISwapChain*, UINT, UINT);
typedef HRESULT(STDMETHODCALLTYPE* Present1Fn)(IDXGISwapChain1*, UINT, UINT, const DXGI_PRESENT_PARAMETERS*);
PresentFn g_present = nullptr;
Present1Fn g_present1 = nullptr;
std::mutex g_renderMx;
thread_local int t_depth = 0;

void faulted() {
    g_faulted = true;
    g_work = false;
    std::lock_guard<std::mutex> lk(g_mx);
    g_wanted = false;
    g_state = "failed";
    g_why = "the capture hit a fault and is off until DCS restarts";
    g_probeDir.clear();
}

void presentCpp() {
    std::unique_lock<std::mutex> lk(g_renderMx, std::try_to_lock);
    if (!lk.owns_lock()) return;
    present();
}

void guarded() {
    if (g_faulted.load() || t_depth > 1) return;
    // built with /EHa: this catches C++ exceptions too (code e06d7363), and the
    // destructors run on the way
    __try { presentCpp(); }
    __except (EXCEPTION_EXECUTE_HANDLER) {
        l16_logf("rt: fault %08lx, capture off", GetExceptionCode());
        faulted();
    }
}

HRESULT STDMETHODCALLTYPE hkPresent(IDXGISwapChain* sc, UINT sync, UINT flags) {
    ++t_depth;
    if (!(flags & DXGI_PRESENT_TEST)) guarded();
    const HRESULT hr = g_present(sc, sync, flags);
    --t_depth;
    return hr;
}

HRESULT STDMETHODCALLTYPE hkPresent1(IDXGISwapChain1* sc, UINT sync, UINT flags, const DXGI_PRESENT_PARAMETERS* p) {
    ++t_depth;
    if (!(flags & DXGI_PRESENT_TEST)) guarded();
    const HRESULT hr = g_present1(sc, sync, flags, p);
    --t_depth;
    return hr;
}

template <class F>
bool patch(void** slot, void* mine, F& orig) {
    DWORD prot;
    if (!VirtualProtect(slot, sizeof(void*), PAGE_EXECUTE_READWRITE, &prot)) return false;
    orig = reinterpret_cast<F>(*slot);
    InterlockedExchangePointer(slot, mine);
    VirtualProtect(slot, sizeof(void*), prot, &prot);
    return true;
}

// DXGI swapchains share their vtable, so the one of a throwaway swapchain on a
// hidden window is DCS's too. The hook then stays for as long as DCS runs (the
// module is pinned); with nothing wanted it only passes on.
const char* hookPresent() {
    static bool done = false;
    if (done) return nullptr;
    HWND win = CreateWindowExW(0, L"STATIC", L"", WS_OVERLAPPED, 0, 0, 16, 16, nullptr, nullptr, nullptr, nullptr);
    if (!win) return "could not create a window for the hook";
    DXGI_SWAP_CHAIN_DESC sd{};
    sd.BufferDesc.Width = sd.BufferDesc.Height = 16;
    sd.BufferDesc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
    sd.SampleDesc.Count = 1;
    sd.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
    sd.BufferCount = 1;
    sd.OutputWindow = win;
    sd.Windowed = TRUE;
    const char* why = nullptr;
    {
        ComPtr<IDXGISwapChain> sc;
        ComPtr<ID3D11Device> dev;
        ComPtr<ID3D11DeviceContext> ctx;
        HRESULT hr = D3D11CreateDeviceAndSwapChain(nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr, 0, nullptr, 0,
                                                   D3D11_SDK_VERSION, &sd, &sc, &dev, nullptr, &ctx);
        if (FAILED(hr)) why = "could not create a swapchain for the hook";
        else {
            QueryPerformanceFrequency(&R().freq);
            QueryPerformanceCounter(&R().statsAt);
            void** vt = *reinterpret_cast<void***>(sc.Get());
            if (!patch(&vt[8], reinterpret_cast<void*>(&hkPresent), g_present)) why = "could not hook Present";
            else {
                done = true;
                ComPtr<IDXGISwapChain1> s1;
                if (SUCCEEDED(sc.As(&s1))) {
                    void** vt1 = *reinterpret_cast<void***>(s1.Get());
                    patch(&vt1[22], reinterpret_cast<void*>(&hkPresent1), g_present1);
                }
                l16_logf("rt: Present hook installed");
            }
        }
    }
    DestroyWindow(win);
    return why;
}

// ---------------------------------------------------------------- Lua
std::vector<std::string> split(const char* s) {
    std::vector<std::string> out;
    std::string cur;
    for (; ; ++s) {
        if (*s == ',' || !*s) {
            if (!cur.empty() && out.size() < 64) out.push_back(cur);
            cur.clear();
            if (!*s) break;
        } else if (*s != ' ' && cur.size() < 120) cur += *s;
    }
    return out;
}

int refuse(lua_State* L, const char* why) {
    lua_pushnil(L);
    lua_pushstring(L, why);
    return 2;
}

// rt_open(names, x0, y0, x1, y1 [, fps [, under]]) -> true | nil, why
int l_open(lua_State* L) {
    Want w;
    w.names = split(luaL_checklstring(L, 1, nullptr));
    for (int i = 0; i < 4; ++i) w.crop[i] = static_cast<float>(luaL_checknumber(L, 2 + i));
    w.fps = static_cast<int>(luaL_optnumber(L, 6, 25));
    if (w.fps < 1 || w.fps > 60) w.fps = 25;
    w.under = luaL_optlstring(L, 7, "", nullptr);
    if (w.under.size() > 120) w.under.clear();
    if (w.names.empty()) return refuse(L, "no display picture name");
    if (g_faulted.load()) return refuse(L, "the capture hit a fault and is off until DCS restarts");
    if (const char* why = hookPresent()) return refuse(L, why);
    {
        std::lock_guard<std::mutex> lk(g_mx);
        w.open = ++g_opens;
        g_want = w;
        g_wanted = true;
        g_state = "waiting";
        g_why = "no picture yet";
        g_frameAt = 0;
    }
    g_work = true;
    lua_pushboolean(L, 1);
    return 1;
}

// rt_status() -> state, why or name, width, height, pictures copied
int l_status(lua_State* L) {
    std::lock_guard<std::mutex> lk(g_mx);
    const bool fresh = g_frameAt && GetTickCount64() - g_frameAt < 2000;
    // 'ok' only once a picture has been read back
    const std::string state = g_state == "ok" && !fresh ? "waiting" : g_state;
    lua_pushstring(L, state.c_str());
    lua_pushstring(L, g_why.c_str());
    lua_pushnumber(L, fresh ? g_w : 0);
    lua_pushnumber(L, fresh ? g_h : 0);
    lua_pushnumber(L, static_cast<lua_Number>(g_copied));
    return 5;
}

int l_close(lua_State*) {
    std::lock_guard<std::mutex> lk(g_mx);
    if (g_wanted) l16_logf("rt: closed");
    g_wanted = false;
    g_state = "off";
    g_why.clear();
    g_frameAt = 0;
    return 0;
}

// rt_probe(dir, names) -> true | nil, why. Saved at the next frame.
int l_probe(lua_State* L) {
    const char* dir = luaL_checklstring(L, 1, nullptr);
    const char* names = luaL_checklstring(L, 2, nullptr);
    if (g_faulted.load()) return refuse(L, "the capture hit a fault and is off until DCS restarts");
    if (const char* why = hookPresent()) return refuse(L, why);
    {
        std::lock_guard<std::mutex> lk(g_mx);
        g_probeDir = dir;
        g_probeNames = split(names);
    }
    g_stats = true;
    g_work = true;
    lua_pushboolean(L, 1);
    return 1;
}

// rt_watch() -> true | nil, why. Logs the names DCS itself asks its renderer for.
int l_watch(lua_State* L) {
    if (!g_watched) {
        static Engine e;
        void* api = nullptr;
        if (const char* why = resolve(e, api)) return refuse(L, why);
        void** vt = *static_cast<void***>(api);
        if (vt[SLOT_GET_RT] != reinterpret_cast<void*>(e.get)) return refuse(L, "vtable slot 46 is not getRenderTarget");
        if (!patch(&vt[SLOT_GET_RT], reinterpret_cast<void*>(&hkGetRt), g_watched)) return refuse(L, "could not hook");
        l16_logf("rt watch: on");
    }
    lua_pushboolean(L, 1);
    return 1;
}

}  // namespace

namespace rt {

bool frameSize(unsigned& w, unsigned& h) {
    std::lock_guard<std::mutex> lk(g_mx);
    if (!g_frameAt || GetTickCount64() - g_frameAt > 2000) return false;
    w = g_w;
    h = g_h;
    return true;
}

bool latest(std::vector<uint8_t>& out, unsigned w, unsigned h, unsigned maxAgeMs) {
    static std::mutex one;                    // one conversion at a time
    static rtpx::Picture top, low;            // the pictures being converted
    static std::vector<uint8_t> frame, scratch;
    static uint64_t made = 0;                 // the copy `frame` was made from
    std::lock_guard<std::mutex> alone(one);
    bool fresh = false;
    {
        // only a swap under the lock: the render thread is never made to wait
        std::lock_guard<std::mutex> lk(g_mx);
        if (!g_frameAt || g_w != w || g_h != h || GetTickCount64() - g_frameAt > maxAgeMs) return false;
        if (made != g_copied) {
            made = g_copied;
            std::swap(top, g_top);
            std::swap(low, g_low);
            fresh = true;
        }
    }
    if (fresh) rtpx::compose(top, low, frame, scratch);
    if (frame.size() != static_cast<size_t>(w) * h * 4) return false;
    out = frame;
    return true;
}

}  // namespace rt

void rt_register(lua_State* L) {
    static const luaL_Reg fns[] = {
        {"rt_open", l_open}, {"rt_status", l_status}, {"rt_close", l_close},
        {"rt_probe", l_probe}, {"rt_watch", l_watch},
        {nullptr, nullptr}};
    luaL_register(L, "armatak_sadl", fns);
    lua_settop(L, -2);
}
