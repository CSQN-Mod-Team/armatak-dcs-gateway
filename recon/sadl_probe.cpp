// sadl_probe: recon Lua C module for DCS World (A-10C II SADL).
//
// Loaded from a GameGUI hook with require("sadl_probe"). It:
//   * logs every datalink_msg passing through wRadio's datalink communicators
//     (vtable hooks on receive_msg / send_msg; wRadio.dll is not packed),
//   * finds the player's avSADL device through CockpitBase's cockpit context,
//   * can hand a raw J-message string to avSADL::parseIncomingMsg.
// Every call into DCS code is wrapped in SEH so a wrong guess logs instead of
// crashing the game.
#include <windows.h>
#include <cstdio>
#include <cstdint>
#include <cstdarg>
#include <string>
#include <mutex>
#include "lua51.h"
#include "edstr.h"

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

static std::string printable(const char* p, size_t n) {
    std::string s; s.reserve(n);
    for (size_t i = 0; i < n; ++i) {
        unsigned char c = (unsigned char)p[i];
        if (c >= 32 && c < 127) s += (char)c; else { char b[8]; snprintf(b, sizeof b, "<%02X>", c); s += b; }
    }
    return s;
}

static std::string hexdump(const void* p, size_t n) {
    std::string s; const unsigned char* b = (const unsigned char*)p;
    for (size_t i = 0; i < n; ++i) { char t[4]; snprintf(t, sizeof t, "%02x", b[i]); s += t; if ((i & 7) == 7) s += ' '; }
    return s;
}

// ---------------------------------------------------------------- datalink_msg
// Layout seen in wGuidanceDatalinkSystem::makeMessage: 0xA0 bytes, payload
// ed::basic_string<char> at +0x78.
static constexpr size_t kMsgPayloadOff = 0x78;
static constexpr size_t kMsgSize = 0xA0;

// Copies the raw message and its payload text into plain buffers; no C++
// objects here so SEH can be used. Returns payload length or -1 on fault.
static long long copyMsgRaw(const void* msg, unsigned char* raw, char* text, size_t textCap) {
    __try {
        memcpy(raw, msg, kMsgSize);
        const EdStr* s = (const EdStr*)((const char*)msg + kMsgPayloadOff);
        size_t n = s->size < textCap ? s->size : textCap;
        memcpy(text, s->c_str(), n);
        return (long long)s->size;
    } __except (EXCEPTION_EXECUTE_HANDLER) {
        return -1;
    }
}

static void dumpMsgSafe(const char* tag, void* self, const void* msg) {
    unsigned char raw[kMsgSize];
    static thread_local char text[4096];
    long long n = copyMsgRaw(msg, raw, text, sizeof text);
    if (n < 0) { logf("%s this=%p msg=%p <exception while dumping>", tag, self, msg); return; }
    size_t shown = (size_t)n < sizeof text ? (size_t)n : sizeof text;
    std::string head = hexdump(raw, kMsgPayloadOff);
    std::string tail = hexdump(raw + 0x98, kMsgSize - 0x98);
    std::string body = printable(text, shown);
    logf("%s this=%p msg=%p hdr=[%s] tail=[%s] payload(%lld)=%s", tag, self, msg, head.c_str(), tail.c_str(), n, body.c_str());
}

// ---------------------------------------------------------------- vtable hooks
using MsgFn = void (*)(void* self, const void* msg);
enum { H_DL_RECV, H_DL_SEND_C, H_DL_SEND_R, H_NET_RECV, H_NET_SEND_C, H_NET_SEND_R, H_COUNT };
static MsgFn g_orig[H_COUNT];
static const char* g_names[H_COUNT] = {"DL.recv", "DL.send&", "DL.send&&", "NET.recv", "NET.send&", "NET.send&&"};
static long g_counts[H_COUNT];

template <int I> static void hookFn(void* self, const void* msg) {
    InterlockedIncrement(&g_counts[I]);
    dumpMsgSafe(g_names[I], self, msg);
    g_orig[I](self, msg);
}
static MsgFn g_hooks[H_COUNT] = {hookFn<0>, hookFn<1>, hookFn<2>, hookFn<3>, hookFn<4>, hookFn<5>};

static bool patchSlot(void** vtbl, int maxSlots, void* target, int hookId) {
    for (int i = 0; i < maxSlots; ++i) {
        if (vtbl[i] == target) {
            DWORD old;
            if (!VirtualProtect(&vtbl[i], sizeof(void*), PAGE_READWRITE, &old)) return false;
            g_orig[hookId] = (MsgFn)vtbl[i];
            vtbl[i] = (void*)g_hooks[hookId];
            VirtualProtect(&vtbl[i], sizeof(void*), old, &old);
            logf("hooked %s at vtbl %p slot %d (orig %p)", g_names[hookId], vtbl, i, target);
            return true;
        }
    }
    logf("slot for %s not found in vtbl %p", g_names[hookId], vtbl);
    return false;
}

