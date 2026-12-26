// armatak_vdd.exe -- keeps one virtual display alive for the TGP video
// stream (docs/tgp-video.md): DCS exports the targeting pod MFCD onto it, so
// the pilot never sees it, and the gateway's ffmpeg captures it from there.
//
// Two drivers can provide the display (--driver parsec|vdd|auto, default auto:
// Parsec if its adapter is there, else the open-source one):
//   parsec  Parsec Virtual Display Adapter (proprietary), driven by IOCTLs.
//   vdd     VirtualDrivers/Virtual-Display-Driver (MIT, "MttVDD"), driven by
//           its named pipe and C:\VirtualDisplayDriver\vdd_settings.xml. It
//           always has at least one display while its device is enabled and
//           needs no pings, so here the display is attached to the desktop
//           for the run and detached again at the end, not added and removed.
//
//   armatak_vdd.exe [--width 1920] [--height 1080] [--x X --y Y] [--until-exit DCS.exe] [--appear-timeout 600]
//                   [--driver auto|parsec|vdd]
//       Adds the display, extends the desktop onto it, puts it at X,Y on the
//       desktop (default: right of the primary monitor; Y can be negative,
//       e.g. above it) at the given resolution and keeps it alive with the
//       driver's pings. With --until-exit it waits for that process to start
//       and then to end (a launcher that exits, such as DCS_updater, is fine).
//       Without it, it runs until `armatak_vdd.exe --stop`.
//   armatak_vdd.exe --wait-ready [seconds]   exit 0 once the display is up
//   armatak_vdd.exe --stop                   remove the display now
//   armatak_vdd.exe --detach                 open-source driver only: take its display off
//                                            the desktop (after installing it, or after a crash)
// Any other option (--help, a typo) shows this usage and exits with 2; it adds no display.
//
// No window (Windows subsystem). If this process dies, the Parsec driver drops
// the display by itself within about a second, and Windows restores the
// layout. The open-source driver's display stays attached until the next run
// ends (or until it is disconnected in Windows' display settings).
// Log: %TEMP%\armatak_vdd.log
#include <windows.h>
#include <setupapi.h>
#include <tlhelp32.h>
#include <cstdio>
#include <cstring>
#include <cwchar>
#include <cwctype>
#include <share.h>
#include <string>
#include <vector>

#pragma comment(lib, "setupapi.lib")
#pragma comment(lib, "user32.lib")
#pragma comment(lib, "advapi32.lib")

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

// The monitor ID of the virtual display: Parsec's "PSCCDD", or the open-source
// driver's "MTT1337" (the manufacturer and product of the EDID in its Driver.cpp).
const wchar_t* g_monId = L"PSCCDD";
bool g_open = false;   // the open-source driver is in use

// The \\.\DISPLAYn device whose monitor is the virtual one.
std::wstring findVirtual(bool* attached) {
    DISPLAY_DEVICEW ad{sizeof ad};
    for (DWORD i = 0; EnumDisplayDevicesW(nullptr, i, &ad, 0); ++i, ad.cb = sizeof ad) {
        DISPLAY_DEVICEW md{sizeof md};
        for (DWORD j = 0; EnumDisplayDevicesW(ad.DeviceName, j, &md, 0); ++j, md.cb = sizeof md) {
            if (wcsstr(md.DeviceID, g_monId)) {
                if (attached) *attached = (ad.StateFlags & DISPLAY_DEVICE_ATTACHED_TO_DESKTOP) != 0;
                return ad.DeviceName;
            }
        }
    }
    return std::wstring();
}

// ---------------------------------------------------------------- display paths
// Windows can show a new display duplicated with the main one (Win+P > Duplicate).
// Then the virtual monitor and the laptop panel share one \\.\DISPLAYn source,
// and a ChangeDisplaySettingsEx on that source would act on the panel too.
// So every change that takes the virtual display off the desktop goes through
// the display paths instead, and touches only the virtual display's own path.

bool pathHasMonitor(const DISPLAYCONFIG_PATH_INFO& p, const wchar_t* monId) {
    DISPLAYCONFIG_TARGET_DEVICE_NAME tn{};
    tn.header.type = DISPLAYCONFIG_DEVICE_INFO_GET_TARGET_NAME;
    tn.header.size = sizeof tn;
    tn.header.adapterId = p.targetInfo.adapterId;
    tn.header.id = p.targetInfo.id;
    if (DisplayConfigGetDeviceInfo(&tn.header) != ERROR_SUCCESS) return false;
    std::wstring path = tn.monitorDevicePath, id = monId;
    for (auto& c : path) c = towupper(c);
    for (auto& c : id) c = towupper(c);
    return path.find(id) != std::wstring::npos;
}
bool pathIsVirtual(const DISPLAYCONFIG_PATH_INFO& p) { return pathHasMonitor(p, g_monId); }

