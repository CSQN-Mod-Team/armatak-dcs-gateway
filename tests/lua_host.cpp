// lua_host: runs a Lua script on DCS's own lua.dll (Lua 5.1), so the
// gateway's Lua code is tested against the exact interpreter DCS uses.
// usage: lua_host.exe <script.lua> [args...]   (args in global table `arg`)
#include <cstdio>
#include <cstddef>

extern "C" {
typedef struct lua_State lua_State;
__declspec(dllimport) lua_State* luaL_newstate(void);
__declspec(dllimport) void luaL_openlibs(lua_State*);
__declspec(dllimport) int luaL_loadfile(lua_State*, const char*);
__declspec(dllimport) int lua_pcall(lua_State*, int, int, int);
__declspec(dllimport) const char* lua_tolstring(lua_State*, int, size_t*);
__declspec(dllimport) void lua_close(lua_State*);
__declspec(dllimport) void lua_createtable(lua_State*, int, int);
__declspec(dllimport) void lua_pushstring(lua_State*, const char*);
__declspec(dllimport) void lua_rawseti(lua_State*, int, int);
__declspec(dllimport) void lua_setfield(lua_State*, int, const char*);
}
#define LUA_GLOBALSINDEX (-10002)

int main(int argc, char** argv) {
    if (argc < 2) { fprintf(stderr, "usage: lua_host script.lua [args]\n"); return 2; }
    lua_State* L = luaL_newstate();
    luaL_openlibs(L);
    lua_createtable(L, argc, 0);
    for (int i = 1; i < argc; ++i) { lua_pushstring(L, argv[i]); lua_rawseti(L, -2, i - 1); }
    lua_setfield(L, LUA_GLOBALSINDEX, "arg");
    int rc = luaL_loadfile(L, argv[1]);
    if (rc == 0) rc = lua_pcall(L, 0, 0, 0);
    if (rc != 0) {
        const char* e = lua_tolstring(L, -1, nullptr);
        fprintf(stderr, "error: %s\n", e ? e : "?");
        lua_close(L);
        return 1;
    }
    lua_close(L);
    return 0;
}
