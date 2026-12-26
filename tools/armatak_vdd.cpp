// armatak_vdd.exe -- keeps one Parsec virtual display alive for the TGP video
// stream (docs/tgp-video.md): DCS exports the targeting pod MFCD onto it, so
// the pilot never sees it, and the gateway's ffmpeg captures it from there.
//
//   armatak_vdd.exe [--width 1920] [--height 1080] [--x X --y Y] [--until-exit DCS.exe] [--appear-timeout 600]
//       Adds the display, extends the desktop onto it, puts it at X,Y on the
//       desktop (default: right of the primary monitor; Y can be negative,
//       e.g. above it) at the given resolution and keeps it alive with the
//       driver's pings. With --until-exit it waits for that process to start
//       and then to end (a launcher that exits, such as DCS_updater, is fine).
//       Without it, it runs until `armatak_vdd.exe --stop`.
//   armatak_vdd.exe --wait-ready [seconds]   exit 0 once the display is up
//   armatak_vdd.exe --stop                   remove the display now
//
// No window (Windows subsystem). If this process dies, the driver drops the
// display by itself within about a second, and Windows restores the layout.
// Log: %TEMP%\armatak_vdd.log
#include <windows.h>
#include <setupapi.h>
#include <tlhelp32.h>
#include <cstdio>
#include <cwchar>
#include <share.h>
#include <string>

#pragma comment(lib, "setupapi.lib")
#pragma comment(lib, "user32.lib")