static bool g_installed = false;

static int l_install(lua_State* L) {
    if (g_installed) { lua_pushboolean(L, 1); return 1; }
    HMODULE w = GetModuleHandleA("wRadio.dll");
    if (!w) { lua_pushboolean(L, 0); lua_pushstring(L, "wRadio.dll not loaded"); return 2; }
    struct { const char* vt; const char* recv; const char* sendC; const char* sendR; int base; } cls[2] = {
        {"??_7wDatalinkCommunicator@@6B@",
         "?receive_msg@wDatalinkCommunicator@@UEAAXAEBUdatalink_msg@@@Z",
         "?send_msg@wDatalinkCommunicator@@UEAAXAEBUdatalink_msg@@@Z",
         "?send_msg@wDatalinkCommunicator@@UEAAX$$QEAUdatalink_msg@@@Z", H_DL_RECV},
        {"??_7wNetDatalinkCommunicator@@6B@",
         "?receive_msg@wNetDatalinkCommunicator@@UEAAXAEBUdatalink_msg@@@Z",
         "?send_msg@wNetDatalinkCommunicator@@UEAAXAEBUdatalink_msg@@@Z",
         "?send_msg@wNetDatalinkCommunicator@@UEAAX$$QEAUdatalink_msg@@@Z", H_NET_RECV},
    };
    int ok = 0;
    for (auto& c : cls) {
        void** vt = (void**)GetProcAddress(w, c.vt);
        void* fr = (void*)GetProcAddress(w, c.recv);
        void* fc = (void*)GetProcAddress(w, c.sendC);
        void* fs = (void*)GetProcAddress(w, c.sendR);
        logf("%s vt=%p recv=%p sendC=%p sendR=%p", c.vt, vt, fr, fc, fs);
        if (!vt) continue;
        if (fr) ok += patchSlot(vt, 64, fr, c.base);
        if (fc) ok += patchSlot(vt, 64, fc, c.base + 1);
        if (fs) ok += patchSlot(vt, 64, fs, c.base + 2);
    }
    g_installed = ok > 0;
    lua_pushboolean(L, g_installed);
    lua_pushinteger(L, ok);
    return 2;
}

// ---------------------------------------------------------------- avSADL access
static void* g_sadl = nullptr;
static const int kSadlDeviceId = 32;  // devices.lua: devices["SADL"] = counter() --32

static const char* kSadlVft = "??_7avSADL@A10C@cockpit@@6BccContextRelatedObject@2@@";

// status: 0 ok at id 32, 1 ok at other index (*idx), 2 ctx null, 3 list short (*idx = n),
// 4 not found (*idx = n), 5 exception
static void* walkContextSeh(void* (*binding)(), void* vft, int* status, size_t* idx) {
    __try {
        char* ctx = (char*)binding();
        if (!ctx) { *status = 2; return nullptr; }
        void** begin = *(void***)(ctx + 0x30);
        void** end = *(void***)(ctx + 0x38);
        size_t n = (size_t)(end - begin);
        *idx = n;
        if (n <= (size_t)kSadlDeviceId) { *status = 3; return nullptr; }
        void* dev = begin[kSadlDeviceId];
        if (dev && *(void**)dev == vft) { *status = 0; *idx = kSadlDeviceId; return dev; }
        for (size_t i = 0; i < n; ++i)
            if (begin[i] && *(void**)begin[i] == vft) { *status = 1; *idx = i; return begin[i]; }
        *status = 4;
    } __except (EXCEPTION_EXECUTE_HANDLER) {
        *status = 5;
    }
    return nullptr;
}

static void* findSadlSafe(std::string& why) {
    HMODULE cb = GetModuleHandleA("CockpitBase.dll");
    HMODULE a10 = GetModuleHandleA("Cockpit_A10C.dll");
    if (!cb || !a10) { why = "CockpitBase/Cockpit_A10C not loaded"; return nullptr; }
    using BindingFn = void* (*)();
    auto binding = (BindingFn)GetProcAddress(cb, "?binding_context@cockpit@@YAPEAVccCockpitContext@1@XZ");
    void* vft = (void*)GetProcAddress(a10, kSadlVft);
    if (!binding || !vft) { why = "exports missing"; return nullptr; }
    int st = -1; size_t idx = 0;
    void* dev = walkContextSeh(binding, vft, &st, &idx);
    static const char* msgs[] = {"device id 32", "found at other index", "binding_context() is null",
                                 "device list too short", "no avSADL vftable in device list", "exception walking context"};
    why = std::string(st >= 0 && st <= 5 ? msgs[st] : "?") + " (" + std::to_string(idx) + ")";
    return dev;
}

