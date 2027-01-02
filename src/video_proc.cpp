// Child processes for the TGP video streamer (ffmpeg), armatak_sadl.proc_*.
//
//   id, pid = proc_start(cmdline [, log_path [, priority [, keys]]])  -- hidden, no console;
//            priority 'normal' (default), 'below_normal', 'above_normal', 'idle';
//            keys true: stdin is a pipe, so proc_quit can press a key in the child
//            keys 'frames' (then a fifth argument fps): stdin is fed with the
//            in-game capture's pictures (rt_capture.h) at fps; proc_quit ends
//            them, and the child finishes at the end of its input
//   alive, exit_code = proc_alive(id)
//   proc_stop(id)                                -- TerminateProcess, at once
//   proc_quit(id [, grace_ms])                   -- presses 'q' (ffmpeg: finish and
//            exit) and returns at once; a child still there after grace_ms (10000)
//            is terminated with exit code PROC_KILLED. Poll proc_alive for the end.
//   id, local_port, port = klv_start(host, port [, ttl [, iface]])  -- the KLV
//            relay (klv_relay.h): ffmpeg sends to 127.0.0.1:local_port; port 0:
//            a free port on this PC is chosen and returned
//   klv_set(id, packet)                          -- the metadata to put in
//   klv_stop(id)
//   us = utc_us()      -- the PC clock: microseconds since 1970, UTC
//   bytes = uuid()     -- 16 random bytes as a version 4 UUID, or nil
//
// ffmpeg is asked to quit, not killed, because a kill takes its GPU work (the
// NVENC session and the Desktop Duplication capture) away in the middle: the
// NVIDIA driver logged an error (nvlddmkm 153) at some of those kills.
//
// Every child goes into one job object with KILL_ON_JOB_CLOSE, so ffmpeg dies
// with DCS even when DCS crashes. The child inherits only its own stdin (NUL, or
// the pipe) and stdout/stderr (a pipe into the log file, or NUL): not the gateway's sockets.
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <bcrypt.h>
#include <dxgi.h>
#include <atomic>
#include <cstdio>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <vector>
#include "../recon/lua51.h"
#include "klv_relay.h"
#include "redact.h"
#include "rt_capture.h"

extern "C" __declspec(dllimport) const char* luaL_optlstring(lua_State*, int, const char*, size_t*);
extern "C" __declspec(dllimport) void lua_rawseti(lua_State*, int, int);
void l16_logf(const char* fmt, ...);   // armatak_sadl.cpp (the gateway log)

