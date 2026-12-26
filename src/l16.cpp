// Link 16 target marker for the F/A-18C and F-16C (experimental).
//
// DCS's datalinks share wRadio.dll's wDatalinkCommunicator. The Hornet and
// Viper build a subclass of it in their own (packed) module; their Link 16
// messages are DCS-internal text ("TADIL J,<n>,..."). Found 2026-12-08 on DCS
// 2.9.30: a J3.2 air track handed to the jet's communicator with
// receive_msg() shows on the SA/HSD page. The jets ignore J3.0/J3.3/J3.5, so a
// stationary J3.2 track at the target is the marker we can give them today.
//
// How we find the jet's communicator: the jet sends its own J2.2 PPLI every
// ~15 s through wDatalinkCommunicator::send_msg; an inline hook (trampoline)
// on both send_msg overloads records `this`, the 0xA0-byte datalink_msg
// header and the text. Injection reuses that header with new text.
// datalink_msg: all POD except an ed::string at +0x78.
#include <windows.h>
#include <intrin.h>
#include <cstdio>
#include <cstring>
#include <cstdint>
#include <mutex>
#include <new>
#include <string>
#include "../recon/lua51.h"

void l16_logf(const char* fmt, ...);   // armatak_sadl.cpp

namespace {

struct EdStr {   // MSVC std::string layout, as DCS's ed::string
    union { char buf[16]; char* ptr; };
    size_t size; size_t cap;
    EdStr() { buf[0] = 0; size = 0; cap = 15; }
    ~EdStr() { if (cap > 15) free(ptr); }
    const char* c_str() const { return cap > 15 ? ptr : buf; }
    void assign(const char* s, size_t n) {
        if (n <= 15) { memcpy(buf, s, n); buf[n] = 0; cap = 15; }
        else { char* p = static_cast<char*>(malloc(n + 1)); memcpy(p, s, n); p[n] = 0; ptr = p; cap = n; }
        size = n;
    }
};
static_assert(sizeof(EdStr) == 32, "EdStr");

const size_t kMsg = 0xA0, kStr = 0x78;
const int kTypeLink16 = 2;   // DatalinkTypes value of the jets' Link 16 communicator

using SendFn = void (*)(void*, const void*);
using RecvFn = void (*)(void*, const void*);
using TypeFn = int (*)(const void*);

struct Hook { const char* sym; size_t len; unsigned char want[16]; void* target; void* tramp; unsigned char orig[16]; };
Hook g_hooks[3] = {
    {"?send_msg@wDatalinkCommunicator@@UEAAXAEBUdatalink_msg@@@Z", 15,
     {0x48,0x89,0x5C,0x24,0x10,0x48,0x89,0x74,0x24,0x18,0x57,0x48,0x83,0xEC,0x30}},
    {"?send_msg@wDatalinkCommunicator@@UEAAX$$QEAUdatalink_msg@@@Z", 15,
     {0x48,0x89,0x5C,0x24,0x10,0x48,0x89,0x74,0x24,0x18,0x57,0x48,0x83,0xEC,0x30}},
    // The constructor: the AH-64D builds its IDM communicator (type 4) here and
    // sends nothing until the pilot transmits, so we find it at construction.
    {"??0wDatalinkCommunicator@@QEAA@V?$cPointerTemplate@VMovingObject@@@@IIPEAVIwTransiver@@W4DatalinkTypes@@PEAVNetSendTransiverStatus@0@@Z", 15,
     {0x48,0x89,0x5C,0x24,0x18,0x48,0x89,0x54,0x24,0x10,0x48,0x89,0x4C,0x24,0x08}},
};
const int kTypeIdm = 4;   // DatalinkTypes of the AH-64D IDM ("AFAPD") communicator
// Header of the Apache's own IDM messages (identical in every capture on DCS
// 2.9.30/2.9.32): byte 1 = 0x5A; +0x75 = 1 (the Apache skips a message with 0).
const char* kIdmHdr =
    "015a000100000000000000000000000000000000000000000000000000000000"
    "00000000000000000000000000000000000000000000803f0000000000000000"
    "00000000000000000000803f000000000000000000000000000000000000803f"
    "000000000000000000000000000000000000803f00010000";
void* g_idm = nullptr;
std::string g_idmMod;
DWORD g_idmTick = 0;
using CtorFn = void* (*)(void*, uintptr_t, unsigned, unsigned, void*, int, void*);
RecvFn g_recv = nullptr;
TypeFn g_type = nullptr;

std::mutex g_mx;
void* g_self = nullptr;            // the jet's Link 16 communicator
unsigned char g_hdr[kMsg];         // header of its last own message
std::string g_mod, g_ownText;
DWORD g_seenTick = 0;
int g_sends = 0;

int typeOf(void* self) {
    if (!g_type) return -1;
    __try { return g_type(self); } __except (EXCEPTION_EXECUTE_HANDLER) { return -2; }
}
void* vtOf(void* self) {
    __try { return *(void**)self; } __except (EXCEPTION_EXECUTE_HANDLER) { return nullptr; }
}
bool copyMsg(const void* m, unsigned char* hdr, char* text, size_t cap, size_t* n) {
    __try {
        memcpy(hdr, m, kMsg);
        const EdStr* e = (const EdStr*)((const unsigned char*)m + kStr);
        size_t k = e->size < cap - 1 ? e->size : cap - 1;
        memcpy(text, e->c_str(), k); text[k] = 0; *n = k;
        return true;
    } __except (EXCEPTION_EXECUTE_HANDLER) { return false; }
}
std::string moduleOf(void* p) {
    HMODULE m = nullptr; char name[MAX_PATH] = "";
    if (p && GetModuleHandleExA(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
                                (LPCSTR)p, &m))
        GetModuleFileNameA(m, name, MAX_PATH);
    const char* b = strrchr(name, '\\');
    return b ? b + 1 : name;
}

void observe(void* self, const void* m) {
    if (!self || typeOf(self) != kTypeLink16) return;
    unsigned char hdr[kMsg]; char text[256]; size_t n = 0;
    if (!copyMsg(m, hdr, text, sizeof text, &n)) return;
    if (strncmp(text, "TADIL J,", 8) != 0) return;
    std::string mod = moduleOf(vtOf(self));
    // Only the player's own cockpit: AI Link 16 units (AWACS, wingmen) send through
    // communicators built in DCS.exe, and the newest sender must not replace the jet.
    if (mod != "FA18C.dll" && mod != "F16C.dll") return;
    std::lock_guard<std::mutex> lk(g_mx);
    if (self != g_self) l16_logf("L16: communicator %p (%s) seen: %s", self, mod.c_str(), text);
    g_self = self; memcpy(g_hdr, hdr, kMsg); g_mod = mod; g_ownText.assign(text, n);
    g_seenTick = GetTickCount(); ++g_sends;
}
void detSendC(void* self, const void* m) { observe(self, m); ((SendFn)g_hooks[0].tramp)(self, m); }
void detSendM(void* self, const void* m) { observe(self, m); ((SendFn)g_hooks[1].tramp)(self, m); }
void* detCtor(void* self, uintptr_t obj, unsigned a, unsigned b, void* tr, int type, void* net) {
    void* r = ((CtorFn)g_hooks[2].tramp)(self, obj, a, b, tr, type, net);
    if (type == kTypeIdm) {
        std::string mod = moduleOf(_ReturnAddress());
        if (mod == "AH64D.dll") {
            std::lock_guard<std::mutex> lk(g_mx);
            g_idm = self; g_idmMod = mod; g_idmTick = GetTickCount();
            l16_logf("IDM: AH-64D communicator %p built", self);
        }
    }
    return r;
}

void absJmp(unsigned char* p, void* to) { p[0] = 0xFF; p[1] = 0x25; memset(p + 2, 0, 4); memcpy(p + 6, &to, 8); }

bool install(Hook& h, HMODULE wr, void* det) {
    h.target = (void*)GetProcAddress(wr, h.sym);
    if (!h.target) { l16_logf("L16: %s not exported", h.sym); return false; }
    if (memcmp(h.target, h.want, h.len) != 0) { l16_logf("L16: %s prologue differs (DCS update?), not hooking", h.sym); h.target = nullptr; return false; }
    memcpy(h.orig, h.target, h.len);
    unsigned char* t = (unsigned char*)VirtualAlloc(nullptr, 64, MEM_COMMIT | MEM_RESERVE, PAGE_EXECUTE_READWRITE);
    if (!t) { h.target = nullptr; return false; }
    memcpy(t, h.target, h.len); absJmp(t + h.len, (unsigned char*)h.target + h.len);
    h.tramp = t;
    unsigned char patch[16]; memset(patch, 0x90, sizeof patch); absJmp(patch, det);
    DWORD old;
    if (!VirtualProtect(h.target, h.len, PAGE_EXECUTE_READWRITE, &old)) { h.target = nullptr; return false; }
    memcpy(h.target, patch, h.len);
    VirtualProtect(h.target, h.len, old, &old);
    FlushInstructionCache(GetCurrentProcess(), h.target, h.len);
    return true;
}

bool callRecv(void* self, const void* m) {
    __try { g_recv(self, m); return true; } __except (EXCEPTION_EXECUTE_HANDLER) { return false; }
}

// l16_hook() -> number of send_msg hooks installed | nil, err
int l_hook(lua_State* L) {
    if (g_hooks[0].tramp || g_hooks[1].tramp) { lua_pushinteger(L, (g_hooks[0].tramp ? 1 : 0) + (g_hooks[1].tramp ? 1 : 0)); return 1; }
    HMODULE wr = GetModuleHandleA("wRadio.dll");
    if (!wr) { lua_pushnil(L); lua_pushstring(L, "wRadio.dll not loaded"); return 2; }
    g_recv = (RecvFn)GetProcAddress(wr, "?receive_msg@wDatalinkCommunicator@@UEAAXAEBUdatalink_msg@@@Z");
    g_type = (TypeFn)GetProcAddress(wr, "?getDL_type@wDatalinkCommunicatorCmn@@QEBA?AW4DatalinkTypes@@XZ");
    if (!g_recv || !g_type) { lua_pushnil(L); lua_pushstring(L, "receive_msg/getDL_type not exported"); return 2; }
    int n = 0;
    if (install(g_hooks[0], wr, (void*)&detSendC)) ++n;
    if (install(g_hooks[1], wr, (void*)&detSendM)) ++n;
    if (install(g_hooks[2], wr, (void*)&detCtor)) ++n;
    l16_logf("L16: %d send_msg hook(s) installed", n);
    if (n == 0) { lua_pushnil(L); lua_pushstring(L, "no send_msg hook installed"); return 2; }
    lua_pushinteger(L, n); return 1;
}

// l16_reset(): forget the communicator (call at simulation start/stop: the jet object dies).
// Also on a change of player unit (MP death, respawn, slot change): the jet's own next
// PPLI (every ~15 s) finds the new communicator again.
int l_reset(lua_State*) {
    std::lock_guard<std::mutex> lk(g_mx);
    if (g_self) l16_logf("L16: forgetting communicator %p", g_self);
    g_self = nullptr; g_sends = 0; g_ownText.clear(); return 0;
}
// idm_reset([keep_if_newer_s]) -> true when forgotten
// With an argument, a communicator built less than keep_if_newer_s ago is kept:
// on a respawn the new Apache builds its IDM before the hook sees the new unit.
int l_idm_reset(lua_State* L) {
    double keep = luaL_optnumber(L, 1, -1);
    std::lock_guard<std::mutex> lk(g_mx);
    if (g_idm && keep >= 0 && (GetTickCount() - g_idmTick) / 1000.0 < keep) { lua_pushboolean(L, 0); return 1; }
    if (g_idm) l16_logf("IDM: forgetting communicator %p", g_idm);
    g_idm = nullptr;
    lua_pushboolean(L, 1); return 1;
}
// idm_state() -> { module, age_s } | nil
int l_idm_state(lua_State* L) {
    std::lock_guard<std::mutex> lk(g_mx);
    if (!g_idm) { lua_pushnil(L); return 1; }
    lua_createtable(L, 0, 2);
    lua_pushstring(L, g_idmMod.c_str()); lua_setfield(L, -2, "module");
    lua_pushnumber(L, (GetTickCount() - g_idmTick) / 1000.0); lua_setfield(L, -2, "age_s");
    return 1;
}
int hexv(char c) { return c >= 48 && c <= 57 ? c - 48 : c >= 97 && c <= 102 ? c - 87 : 0; }
// idm_inject(text [, net_mask]) -> true | nil, err
// Hands an AFAPD text to the AH-64D's IDM queue. net_mask = the nets it is
// for (bit 0 = primary, the default); the Apache ignores a message with none.
int l_idm_inject(lua_State* L) {
    size_t n; const char* t = luaL_checklstring(L, 1, &n);
    unsigned mask = (unsigned)luaL_optnumber(L, 2, 1);
    void* self;
    { std::lock_guard<std::mutex> lk(g_mx); self = g_idm; }
    if (!self) { lua_pushnil(L); lua_pushstring(L, "no AH-64D IDM communicator (not in an Apache?)"); return 2; }
    if (moduleOf(vtOf(self)) != "AH64D.dll") { lua_pushnil(L); lua_pushstring(L, "AH-64D IDM communicator gone"); return 2; }
    alignas(16) unsigned char m[kMsg]; memset(m, 0, kMsg);
    for (size_t i = 0; i < kStr && kIdmHdr[2 * i] && kIdmHdr[2 * i + 1]; ++i)
        m[i] = (unsigned char)(hexv(kIdmHdr[2 * i]) * 16 + hexv(kIdmHdr[2 * i + 1]));
    memcpy(m + 0x9C, &mask, 4);
    EdStr* e = new (m + kStr) EdStr();
    e->assign(t, n);
    bool ok = callRecv(self, m);
    e->~EdStr();
    if (!ok) { lua_pushnil(L); lua_pushstring(L, "receive_msg raised an exception"); return 2; }
    lua_pushboolean(L, 1); return 1;
}

// l16_state() -> { module, age_s, sends, own } | nil
int l_state(lua_State* L) {
    std::lock_guard<std::mutex> lk(g_mx);
    if (!g_self) { lua_pushnil(L); return 1; }
    lua_createtable(L, 0, 4);
    lua_pushstring(L, g_mod.c_str()); lua_setfield(L, -2, "module");
    lua_pushnumber(L, (GetTickCount() - g_seenTick) / 1000.0); lua_setfield(L, -2, "age_s");
    lua_pushinteger(L, g_sends); lua_setfield(L, -2, "sends");
    lua_pushstring(L, g_ownText.c_str()); lua_setfield(L, -2, "own");
    return 1;
}

// l16_inject(text [, max_age_s]) -> true | nil, err
// Hands `text` to the jet's Link 16 receive queue. Refuses when the jet has
// not sent anything for max_age_s (default 40): its communicator may be gone.
int l_inject(lua_State* L) {
    size_t n; const char* t = luaL_checklstring(L, 1, &n);
    double maxAge = luaL_optnumber(L, 2, 40);
    alignas(16) unsigned char m[kMsg]; void* self;
    {
        std::lock_guard<std::mutex> lk(g_mx);
        if (!g_self) { lua_pushnil(L); lua_pushstring(L, "no Link 16 communicator seen yet"); return 2; }
        if ((GetTickCount() - g_seenTick) / 1000.0 > maxAge) { lua_pushnil(L); lua_pushstring(L, "Link 16 communicator silent (jet gone or datalink off)"); return 2; }
        self = g_self; memcpy(m, g_hdr, kMsg);
    }
    EdStr* e = new (m + kStr) EdStr();
    e->assign(t, n);
    bool ok = callRecv(self, m);
    e->~EdStr();
    if (!ok) { lua_pushnil(L); lua_pushstring(L, "receive_msg raised an exception"); return 2; }
    lua_pushboolean(L, 1); return 1;
}

}  // namespace

void l16_unhook() {
    for (auto& h : g_hooks) {
        if (!h.target) continue;
        DWORD old;
        if (VirtualProtect(h.target, h.len, PAGE_EXECUTE_READWRITE, &old)) {
            memcpy(h.target, h.orig, h.len);
            VirtualProtect(h.target, h.len, old, &old);
            FlushInstructionCache(GetCurrentProcess(), h.target, h.len);
        }
        h.target = nullptr;   // the trampoline stays allocated: a thread may still be in it
    }
}

void l16_open(lua_State* L) {
    static const luaL_Reg fns[] = {
        {"l16_hook", l_hook}, {"l16_reset", l_reset}, {"l16_state", l_state}, {"l16_inject", l_inject},
        {"idm_reset", l_idm_reset}, {"idm_state", l_idm_state}, {"idm_inject", l_idm_inject},
        {nullptr, nullptr}};
    luaL_register(L, "armatak_sadl", fns);
    lua_settop(L, -2);
}