// ---- device dump: index, object, vptr, module!rva of the vptr
static bool readDeviceSeh(void* (*binding)(), size_t i, void** obj, void** vptr, size_t* count) {
    __try {
        char* ctx = (char*)binding();
        if (!ctx) return false;
        void** begin = *(void***)(ctx + 0x30);
        void** end = *(void***)(ctx + 0x38);
        *count = (size_t)(end - begin);
        if (i >= *count) return false;
        *obj = begin[i];
        *vptr = *obj ? *(void**)*obj : nullptr;
        return true;
    } __except (EXCEPTION_EXECUTE_HANDLER) { return false; }
}

static std::string addrName(void* p) {
    HMODULE m = nullptr;
    if (!p || !GetModuleHandleExA(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT, (LPCSTR)p, &m))
        return "?";
    char path[MAX_PATH]; GetModuleFileNameA(m, path, MAX_PATH);
    const char* base = strrchr(path, '\\'); base = base ? base + 1 : path;
    char b[300]; snprintf(b, sizeof b, "%s+%llx", base, (unsigned long long)((char*)p - (char*)m));
    return b;
}

static void* (*bindingFn())() {
    HMODULE cb = GetModuleHandleA("CockpitBase.dll");
    return cb ? (void* (*)())GetProcAddress(cb, "?binding_context@cockpit@@YAPEAVccCockpitContext@1@XZ") : nullptr;
}

static int l_dump_devices(lua_State* L) {
    auto binding = bindingFn();
    if (!binding) { lua_pushboolean(L, 0); return 1; }
    size_t count = 0;
    for (size_t i = 0; i < 200; ++i) {
        void *obj = nullptr, *vp = nullptr;
        if (!readDeviceSeh(binding, i, &obj, &vp, &count)) break;
        logf("dev[%zu] obj=%p vptr=%p %s", i, obj, vp, addrName(vp).c_str());
    }
    lua_pushinteger(L, (lua_Integer)count);
    return 1;
}

// use_device(index [, adjust]) -- take device[index] (minus adjust bytes) as avSADL*
static int l_use_device(lua_State* L) {
    size_t idx = (size_t)luaL_checknumber(L, 1);
    long long adj = (long long)luaL_optnumber(L, 2, 0);
    auto binding = bindingFn();
    void *obj = nullptr, *vp = nullptr; size_t count = 0;
    if (!binding || !readDeviceSeh(binding, idx, &obj, &vp, &count) || !obj) { lua_pushnil(L); return 1; }
    g_sadl = (char*)obj - adj;
    logf("use_device(%zu, %lld) -> %p (vptr %s)", idx, adj, g_sadl, addrName(vp).c_str());
    char b[32]; snprintf(b, sizeof b, "%p", g_sadl); lua_pushstring(L, b);
    return 1;
}

static int l_find_sadl(lua_State* L) {
    std::string why;
    g_sadl = findSadlSafe(why);
    logf("find_sadl -> %p %s", g_sadl, why.c_str());
    if (g_sadl) { char b[32]; snprintf(b, sizeof b, "%p", g_sadl); lua_pushstring(L, b); }
    else lua_pushnil(L);
    lua_pushstring(L, why.c_str());
    return 2;
}

template <class F> static FARPROC a10proc(const char* name) {
    HMODULE a10 = GetModuleHandleA("Cockpit_A10C.dll");
    return a10 ? GetProcAddress(a10, name) : nullptr;
}

static int callBoolGetter(const char* name, void* self) {
    using Fn = bool (*)(void*);
    Fn f = (Fn)a10proc<Fn>(name);
    if (!f) return -2;
    __try { return f(self) ? 1 : 0; } __except (EXCEPTION_EXECUTE_HANDLER) { return -1; }
}

using SzFn = int (*)(void*, int, int);
static int callSizeSeh(SzFn f, void* self, int a, int b) {
    __try { return f(self, a, b); } __except (EXCEPTION_EXECUTE_HANDLER) { return -1; }
}
using StrFn = void (*)(void*, EdStr*);  // member returning ed::string: hidden result pointer after this
static bool callStrSeh(StrFn f, void* self, EdStr* out) {
    __try { f(self, out); return true; } __except (EXCEPTION_EXECUTE_HANDLER) { return false; }
}