namespace {

// keys: our end of its stdin, or null. drain: the thread that writes its log, or null.
// frames: set to end the picture writer, which owns the stdin pipe instead of keys.
struct Child { HANDLE process; DWORD pid; HANDLE keys; HANDLE drain; std::shared_ptr<std::atomic<bool>> frames; };
constexpr UINT PROC_KILLED = 1000;
constexpr DWORD QUIT_GRACE_MS = 10000;
constexpr DWORD SHUTDOWN_GRACE_MS = 1500;
constexpr DWORD DRAIN_MS = 500;
std::mutex g_mx;
std::map<int, Child> g_children;
int g_nextId = 1;
HANDLE g_job = nullptr;
// Raw pointers on purpose: at process exit without a lua_close the relay
// threads are already gone, and destroying a joinable std::thread terminates.
std::map<int, klv::Relay*> g_relays;

std::wstring widen(const char* s) {
    if (!s || !*s) return std::wstring();
    int n = MultiByteToWideChar(CP_UTF8, 0, s, -1, nullptr, 0);
    if (n <= 0) return std::wstring();
    std::wstring w(static_cast<size_t>(n), L'\0');
    MultiByteToWideChar(CP_UTF8, 0, s, -1, w.data(), n);
    w.resize(static_cast<size_t>(n - 1));
    return w;
}

HANDLE job() {
    if (g_job) return g_job;
    HANDLE j = CreateJobObjectW(nullptr, nullptr);
    if (!j) return nullptr;
    JOBOBJECT_EXTENDED_LIMIT_INFORMATION li{};
    li.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
    if (!SetInformationJobObject(j, JobObjectExtendedLimitInformation, &li, sizeof li)) {
        CloseHandle(j);
        return nullptr;
    }
    g_job = j;
    return g_job;
}

HANDLE inheritable(HANDLE h) {
    if (h != INVALID_HANDLE_VALUE) SetHandleInformation(h, HANDLE_FLAG_INHERIT, HANDLE_FLAG_INHERIT);
    return h;
}

// Writes the in-game capture's pictures into a child's stdin at a steady rate.
// It ends the input when told to, when the pictures stop or change size, or
// when the child has gone.
struct Feed { HANDLE pipe; unsigned w, h, fps; std::shared_ptr<std::atomic<bool>> stop; };
constexpr DWORD FRAME_STALE_MS = 5000;

DWORD WINAPI feedFrames(void* arg) {
    std::unique_ptr<Feed> f(static_cast<Feed*>(arg));
    LARGE_INTEGER freq, now;
    QueryPerformanceFrequency(&freq);
    QueryPerformanceCounter(&now);
    const LONGLONG step = freq.QuadPart / f->fps;
    LONGLONG due = now.QuadPart;
    std::vector<uint8_t> frame;
    while (!f->stop->load()) {
        if (!rt::latest(frame, f->w, f->h, FRAME_STALE_MS)) break;
        size_t at = 0;
        DWORD n = 0;
        while (at < frame.size() && WriteFile(f->pipe, frame.data() + at, static_cast<DWORD>(frame.size() - at), &n, nullptr) && n)
            at += n;
        if (at < frame.size()) break;
        due += step;
        QueryPerformanceCounter(&now);
        if (now.QuadPart - due > freq.QuadPart) due = now.QuadPart;   // far behind: do not catch up in a burst
        else if (due > now.QuadPart) Sleep(static_cast<DWORD>((due - now.QuadPart) * 1000 / freq.QuadPart));
    }
    CloseHandle(f->pipe);
    return 0;
}

void closeChild(Child& c) {
    if (c.frames) c.frames->store(true);
    if (c.keys) CloseHandle(c.keys);
    if (c.drain) CloseHandle(c.drain);     // it ends by itself when the child's pipe closes
    CloseHandle(c.process);
}

// One byte into an empty pipe: never waits. A child fed with pictures is asked
// by ending its input, which its writer thread does.
bool askQuit(const Child& c) {
    if (c.frames) { c.frames->store(true); return true; }
    DWORD n = 0;
    return c.keys && WriteFile(c.keys, "q", 1, &n, nullptr) && n == 1;
}

struct Watch { HANDLE process; DWORD graceMs; };

// Ends a child that did not quit in time. A thread of its own, so it holds
// when the gateway's ticks have stopped (mission end). The module is pinned.
DWORD WINAPI watchQuit(void* arg) {
    Watch* w = static_cast<Watch*>(arg);
    if (WaitForSingleObject(w->process, w->graceMs) == WAIT_TIMEOUT) TerminateProcess(w->process, PROC_KILLED);
    CloseHandle(w->process);
    delete w;
    return 0;
}

// The child prints into a pipe and this thread writes the log, so that a stream
// password never reaches the disk (redact.h). Whole lines only: a password cut
// in two by a read would not be seen.
struct Drain { HANDLE pipe, file; };

void writeLog(HANDLE file, const std::string& text) {
    const std::string clean = redact::secrets(text);
    DWORD n = 0;
    WriteFile(file, clean.data(), static_cast<DWORD>(clean.size()), &n, nullptr);
}

DWORD WINAPI drainLog(void* arg) {
    Drain* d = static_cast<Drain*>(arg);
    std::string held;
    char buf[4096];
    DWORD n = 0;
    while (ReadFile(d->pipe, buf, sizeof buf, &n, nullptr) && n) {
        held.append(buf, n);
        size_t cut = held.find_last_of("\r\n");
        if (cut == std::string::npos && held.size() > 65536) cut = held.size() - 1;
        if (cut == std::string::npos) continue;
        writeLog(d->file, held.substr(0, cut + 1));
        held.erase(0, cut + 1);
    }
    if (!held.empty()) writeLog(d->file, held);
    CloseHandle(d->pipe);
    CloseHandle(d->file);
    delete d;
    return 0;
}

// The handle a child gets as stdout and stderr to have them logged in logPath,
// and the thread that does it. NUL (and no thread) without a path, or when any
// step fails: an unfiltered log is never the fallback.
HANDLE logTo(const std::wstring& logPath, SECURITY_ATTRIBUTES& sa, HANDLE& drain) {
    drain = nullptr;
    HANDLE read = nullptr, write = nullptr;
    if (!logPath.empty() && CreatePipe(&read, &write, &sa, 0)) {
        SetHandleInformation(read, HANDLE_FLAG_INHERIT, 0);   // our end stays here
        HANDLE file = CreateFileW(logPath.c_str(), FILE_APPEND_DATA, FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr,
                                  OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
        if (file != INVALID_HANDLE_VALUE) {
            Drain* d = new Drain{ read, file };
            drain = CreateThread(nullptr, 0, drainLog, d, 0, nullptr);
            if (drain) return write;
            delete d;
            CloseHandle(file);
        }
        CloseHandle(read);
        CloseHandle(write);
    }
    return CreateFileW(L"NUL", GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE, &sa, OPEN_EXISTING, 0, nullptr);
}

int pushErr(lua_State* L, const char* what) {
    char buf[160];
    snprintf(buf, sizeof buf, "%s failed (%lu)", what, GetLastError());
    lua_pushnil(L);
    lua_pushstring(L, buf);
    return 2;
}

int l_proc_start(lua_State* L) {
    std::wstring cmd = widen(luaL_checklstring(L, 1, nullptr));
    std::wstring logPath = widen(luaL_optlstring(L, 2, "", nullptr));
    std::string prio = luaL_optlstring(L, 3, "normal", nullptr);
    DWORD prioClass = prio == "below_normal" ? BELOW_NORMAL_PRIORITY_CLASS
                    : prio == "above_normal" ? ABOVE_NORMAL_PRIORITY_CLASS
                    : prio == "idle" ? IDLE_PRIORITY_CLASS : NORMAL_PRIORITY_CLASS;
    const bool frames = lua_type(L, 4) == 4 /* LUA_TSTRING */ && std::string(lua_tolstring(L, 4, nullptr)) == "frames";
    bool keys = lua_toboolean(L, 4) != 0;
    if (cmd.empty()) { lua_pushnil(L); lua_pushstring(L, "empty command line"); return 2; }
    unsigned fw = 0, fh = 0, fps = 25;
    if (frames) {
        fps = static_cast<unsigned>(luaL_optnumber(L, 5, 25));
        if (fps < 1 || fps > 60) fps = 25;
        if (!rt::frameSize(fw, fh)) { lua_pushnil(L); lua_pushstring(L, "no picture from the in-game capture"); return 2; }
    }

    SECURITY_ATTRIBUTES sa{ sizeof sa, nullptr, TRUE };
    HANDLE in = INVALID_HANDLE_VALUE, keysEnd = nullptr;
    if (keys && !CreatePipe(&in, &keysEnd, &sa, frames ? fw * fh * 4 : 0)) { in = INVALID_HANDLE_VALUE; keysEnd = nullptr; }
    if (keysEnd) SetHandleInformation(keysEnd, HANDLE_FLAG_INHERIT, 0);   // our end stays here
    if (in == INVALID_HANDLE_VALUE)
        in = CreateFileW(L"NUL", GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE, &sa, OPEN_EXISTING, 0, nullptr);
    HANDLE drain = nullptr;
    HANDLE out = logTo(logPath, sa, drain);
    inheritable(in);
    inheritable(out);

    // Inherit only these two handles.
    HANDLE list[2] = { in, out };
    SIZE_T attrSize = 0;
    InitializeProcThreadAttributeList(nullptr, 1, 0, &attrSize);
    std::vector<char> attrBuf(attrSize);
    auto attrs = reinterpret_cast<LPPROC_THREAD_ATTRIBUTE_LIST>(attrBuf.data());
    bool haveAttrs = InitializeProcThreadAttributeList(attrs, 1, 0, &attrSize) &&
        UpdateProcThreadAttribute(attrs, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST, list, sizeof list, nullptr, nullptr);

    STARTUPINFOEXW si{};
    si.StartupInfo.cb = sizeof si;
    si.StartupInfo.dwFlags = STARTF_USESTDHANDLES | STARTF_USESHOWWINDOW;
    si.StartupInfo.wShowWindow = SW_HIDE;
    si.StartupInfo.hStdInput = in;
    si.StartupInfo.hStdOutput = out;
    si.StartupInfo.hStdError = out;
    si.lpAttributeList = haveAttrs ? attrs : nullptr;

    PROCESS_INFORMATION pi{};
    std::vector<wchar_t> cmdBuf(cmd.begin(), cmd.end());
    cmdBuf.push_back(L'\0');
    DWORD flags = CREATE_NO_WINDOW | CREATE_SUSPENDED | prioClass |
                  (haveAttrs ? EXTENDED_STARTUPINFO_PRESENT : 0);
    BOOL ok = haveAttrs && CreateProcessW(nullptr, cmdBuf.data(), nullptr, nullptr, TRUE, flags, nullptr,
                                          nullptr, &si.StartupInfo, &pi);
    DWORD err = GetLastError();
    if (haveAttrs) DeleteProcThreadAttributeList(attrs);
    CloseHandle(in);
    CloseHandle(out);        // the child holds the only other end, so the thread sees it end
    if (!ok) {
        if (keysEnd) CloseHandle(keysEnd);
        if (drain) CloseHandle(drain);
        SetLastError(err);
        return pushErr(L, haveAttrs ? "CreateProcess" : "handle list");
    }

    HANDLE j = job();
    if (!j || !AssignProcessToJobObject(j, pi.hProcess))
        l16_logf("video: child %lu not in the kill-on-exit job (%lu); it may outlive DCS", pi.dwProcessId, GetLastError());
    ResumeThread(pi.hThread);
    CloseHandle(pi.hThread);

    std::shared_ptr<std::atomic<bool>> feeding;
    if (frames) {
        HANDLE th = nullptr;
        if (keysEnd) {
            feeding = std::make_shared<std::atomic<bool>>(false);
            Feed* f = new Feed{ keysEnd, fw, fh, fps, feeding };
            th = CreateThread(nullptr, 0, feedFrames, f, 0, nullptr);
            if (!th) delete f;
        }
        if (!th) {   // nothing to feed it with
            TerminateProcess(pi.hProcess, 0);
            CloseHandle(pi.hProcess);
            if (keysEnd) CloseHandle(keysEnd);
            if (drain) CloseHandle(drain);
            lua_pushnil(L);
            lua_pushstring(L, "could not start the picture writer");
            return 2;
        }
        CloseHandle(th);
        keysEnd = nullptr;   // the writer's now
    }

    std::lock_guard<std::mutex> lk(g_mx);
    int id = g_nextId++;
    g_children[id] = Child{ pi.hProcess, pi.dwProcessId, keysEnd, drain, feeding };
    lua_pushinteger(L, id);
    lua_pushinteger(L, static_cast<lua_Integer>(pi.dwProcessId));
    return 2;
}

int l_proc_alive(lua_State* L) {
    int id = static_cast<int>(luaL_checknumber(L, 1));
    std::lock_guard<std::mutex> lk(g_mx);
    auto it = g_children.find(id);
    if (it == g_children.end()) { lua_pushboolean(L, 0); lua_pushnil(L); return 2; }
    DWORD code = 0;
    if (GetExitCodeProcess(it->second.process, &code) && code == STILL_ACTIVE &&
        WaitForSingleObject(it->second.process, 0) == WAIT_TIMEOUT) {
        lua_pushboolean(L, 1);
        return 1;
    }
    closeChild(it->second);
    g_children.erase(it);
    lua_pushboolean(L, 0);
    lua_pushnumber(L, static_cast<lua_Number>(code));
    return 2;
}

int l_proc_stop(lua_State* L) {
    int id = static_cast<int>(luaL_checknumber(L, 1));
    std::lock_guard<std::mutex> lk(g_mx);
    auto it = g_children.find(id);
    if (it == g_children.end()) { lua_pushboolean(L, 0); return 1; }
    TerminateProcess(it->second.process, 0);
    WaitForSingleObject(it->second.process, 2000);
    closeChild(it->second);
    g_children.erase(it);
    lua_pushboolean(L, 1);
    return 1;
}

int l_proc_quit(lua_State* L) {
    int id = static_cast<int>(luaL_checknumber(L, 1));
    lua_Number g = lua_tonumber(L, 2);
    DWORD grace = g >= 1 && g <= 60000 ? static_cast<DWORD>(g) : QUIT_GRACE_MS;
    std::lock_guard<std::mutex> lk(g_mx);
    auto it = g_children.find(id);
    if (it == g_children.end() || !askQuit(it->second)) { lua_pushboolean(L, 0); return 1; }
    HANDLE dup = nullptr, th = nullptr;
    if (DuplicateHandle(GetCurrentProcess(), it->second.process, GetCurrentProcess(), &dup, 0, FALSE,
                        DUPLICATE_SAME_ACCESS)) {
        Watch* w = new Watch{ dup, grace };
        th = CreateThread(nullptr, 0, watchQuit, w, 0, nullptr);
        if (th) CloseHandle(th);
        else { CloseHandle(dup); delete w; }
    }
    if (!th) TerminateProcess(it->second.process, PROC_KILLED);   // nobody to watch it: as before
    lua_pushboolean(L, 1);
    return 1;
}

// Every adapter's outputs, numbered the way ffmpeg's ddagrab numbers them
// (output_idx counts per adapter; a non-zero adapter is chosen with
// -init_hw_device d3d11va=<name>:<adapter>), with their desktop rectangles:
//   { { adapter = 0, idx = 0, x =, y =, w =, h =, name = '\\.\DISPLAY1', gpu = '...' }, ... }
// Virtual monitors (Parsec VDA and other indirect displays) sit on their own adapter.
int l_display_outputs(lua_State* L) {
    lua_createtable(L, 4, 0);
    IDXGIFactory1* f = nullptr;
    if (FAILED(CreateDXGIFactory1(__uuidof(IDXGIFactory1), reinterpret_cast<void**>(&f))) || !f) return 1;
    int n = 0;
    IDXGIAdapter1* a = nullptr;
    for (UINT ai = 0; SUCCEEDED(f->EnumAdapters1(ai, &a)) && a; ++ai) {
        DXGI_ADAPTER_DESC1 ad{};
        char gpu[128] = {};
        if (SUCCEEDED(a->GetDesc1(&ad)))
            WideCharToMultiByte(CP_UTF8, 0, ad.Description, -1, gpu, sizeof gpu - 1, nullptr, nullptr);
        IDXGIOutput* o = nullptr;
        for (UINT i = 0; SUCCEEDED(a->EnumOutputs(i, &o)) && o; ++i) {
            DXGI_OUTPUT_DESC d{};
            if (SUCCEEDED(o->GetDesc(&d))) {
                const RECT& r = d.DesktopCoordinates;
                char name[64] = {};
                WideCharToMultiByte(CP_UTF8, 0, d.DeviceName, -1, name, sizeof name - 1, nullptr, nullptr);
                lua_createtable(L, 0, 8);
                lua_pushinteger(L, static_cast<lua_Integer>(ai)); lua_setfield(L, -2, "adapter");
                lua_pushinteger(L, static_cast<lua_Integer>(i)); lua_setfield(L, -2, "idx");
                lua_pushinteger(L, r.left); lua_setfield(L, -2, "x");
                lua_pushinteger(L, r.top); lua_setfield(L, -2, "y");
                lua_pushinteger(L, r.right - r.left); lua_setfield(L, -2, "w");
                lua_pushinteger(L, r.bottom - r.top); lua_setfield(L, -2, "h");
                lua_pushstring(L, name); lua_setfield(L, -2, "name");
                lua_pushstring(L, gpu); lua_setfield(L, -2, "gpu");
                lua_rawseti(L, -2, ++n);
            }
            o->Release();
            o = nullptr;
        }
        a->Release();
        a = nullptr;
    }
    f->Release();
    return 1;
}

int l_klv_start(lua_State* L) {
    const char* host = luaL_checklstring(L, 1, nullptr);
    int port = static_cast<int>(luaL_checknumber(L, 2));
    const int ttl = static_cast<int>(luaL_optnumber(L, 3, 1));
    const char* iface = luaL_optlstring(L, 4, "", nullptr);
    int local = 0;
    std::string err;
    klv::Relay* r = klv::open(host, port, ttl, iface, local, err);
    if (!r) { lua_pushnil(L); lua_pushstring(L, err.c_str()); return 2; }
    std::lock_guard<std::mutex> lk(g_mx);
    int id = g_nextId++;
    g_relays[id] = r;
    lua_pushinteger(L, id);
    lua_pushinteger(L, local);
    lua_pushinteger(L, port);
    return 3;
}

int l_klv_set(lua_State* L) {
    int id = static_cast<int>(luaL_checknumber(L, 1));
    size_t n = 0;
    const char* s = luaL_checklstring(L, 2, &n);
    std::lock_guard<std::mutex> lk(g_mx);
    auto it = g_relays.find(id);
    if (it != g_relays.end()) klv::set(it->second, std::string(s, n));
    lua_pushboolean(L, it != g_relays.end());
    return 1;
}

int l_klv_stop(lua_State* L) {
    int id = static_cast<int>(luaL_checknumber(L, 1));
    std::lock_guard<std::mutex> lk(g_mx);
    auto it = g_relays.find(id);
    if (it == g_relays.end()) { lua_pushboolean(L, 0); return 1; }
    klv::close(it->second);
    g_relays.erase(it);
    lua_pushboolean(L, 1);
    return 1;
}

// The time of a KLV sample: os.time() only has whole seconds.
int l_utc_us(lua_State* L) {
    FILETIME ft;
    GetSystemTimePreciseAsFileTime(&ft);
    const ULONGLONG t = (static_cast<ULONGLONG>(ft.dwHighDateTime) << 32) | ft.dwLowDateTime;
    lua_pushnumber(L, static_cast<double>((t - 116444736000000000ULL) / 10));   // 100 ns since 1601
    return 1;
}

int l_uuid(lua_State* L) {
    unsigned char b[16];
    if (BCryptGenRandom(nullptr, b, sizeof b, BCRYPT_USE_SYSTEM_PREFERRED_RNG) != 0) { lua_pushnil(L); return 1; }
    b[6] = static_cast<unsigned char>((b[6] & 0x0F) | 0x40);
    b[8] = static_cast<unsigned char>((b[8] & 0x3F) | 0x80);
    lua_pushlstring(L, reinterpret_cast<const char*>(b), sizeof b);
    return 1;
}

}  // namespace

// Stops every child (gateway shutdown): those that take keys get
// SHUTDOWN_GRACE_MS, all together, to quit by themselves.
void proc_stop_all() {
    std::lock_guard<std::mutex> lk(g_mx);
    std::map<int, bool> asked;
    for (auto& kv : g_children) asked[kv.first] = askQuit(kv.second);
    const ULONGLONG end = GetTickCount64() + SHUTDOWN_GRACE_MS;
    for (auto& kv : g_children) {
        ULONGLONG now = GetTickCount64();
        DWORD left = asked[kv.first] && now < end ? static_cast<DWORD>(end - now) : 0;
        if (WaitForSingleObject(kv.second.process, left) == WAIT_TIMEOUT) TerminateProcess(kv.second.process, 0);
        if (kv.second.drain) WaitForSingleObject(kv.second.drain, DRAIN_MS);   // its last lines
        closeChild(kv.second);
    }
    g_children.clear();
    for (auto& kv : g_relays) klv::close(kv.second);
    g_relays.clear();
}

void proc_open(lua_State* L) {
    static const luaL_Reg fns[] = {
        {"proc_start", l_proc_start}, {"proc_alive", l_proc_alive}, {"proc_stop", l_proc_stop},
        {"proc_quit", l_proc_quit},
        {"klv_start", l_klv_start}, {"klv_set", l_klv_set}, {"klv_stop", l_klv_stop},
        {"utc_us", l_utc_us}, {"uuid", l_uuid},
        {"display_outputs", l_display_outputs},
        {nullptr, nullptr}};
    luaL_register(L, "armatak_sadl", fns);
    lua_settop(L, -2);
}