namespace {

// Parsec Virtual Display Adapter interface and IOCTLs (driver 0x2d).
const GUID kVddInterface = {0x00b41627, 0x04c4, 0x429e, {0xa2, 0x6e, 0x02, 0x65, 0xcf, 0x50, 0xc8, 0xfa}};
enum : DWORD { kAdd = 0x0022e004, kRemove = 0x0022a008, kUpdate = 0x0022a00c, kVersion = 0x0022e010 };

const wchar_t* kMutex = L"Local\\ArmaTAK_VDD";
const wchar_t* kReady = L"Local\\ArmaTAK_VDD_Ready";
const wchar_t* kStop = L"Local\\ArmaTAK_VDD_Stop";

FILE* g_log = nullptr;
SRWLOCK g_logLock = SRWLOCK_INIT;   // two threads log

void logf(const wchar_t* fmt, ...) {
    if (!g_log) return;
    AcquireSRWLockExclusive(&g_logLock);
    SYSTEMTIME t;
    GetLocalTime(&t);
    fwprintf(g_log, L"%02d:%02d:%02d ", t.wHour, t.wMinute, t.wSecond);
    va_list a;
    va_start(a, fmt);
    vfwprintf(g_log, fmt, a);
    va_end(a);
    fputwc(L'\n', g_log);
    fflush(g_log);
    ReleaseSRWLockExclusive(&g_logLock);
}

HANDLE openVdd() {
    HDEVINFO di = SetupDiGetClassDevsW(&kVddInterface, nullptr, nullptr, DIGCF_PRESENT | DIGCF_DEVICEINTERFACE);
    if (di == INVALID_HANDLE_VALUE) return INVALID_HANDLE_VALUE;
    HANDLE h = INVALID_HANDLE_VALUE;
    SP_DEVICE_INTERFACE_DATA d{sizeof d};
    for (DWORD i = 0; h == INVALID_HANDLE_VALUE && SetupDiEnumDeviceInterfaces(di, nullptr, &kVddInterface, i, &d); ++i) {
        DWORD need = 0;
        SetupDiGetDeviceInterfaceDetailW(di, &d, nullptr, 0, &need, nullptr);
        if (!need) continue;
        auto* det = static_cast<SP_DEVICE_INTERFACE_DETAIL_DATA_W*>(calloc(1, need));
        if (!det) break;
        det->cbSize = sizeof(SP_DEVICE_INTERFACE_DETAIL_DATA_W);
        if (SetupDiGetDeviceInterfaceDetailW(di, &d, det, need, nullptr, nullptr))
            h = CreateFileW(det->DevicePath, GENERIC_READ | GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr,
                            OPEN_EXISTING,
                            FILE_ATTRIBUTE_NORMAL | FILE_FLAG_NO_BUFFERING | FILE_FLAG_OVERLAPPED | FILE_FLAG_WRITE_THROUGH,
                            nullptr);
        free(det);
    }
    SetupDiDestroyDeviceInfoList(di);
    return h;
}

DWORD vddIo(HANDLE h, DWORD code, const void* data, size_t n, bool* ok = nullptr) {
    BYTE in[32] = {};
    if (data && n) memcpy(in, data, n < sizeof in ? n : sizeof in);
    DWORD out = 0, got = 0;
    OVERLAPPED ov{};
    ov.hEvent = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    DeviceIoControl(h, code, in, sizeof in, &out, sizeof out, nullptr, &ov);
    BOOL r = GetOverlappedResultEx(h, &ov, &got, 5000, FALSE);
    if (ok) *ok = r != FALSE;
    CloseHandle(ov.hEvent);
    return out;
}

void vddRemove(HANDLE h, int idx) {
    UINT16 v = static_cast<UINT16>(((idx & 0xFF) << 8) | ((idx >> 8) & 0xFF));
    bool ok = false;
    vddIo(h, kRemove, &v, sizeof v, &ok);
    vddIo(h, kUpdate, nullptr, 0);
    logf(L"display %d removed (ok=%d)", idx, ok);
}

// The \\.\DISPLAYn device whose monitor is the Parsec virtual one ("PSCCDD").
std::wstring findVirtual(bool* attached) {
    DISPLAY_DEVICEW ad{sizeof ad};
    for (DWORD i = 0; EnumDisplayDevicesW(nullptr, i, &ad, 0); ++i, ad.cb = sizeof ad) {
        DISPLAY_DEVICEW md{sizeof md};
        for (DWORD j = 0; EnumDisplayDevicesW(ad.DeviceName, j, &md, 0); ++j, md.cb = sizeof md) {
            if (wcsstr(md.DeviceID, L"PSCCDD")) {
                if (attached) *attached = (ad.StateFlags & DISPLAY_DEVICE_ATTACHED_TO_DESKTOP) != 0;
                return ad.DeviceName;
            }
        }
    }
    return std::wstring();
}

// Where the virtual display goes (desktop pixels); x < -100000: right of the primary.
int g_x = -1000000, g_y = 0;
int wantX() { return g_x < -100000 ? GetSystemMetrics(SM_CXSCREEN) : g_x; }

// Extends the desktop onto the virtual display (Win+P > Extend) and places it
// at wantX(), g_y at w x h. -> true when it is in place
bool placeVirtual(int w, int h) {
    bool attached = false;
    std::wstring dev = findVirtual(&attached);
    if (dev.empty()) return false;
    if (!attached) {
        LONG r = SetDisplayConfig(0, nullptr, 0, nullptr, SDC_APPLY | SDC_TOPOLOGY_EXTEND);
        logf(L"extend desktop: %ld", r);
        Sleep(1000);
        dev = findVirtual(&attached);
        if (dev.empty() || !attached) return false;
    }
    int px = wantX(), py = g_y;   // physical pixels (per-monitor DPI aware)
    DEVMODEW dm{};
    dm.dmSize = sizeof dm;
    if (!EnumDisplaySettingsW(dev.c_str(), ENUM_CURRENT_SETTINGS, &dm)) return false;
    if (dm.dmPosition.x == px && dm.dmPosition.y == py &&
        static_cast<int>(dm.dmPelsWidth) == w && static_cast<int>(dm.dmPelsHeight) == h) return true;
    dm.dmFields = DM_POSITION | DM_PELSWIDTH | DM_PELSHEIGHT;
    dm.dmPosition.x = px;
    dm.dmPosition.y = py;
    dm.dmPelsWidth = w;
    dm.dmPelsHeight = h;
    LONG r = ChangeDisplaySettingsExW(dev.c_str(), &dm, nullptr, CDS_UPDATEREGISTRY | CDS_NORESET, nullptr);
    LONG r2 = ChangeDisplaySettingsExW(nullptr, nullptr, nullptr, 0, nullptr);
    logf(L"%s -> %dx%d at %d,%d: %ld/%ld", dev.c_str(), w, h, px, py, r, r2);
    if (r != DISP_CHANGE_SUCCESSFUL) {   // a mode the driver lacks: keep its own, still at px,py
        dm.dmFields = DM_POSITION;
        ChangeDisplaySettingsExW(dev.c_str(), &dm, nullptr, CDS_UPDATEREGISTRY | CDS_NORESET, nullptr);
        ChangeDisplaySettingsExW(nullptr, nullptr, nullptr, 0, nullptr);
    }
    return true;
}

// The driver drops every display if it misses its pings for about a second.
// Ping from a thread of its own at high priority, so a slow display or
// process call in the main loop can't starve it (2026-12-22: the display
// vanished the moment DCS.exe started, on a hybrid AMD + NVIDIA laptop,
// while the main loop also did the pings).
struct Pinger { HANDLE v; HANDLE stop; };
DWORD WINAPI pingLoop(LPVOID p) {
    auto* pg = static_cast<Pinger*>(p);
    SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_TIME_CRITICAL);
    ULONGLONG last = GetTickCount64();
    while (WaitForSingleObject(pg->stop, 100) == WAIT_TIMEOUT) {
        vddIo(pg->v, kUpdate, nullptr, 0);
        ULONGLONG now = GetTickCount64();
        if (now - last > 700) logf(L"ping gap %llu ms", now - last);
        last = now;
    }
    return 0;
}