static int l_sadl_state(lua_State* L) {
    if (!g_sadl) { lua_pushnil(L); return 1; }
    lua_createtable(L, 0, 6);
    lua_pushinteger(L, callBoolGetter("?getIsJoined@avSADL@A10C@cockpit@@QEBA_NXZ", g_sadl)); lua_setfield(L, -2, "joined");
    lua_pushinteger(L, callBoolGetter("?getIsJoinedAIR@avSADL@A10C@cockpit@@QEBA_NXZ", g_sadl)); lua_setfield(L, -2, "joinedAIR");
    lua_pushinteger(L, callBoolGetter("?getIsJoinedGND@avSADL@A10C@cockpit@@QEBA_NXZ", g_sadl)); lua_setfield(L, -2, "joinedGND");
    lua_pushinteger(L, callBoolGetter("?getElecPower@avSADL@A10C@cockpit@@UEBA_NXZ", g_sadl)); lua_setfield(L, -2, "power");
    lua_pushinteger(L, callBoolGetter("?Wilco_Cntco_Avaiable@avSADL@A10C@cockpit@@QEBA_NXZ", g_sadl)); lua_setfield(L, -2, "wilcoAvail");
    SzFn sz = (SzFn)a10proc<SzFn>("?getStoredMsg_DB_size@avSADL@A10C@cockpit@@AEAAHHH@Z");
    if (sz) {
        for (int a = 0; a < 3; ++a) for (int b = 0; b < 3; ++b) {
            int v = callSizeSeh(sz, g_sadl, a, b);
            char k[16]; snprintf(k, sizeof k, "db_%d_%d", a, b);
            lua_pushinteger(L, v); lua_setfield(L, -2, k);
        }
    }
    StrFn tn = (StrFn)a10proc<StrFn>("?getOwnTN@avSADL@A10C@cockpit@@QEAA?AV?$basic_string@D@ed@@XZ");
    if (tn) {
        EdStr out;
        if (callStrSeh(tn, g_sadl, &out)) { lua_pushstring(L, out.str().c_str()); lua_setfield(L, -2, "ownTN"); }
    }
    return 1;
}

using ParseFn = void (*)(void* self, const EdStr& s);
static bool parseSafe(ParseFn f, void* self, const EdStr& s) {
    __try { f(self, s); return true; } __except (EXCEPTION_EXECUTE_HANDLER) { return false; }
}

// inject(raw [, method]) -- method "parse" (default) = avSADL::parseIncomingMsg
static int l_inject(lua_State* L) {
    size_t n = 0;
    const char* raw = luaL_checklstring(L, 1, &n);
    if (!g_sadl) { lua_pushboolean(L, 0); lua_pushstring(L, "sadl not found"); return 2; }
    ParseFn f = (ParseFn)a10proc<ParseFn>("?parseIncomingMsg@avSADL@A10C@cockpit@@AEAAXAEBV?$basic_string@D@ed@@@Z");
    if (!f) { lua_pushboolean(L, 0); lua_pushstring(L, "parseIncomingMsg export missing"); return 2; }
    EdStr s; s.assign(raw, n);
    bool ok = parseSafe(f, g_sadl, s);
    logf("inject(parse) ok=%d raw=%s", ok, printable(raw, n).c_str());
    lua_pushboolean(L, ok);
    return 1;
}

static int l_open_log(lua_State* L) {
    const char* path = luaL_checklstring(L, 1, nullptr);
    std::lock_guard<std::mutex> lk(g_logMx);
    if (g_log) fclose(g_log);
    g_log = _fsopen(path, "a", _SH_DENYNO);
    lua_pushboolean(L, g_log != nullptr);
    return 1;
}

static int l_log(lua_State* L) {
    logf("lua: %s", luaL_checklstring(L, 1, nullptr));
    return 0;
}

static int l_counts(lua_State* L) {
    lua_createtable(L, 0, H_COUNT);
    for (int i = 0; i < H_COUNT; ++i) { lua_pushinteger(L, g_counts[i]); lua_setfield(L, -2, g_names[i]); }
    return 1;
}

static int l_modules(lua_State* L) {
    const char* mods[] = {"wRadio.dll", "CockpitBase.dll", "Cockpit_A10C.dll", "Cockpit_A10C_2.dll", "WorldGeneral.dll"};
    lua_createtable(L, 0, 5);
    for (auto m : mods) {
        char b[32]; snprintf(b, sizeof b, "%p", (void*)GetModuleHandleA(m));
        lua_pushstring(L, b); lua_setfield(L, -2, m);
        logf("module %s = %s", m, b);
    }
    return 1;
}

extern "C" __declspec(dllexport) int luaopen_sadl_probe(lua_State* L) {
    static const luaL_Reg fns[] = {
        {"open_log", l_open_log}, {"log", l_log}, {"install", l_install}, {"find_sadl", l_find_sadl},
        {"sadl_state", l_sadl_state}, {"inject", l_inject}, {"counts", l_counts}, {"modules", l_modules},
        {"dump_devices", l_dump_devices}, {"use_device", l_use_device},
        {nullptr, nullptr}};
    luaL_register(L, "sadl_probe", fns);
    return 1;
}