bool queryActive(std::vector<DISPLAYCONFIG_PATH_INFO>& paths, std::vector<DISPLAYCONFIG_MODE_INFO>& modes) {
    for (int t = 0; t < 5; ++t) {
        UINT32 np = 0, nm = 0;
        if (GetDisplayConfigBufferSizes(QDC_ONLY_ACTIVE_PATHS, &np, &nm) != ERROR_SUCCESS) return false;
        paths.resize(np);
        modes.resize(nm);
        LONG r = QueryDisplayConfig(QDC_ONLY_ACTIVE_PATHS, &np, paths.data(), &nm, modes.data(), nullptr);
        if (r == ERROR_INSUFFICIENT_BUFFER) continue;   // changed in between
        if (r != ERROR_SUCCESS) return false;
        paths.resize(np);
        modes.resize(nm);
        return true;
    }
    return false;
}

// Is the virtual display active and sharing its source with another (real) display?
bool virtualCloned() {
    std::vector<DISPLAYCONFIG_PATH_INFO> paths;
    std::vector<DISPLAYCONFIG_MODE_INFO> modes;
    if (!queryActive(paths, modes)) return false;
    for (const auto& v : paths) {
        if (!pathIsVirtual(v)) continue;
        for (const auto& o : paths) {
            if (&o == &v || pathIsVirtual(o)) continue;
            if (o.sourceInfo.id == v.sourceInfo.id &&
                o.sourceInfo.adapterId.LowPart == v.sourceInfo.adapterId.LowPart &&
                o.sourceInfo.adapterId.HighPart == v.sourceInfo.adapterId.HighPart) return true;
        }
    }
    return false;
}

// Turns off only the virtual display's own path(s); every other display keeps
// its source, mode and position. -> true when one was turned off
bool detachPaths(const wchar_t* monId) {
    std::vector<DISPLAYCONFIG_PATH_INFO> paths;
    std::vector<DISPLAYCONFIG_MODE_INFO> modes;
    if (!queryActive(paths, modes)) { logf(L"detach: QueryDisplayConfig failed"); return false; }
    std::vector<DISPLAYCONFIG_PATH_INFO> keep;
    for (const auto& p : paths) if (!pathHasMonitor(p, monId)) keep.push_back(p);
    if (keep.size() == paths.size()) return false;   // not on the desktop
    if (keep.empty()) { logf(L"detach: the virtual display is the only one; left as it is"); return false; }
    // Keep only the modes the remaining paths use, and renumber them.
    std::vector<DISPLAYCONFIG_MODE_INFO> km;
    std::vector<UINT32> remap(modes.size(), DISPLAYCONFIG_PATH_MODE_IDX_INVALID);
    auto use = [&](UINT32& idx) {
        if (idx == DISPLAYCONFIG_PATH_MODE_IDX_INVALID || idx >= modes.size()) return;
        if (remap[idx] == DISPLAYCONFIG_PATH_MODE_IDX_INVALID) {
            remap[idx] = static_cast<UINT32>(km.size());
            km.push_back(modes[idx]);
        }
        idx = remap[idx];
    };
    for (auto& p : keep) { use(p.sourceInfo.modeInfoIdx); use(p.targetInfo.modeInfoIdx); }
    LONG r = SetDisplayConfig(static_cast<UINT32>(keep.size()), keep.data(), static_cast<UINT32>(km.size()), km.data(),
                              SDC_APPLY | SDC_USE_SUPPLIED_DISPLAY_CONFIG | SDC_ALLOW_CHANGES | SDC_SAVE_TO_DATABASE);
    logf(L"detach %ls display path (%u of %u paths kept): %ld", monId,
         static_cast<unsigned>(keep.size()), static_cast<unsigned>(paths.size()), r);
    return r == ERROR_SUCCESS;
}
bool detachVirtualPath() { return detachPaths(g_monId); }

// Where the virtual display goes (desktop pixels); x < -100000: right of the primary.
int g_x = -1000000, g_y = 0;
int wantX() { return g_x < -100000 ? GetSystemMetrics(SM_CXSCREEN) : g_x; }