bool processRunning(const wchar_t* exe) {
    HANDLE s = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
    if (s == INVALID_HANDLE_VALUE) return false;
    PROCESSENTRY32W pe{sizeof pe};
    bool found = false;
    for (BOOL ok = Process32FirstW(s, &pe); ok && !found; ok = Process32NextW(s, &pe))
        found = _wcsicmp(pe.szExeFile, exe) == 0;
    CloseHandle(s);
    return found;
}

const wchar_t* argAfter(int argc, wchar_t** argv, const wchar_t* name) {
    for (int i = 1; i + 1 < argc; ++i) if (_wcsicmp(argv[i], name) == 0) return argv[i + 1];
    return nullptr;
}
bool hasArg(int argc, wchar_t** argv, const wchar_t* name) {
    for (int i = 1; i < argc; ++i) if (_wcsicmp(argv[i], name) == 0) return true;
    return false;
}

int run(int argc, wchar_t** argv) {
    if (hasArg(argc, argv, L"--wait-ready")) {
        const wchar_t* s = argAfter(argc, argv, L"--wait-ready");
        DWORD secs = s ? static_cast<DWORD>(_wtoi(s)) : 20;
        for (DWORD t = 0; t <= secs * 10; ++t) {
            HANDLE e = OpenEventW(SYNCHRONIZE, FALSE, kReady);
            if (e) {
                DWORD w = WaitForSingleObject(e, 0);
                CloseHandle(e);
                if (w == WAIT_OBJECT_0) return 0;
            }
            Sleep(100);
        }
        return 1;
    }
    if (hasArg(argc, argv, L"--stop")) {
        HANDLE e = OpenEventW(EVENT_MODIFY_STATE, FALSE, kStop);
        if (!e) return 1;
        SetEvent(e);
        CloseHandle(e);
        return 0;
    }

    const wchar_t* sw = argAfter(argc, argv, L"--width");
    const wchar_t* sh = argAfter(argc, argv, L"--height");
    const wchar_t* until = argAfter(argc, argv, L"--until-exit");
    const wchar_t* sappear = argAfter(argc, argv, L"--appear-timeout");
    int w = sw ? _wtoi(sw) : 1920, h = sh ? _wtoi(sh) : 1080;
    const wchar_t* sx = argAfter(argc, argv, L"--x");
    const wchar_t* sy = argAfter(argc, argv, L"--y");
    if (sx && sy) { g_x = _wtoi(sx); g_y = _wtoi(sy); }
    DWORD appear = sappear ? static_cast<DWORD>(_wtoi(sappear)) : 600;

    HANDLE mx = CreateMutexW(nullptr, TRUE, kMutex);
    if (GetLastError() == ERROR_ALREADY_EXISTS) { logf(L"already running"); return 3; }
    HANDLE ready = CreateEventW(nullptr, TRUE, FALSE, kReady);
    HANDLE stop = CreateEventW(nullptr, TRUE, FALSE, kStop);

    HANDLE v = openVdd();
    if (v == INVALID_HANDLE_VALUE) { logf(L"Parsec Virtual Display Adapter not found (%lu)", GetLastError()); return 1; }
    bool ok = false;
    DWORD ver = vddIo(v, kVersion, nullptr, 0, &ok);
    int idx = static_cast<int>(vddIo(v, kAdd, nullptr, 0, &ok));
    vddIo(v, kUpdate, nullptr, 0);
    logf(L"driver 0x%lx, display %d added (ok=%d), want %dx%d%s%s", ver, idx, ok, w, h,
         until ? L", until " : L"", until ? until : L"");
    if (!ok) { CloseHandle(v); return 1; }

    SetPriorityClass(GetCurrentProcess(), ABOVE_NORMAL_PRIORITY_CLASS);
    HANDLE pingStop = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    Pinger pg{v, pingStop};
    HANDLE pinger = CreateThread(nullptr, 0, pingLoop, &pg, 0, nullptr);

    bool placed = false, seen = false;
    ULONGLONG start = GetTickCount64(), lastPlace = 0, lostAt = start;
    for (;;) {
        ULONGLONG now = GetTickCount64();
        // Windows can drop the display off the desktop again (tested
        // 2026-12-22: it was detached by the time DCS opened, while the
        // driver still had it), so keep checking and put it back.
        if (placed && now - lastPlace >= 1000) {
            lastPlace = now;
            bool attached = false;
            std::wstring dev = findVirtual(&attached);
            DEVMODEW cur{};
            cur.dmSize = sizeof cur;
            bool where = !dev.empty() && attached && EnumDisplaySettingsW(dev.c_str(), ENUM_CURRENT_SETTINGS, &cur) &&
                         cur.dmPosition.x == wantX() && cur.dmPosition.y == g_y;
            if (!where) {
                logf(L"display %s (%s): putting it back", dev.empty() ? L"gone" : (attached ? L"moved" : L"detached"),
                     dev.c_str());
                ResetEvent(ready);
                placed = false;
                lostAt = now;
                if (dev.empty()) {   // the driver dropped it: add a new one
                    vddRemove(v, idx);
                    bool aok = false;
                    idx = static_cast<int>(vddIo(v, kAdd, nullptr, 0, &aok));
                    vddIo(v, kUpdate, nullptr, 0);
                    logf(L"display %d re-added (ok=%d)", idx, aok);
                }
            }
        }
        if (!placed && now - lastPlace >= 500) {
            lastPlace = now;
            placed = placeVirtual(w, h);
            if (placed) { SetEvent(ready); logf(L"display ready"); }
            else if (now - lostAt > 20000) { logf(L"display did not come up in 20 s"); break; }
        }
        if (WaitForSingleObject(stop, 100) == WAIT_OBJECT_0) { logf(L"stop requested"); break; }
        if (until && now - start > 1000) {
            static ULONGLONG lastCheck = 0;
            if (now - lastCheck >= 1000) {
                lastCheck = now;
                bool running = processRunning(until);
                if (running && !seen) { seen = true; logf(L"%s started", until); }
                if (!running && seen) { logf(L"%s exited", until); break; }
                if (!seen && now - start > appear * 1000ULL) { logf(L"%s never started", until); break; }
            }
        }
    }
    SetEvent(pingStop);
    if (pinger) { WaitForSingleObject(pinger, 2000); CloseHandle(pinger); }
    CloseHandle(pingStop);
    vddRemove(v, idx);
    CloseHandle(v);
    CloseHandle(stop);
    CloseHandle(ready);
    ReleaseMutex(mx);
    CloseHandle(mx);
    return 0;
}

}  // namespace

int WINAPI wWinMain(HINSTANCE, HINSTANCE, PWSTR, int) {
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    wchar_t path[MAX_PATH];
    DWORD n = GetTempPathW(MAX_PATH, path);
    if (n && n < MAX_PATH - 20) {
        wcscat_s(path, L"armatak_vdd.log");
        g_log = _wfsopen(path, L"a, ccs=UTF-8", _SH_DENYNO);   // readable while it runs
    }
    int rc = run(__argc, __wargv);
    if (g_log) fclose(g_log);
    return rc;
}