// Extends the desktop onto the virtual display (Win+P > Extend) and places it
// at wantX(), g_y at w x h. -> true when it is in place
bool placeVirtual(int w, int h) {
    if (virtualCloned()) {   // duplicated with a real display: take it off first, then extend
        logf(L"virtual display is duplicated with another display");
        detachVirtualPath();
        Sleep(500);
    }
    bool attached = false;
    std::wstring dev = findVirtual(&attached);
    if (dev.empty()) return false;
    if (!attached && g_open) {
        // This driver's display is always there, detached between runs:
        // attach just it, not every display Windows has detached.
        DEVMODEW am{};
        am.dmSize = sizeof am;
        am.dmFields = DM_POSITION | DM_PELSWIDTH | DM_PELSHEIGHT;
        am.dmPosition.x = wantX();
        am.dmPosition.y = g_y;
        am.dmPelsWidth = w;
        am.dmPelsHeight = h;
        LONG r = ChangeDisplaySettingsExW(dev.c_str(), &am, nullptr, CDS_UPDATEREGISTRY | CDS_NORESET, nullptr);
        LONG r2 = ChangeDisplaySettingsExW(nullptr, nullptr, nullptr, 0, nullptr);
        logf(L"attach %s: %ld/%ld", dev.c_str(), r, r2);
        Sleep(500);
        dev = findVirtual(&attached);
        if (dev.empty()) return false;
    }
    if (!attached) {
        LONG r = SetDisplayConfig(0, nullptr, 0, nullptr, SDC_APPLY | SDC_TOPOLOGY_EXTEND);
        logf(L"extend desktop: %ld", r);
        Sleep(1000);
        // Extend attaches every connected display. The open-source driver always
        // keeps one connected, so with both drivers installed a Parsec run would
        // put that one on the desktop too: take it off again.
        if (!g_open) detachPaths(L"MTT1337");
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

// ---------------------------------------------------------------- open-source driver
// VirtualDrivers/Virtual-Display-Driver, release 26.12.2, "Virtual Display
// Driver (HDR)/MttVDD/Driver.cpp":
//  - hardware ID Root\MttVDD, display class (MttVDD.inf);
//  - control pipe \\.\pipe\MTTVirtualDisplayPipe, open to everyone, one
//    command per connection as UTF-16 text: PING (answers PONG),
//    RELOAD_DRIVER (reads vdd_settings.xml again and re-creates the
//    monitors), SETDISPLAYCOUNT n (writes <count> and reloads), ...; while a
//    client is connected the driver also sends its log lines down the pipe;
//  - vdd_settings.xml in C:\VirtualDisplayDriver (or the folder in
//    HKLM\SOFTWARE\MikeTheTech\VirtualDisplayDriver, VDDPATH) holds
//    <monitors><count> and the <resolutions> list; a count of 0 is read as 1,
//    so a display cannot be removed, only detached from the desktop.
const wchar_t* kOpenPipe = L"\\\\.\\pipe\\MTTVirtualDisplayPipe";
const GUID kDisplayClass = {0x4d36e968, 0xe325, 0x11ce, {0xbf, 0xc1, 0x08, 0x00, 0x2b, 0xe1, 0x03, 0x18}};

// A display adapter with hardware ID Root\MttVDD (or MttVDD) is installed.
bool openDriverPresent() {
    HDEVINFO di = SetupDiGetClassDevsW(&kDisplayClass, nullptr, nullptr, DIGCF_PRESENT);
    if (di == INVALID_HANDLE_VALUE) return false;
    bool found = false;
    SP_DEVINFO_DATA d{};
    d.cbSize = sizeof d;
    for (DWORD i = 0; !found && SetupDiEnumDeviceInfo(di, i, &d); ++i) {
        wchar_t ids[1024] = {};   // REG_MULTI_SZ
        if (!SetupDiGetDeviceRegistryPropertyW(di, &d, SPDRP_HARDWAREID, nullptr, reinterpret_cast<BYTE*>(ids),
                                               sizeof ids - 2 * sizeof(wchar_t), nullptr)) continue;
        for (const wchar_t* p = ids; *p && !found; p += wcslen(p) + 1)
            found = _wcsicmp(p, L"Root\\MttVDD") == 0 || _wcsicmp(p, L"MttVDD") == 0;
    }
    SetupDiDestroyDeviceInfoList(di);
    return found;
}

// Sends one command and reads what the driver sends back until it closes the
// pipe (it does once the command is done) or waitMs is over. -> sent
bool openPipe(const wchar_t* cmd, std::string* reply = nullptr, DWORD waitMs = 15000) {
    HANDLE p = INVALID_HANDLE_VALUE;
    for (int t = 0; t < 20 && p == INVALID_HANDLE_VALUE; ++t) {   // the driver serves one client at a time
        p = CreateFileW(kOpenPipe, GENERIC_READ | GENERIC_WRITE, 0, nullptr, OPEN_EXISTING, FILE_FLAG_OVERLAPPED, nullptr);
        if (p != INVALID_HANDLE_VALUE) break;
        if (GetLastError() == ERROR_PIPE_BUSY) WaitNamedPipeW(kOpenPipe, 500);
        else Sleep(100);
    }
    if (p == INVALID_HANDLE_VALUE) { logf(L"driver pipe: cannot open (%lu)", GetLastError()); return false; }
    OVERLAPPED ov{};
    ov.hEvent = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    DWORD n = 0;
    bool sent = WriteFile(p, cmd, static_cast<DWORD>(wcslen(cmd) * sizeof(wchar_t)), nullptr, &ov) ||
                GetLastError() == ERROR_IO_PENDING;
    sent = sent && GetOverlappedResultEx(p, &ov, &n, 5000, FALSE);
    ULONGLONG end = GetTickCount64() + waitMs;
    while (sent) {
        ULONGLONG now = GetTickCount64();
        if (now >= end) { CancelIo(p); break; }
        char buf[512];
        ResetEvent(ov.hEvent);
        if (!ReadFile(p, buf, sizeof buf, nullptr, &ov) && GetLastError() != ERROR_IO_PENDING &&
            GetLastError() != ERROR_MORE_DATA) break;   // closed
        if (!GetOverlappedResultEx(p, &ov, &n, static_cast<DWORD>(end - now), FALSE) &&
            GetLastError() != ERROR_MORE_DATA) {
            if (GetLastError() == WAIT_TIMEOUT || GetLastError() == ERROR_IO_INCOMPLETE) {
                CancelIo(p);
                GetOverlappedResult(p, &ov, &n, TRUE);
            }
            break;
        }
        if (reply && reply->size() < 4096) reply->append(buf, n);
    }
    CloseHandle(ov.hEvent);
    CloseHandle(p);
    logf(L"driver pipe: %s%s", cmd, sent ? L"" : L" (not sent)");
    return sent;
}

std::wstring openSettingsFile() {
    std::wstring dir = L"C:\\VirtualDisplayDriver";
    wchar_t path[MAX_PATH] = {};
    DWORD size = sizeof path - sizeof(wchar_t);
    if (RegGetValueW(HKEY_LOCAL_MACHINE, L"SOFTWARE\\MikeTheTech\\VirtualDisplayDriver", L"VDDPATH", RRF_RT_REG_SZ, nullptr,
                     path, &size) == ERROR_SUCCESS && path[0]) dir = path;
    return dir + L"\\vdd_settings.xml";
}

// The device lists a w x h mode. -> 1 yes, 0 no, -1 it lists no modes at all
int hasMode(const std::wstring& dev, int w, int h) {
    DEVMODEW dm{};
    dm.dmSize = sizeof dm;
    DWORD i = 0;
    for (; EnumDisplaySettingsW(dev.c_str(), i, &dm); ++i)
        if (static_cast<int>(dm.dmPelsWidth) == w && static_cast<int>(dm.dmPelsHeight) == h) return 1;
    return i ? 0 : -1;
}

// Adds a w x h <resolution> to vdd_settings.xml (the driver's own files ship
// 1920x1080, 2560x1440 and 3840x2160). -> true when the file was changed
bool openAddMode(int w, int h) {
    std::wstring file = openSettingsFile();
    FILE* f = _wfsopen(file.c_str(), L"rb", _SH_DENYNO);
    if (!f) { logf(L"%s: cannot read", file.c_str()); return false; }
    std::string xml;
    char buf[4096];
    for (size_t n; (n = fread(buf, 1, sizeof buf, f)) > 0;) xml.append(buf, n);
    fclose(f);
    if (xml.size() >= 2 && (static_cast<unsigned char>(xml[0]) == 0xFF || static_cast<unsigned char>(xml[0]) == 0xFE)) {
        logf(L"%s: UTF-16, left alone", file.c_str());
        return false;
    }
    char want[64];
    snprintf(want, sizeof want, "<width>%d</width>", w);
    char wantH[64];
    snprintf(wantH, sizeof wantH, "<height>%d</height>", h);
    for (size_t at = xml.find(want); at != std::string::npos; at = xml.find(want, at + 1)) {
        size_t next = xml.find_first_not_of(" \t\r\n", at + strlen(want));
        if (next != std::string::npos && xml.compare(next, strlen(wantH), wantH) == 0) return false;   // listed already
    }
    size_t end = xml.find("</resolutions>");
    if (end == std::string::npos) { logf(L"%s: no <resolutions>", file.c_str()); return false; }
    char add[256];
    snprintf(add, sizeof add,
             "    <resolution>\r\n            <width>%d</width>\r\n            <height>%d</height>\r\n"
             "            <refresh_rate>60</refresh_rate>\r\n        </resolution>\r\n    ", w, h);
    xml.insert(end, add);
    CopyFileW(file.c_str(), (file + L".armatak.bak").c_str(), TRUE);   // the first time only
    std::wstring tmp = file + L".armatak.tmp";
    f = _wfsopen(tmp.c_str(), L"wb", _SH_DENYRW);
    bool ok = f && fwrite(xml.data(), 1, xml.size(), f) == xml.size();
    if (f) ok = fclose(f) == 0 && ok;
    ok = ok && MoveFileExW(tmp.c_str(), file.c_str(), MOVEFILE_REPLACE_EXISTING);
    if (!ok) DeleteFileW(tmp.c_str());
    logf(L"%s: %dx%d %s", file.c_str(), w, h, ok ? L"added" : L"not added (no write access?)");
    return ok;
}

// Checks the driver answers, that its display is there and that it has the
// wanted mode. -> false when there is nothing to work with
bool openStart(int w, int h, bool* wasAttached) {
    std::string reply;
    bool sent = openPipe(L"PING", &reply, 3000);
    bool pong = reply.find("PONG") != std::string::npos;
    std::wstring dev;
    for (int t = 0; t < 30 && (dev = findVirtual(wasAttached)).empty(); ++t) Sleep(100);
    // Duplicated with a real display (e.g. right after installing): that is not a
    // state to put back at the end, so treat it as detached.
    if (!dev.empty() && *wasAttached && virtualCloned()) *wasAttached = false;
    logf(L"open-source driver: pipe %s, display %s%s", pong ? L"answers" : (sent ? L"open, no PONG" : L"closed"),
         dev.empty() ? L"not found" : dev.c_str(), dev.empty() ? L"" : (*wasAttached ? L" (attached)" : L" (detached)"));
    if (dev.empty()) {
        if (!sent) { logf(L"Virtual Display Driver not running (device disabled in Device Manager?)"); return false; }
        openPipe(L"RELOAD_DRIVER");
        return true;   // the main loop waits for it
    }
    if (hasMode(dev, w, h) == 0 && openAddMode(w, h)) openPipe(L"RELOAD_DRIVER");
    return true;
}

// Takes the display off the desktop again (Settings > Display > Disconnect this
// display), through its own display path only (see detachVirtualPath).
void openDetach() {
    bool attached = false;
    std::wstring dev = findVirtual(&attached);
    if (dev.empty() || !attached) return;
    detachVirtualPath();
}

// ---------------------------------------------------------------- Parsec keep-alive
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

// Every option, and whether a value follows it. Anything else (--help, a typo)
// must not add a display: it shows the usage and exits with 2.
struct Opt { const wchar_t* name; bool value; };
const Opt kOpts[] = {
    {L"--width", true}, {L"--height", true}, {L"--x", true}, {L"--y", true},
    {L"--until-exit", true}, {L"--appear-timeout", true}, {L"--driver", true},
    {L"--wait-ready", false}, {L"--stop", false}, {L"--detach", false},
};
const wchar_t kUsage[] =
    L"armatak_vdd.exe [--width 1920] [--height 1080] [--x X --y Y] [--until-exit DCS.exe]\n"
    L"                [--appear-timeout 600] [--driver auto|parsec|vdd]\n"
    L"armatak_vdd.exe --wait-ready [seconds]\n"
    L"armatak_vdd.exe --stop\n"
    L"armatak_vdd.exe --detach\n\n"
    L"See docs\\tgp-video.md.";

bool argsOk(int argc, wchar_t** argv) {
    for (int i = 1; i < argc; ++i) {
        const Opt* o = nullptr;
        for (const Opt& k : kOpts) if (_wcsicmp(argv[i], k.name) == 0) { o = &k; break; }
        if (!o) {
            // --wait-ready takes an optional number of seconds
            if (i > 1 && _wcsicmp(argv[i - 1], L"--wait-ready") == 0 && iswdigit(argv[i][0])) continue;
            logf(L"unknown option %ls: nothing done", argv[i]);
            return false;
        }
        if (o->value) {
            if (i + 1 >= argc) { logf(L"%ls needs a value: nothing done", argv[i]); return false; }
            ++i;
        }
    }
    return true;
}

int run(int argc, wchar_t** argv) {
    if (!argsOk(argc, argv)) {
        MessageBoxW(nullptr, kUsage, L"armatak_vdd", MB_OK | MB_ICONINFORMATION);
        return 2;
    }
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

    if (hasArg(argc, argv, L"--detach")) {
        g_monId = L"MTT1337";
        for (int t = 0; t < 50; ++t, Sleep(100)) {   // a display just installed takes a moment
            bool attached = false;
            if (!findVirtual(&attached).empty() && attached) { openDetach(); return 0; }
        }
        return 1;
    }

    const wchar_t* sw = argAfter(argc, argv, L"--width");
    const wchar_t* sh = argAfter(argc, argv, L"--height");
    const wchar_t* until = argAfter(argc, argv, L"--until-exit");
    const wchar_t* sappear = argAfter(argc, argv, L"--appear-timeout");
    int w = sw ? _wtoi(sw) : 1920, h = sh ? _wtoi(sh) : 1080;
    const wchar_t* sx = argAfter(argc, argv, L"--x");
    const wchar_t* sy = argAfter(argc, argv, L"--y");
    if (sx && sy) { g_x = _wtoi(sx); g_y = _wtoi(sy); }
    const wchar_t* sdrv = argAfter(argc, argv, L"--driver");   // auto (default), parsec, vdd
    DWORD appear = sappear ? static_cast<DWORD>(_wtoi(sappear)) : 600;

    HANDLE mx = CreateMutexW(nullptr, TRUE, kMutex);
    if (GetLastError() == ERROR_ALREADY_EXISTS) { logf(L"already running"); return 3; }
    HANDLE ready = CreateEventW(nullptr, TRUE, FALSE, kReady);
    HANDLE stop = CreateEventW(nullptr, TRUE, FALSE, kStop);

    HANDLE v = INVALID_HANDLE_VALUE;
    g_open = sdrv && _wcsicmp(sdrv, L"vdd") == 0;
    if (!g_open) {
        v = openVdd();
        if (v == INVALID_HANDLE_VALUE) {
            DWORD err = GetLastError();
            bool parsecOnly = sdrv && _wcsicmp(sdrv, L"parsec") == 0;
            if (!parsecOnly && openDriverPresent()) g_open = true;
            else {
                logf(parsecOnly ? L"Parsec Virtual Display Adapter not found (%lu)"
                                : L"Parsec Virtual Display Adapter not found (%lu), nor the open-source Virtual Display Driver",
                     err);
                return 1;
            }
        }
    }
    bool ok = false;
    int idx = 0;
    bool wasAttached = false;   // open-source driver: its display was on the desktop already
    if (g_open) {
        g_monId = L"MTT1337";
        logf(L"open-source Virtual Display Driver, want %dx%d%s%s", w, h, until ? L", until " : L"", until ? until : L"");
        if (!openStart(w, h, &wasAttached)) return 1;
    } else {
        DWORD ver = vddIo(v, kVersion, nullptr, 0, &ok);
        idx = static_cast<int>(vddIo(v, kAdd, nullptr, 0, &ok));
        vddIo(v, kUpdate, nullptr, 0);
        logf(L"driver 0x%lx, display %d added (ok=%d), want %dx%d%s%s", ver, idx, ok, w, h,
             until ? L", until " : L"", until ? until : L"");
        if (!ok) { CloseHandle(v); return 1; }
    }

    SetPriorityClass(GetCurrentProcess(), ABOVE_NORMAL_PRIORITY_CLASS);
    HANDLE pingStop = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    Pinger pg{v, pingStop};
    HANDLE pinger = g_open ? nullptr : CreateThread(nullptr, 0, pingLoop, &pg, 0, nullptr);   // no pings to the open-source one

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
                if (dev.empty() && g_open) {   // have the driver re-create its monitors
                    openPipe(L"RELOAD_DRIVER");
                } else if (dev.empty()) {   // the driver dropped it: add a new one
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
    if (g_open) {
        if (!wasAttached) openDetach();   // it cannot be removed; leave it as it was found
    } else {
        vddRemove(v, idx);
        CloseHandle(v);
    }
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
