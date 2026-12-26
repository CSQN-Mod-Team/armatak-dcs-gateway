// Minimal Lua 5.1 C API declarations for DCS's lua.dll (exports verified).
#pragma once
extern "C" {
typedef struct lua_State lua_State;
typedef int (*lua_CFunction)(lua_State*);
typedef double lua_Number;
typedef ptrdiff_t lua_Integer;
struct luaL_Reg { const char* name; lua_CFunction func; };

#define LUA_API __declspec(dllimport)
LUA_API int lua_gettop(lua_State*);
LUA_API void lua_settop(lua_State*, int);
LUA_API void lua_pushnil(lua_State*);
LUA_API void lua_pushnumber(lua_State*, lua_Number);
LUA_API void lua_pushinteger(lua_State*, lua_Integer);
LUA_API void lua_pushstring(lua_State*, const char*);
LUA_API void lua_pushlstring(lua_State*, const char*, size_t);
LUA_API void lua_pushboolean(lua_State*, int);
LUA_API void lua_createtable(lua_State*, int, int);
LUA_API void lua_setfield(lua_State*, int, const char*);
LUA_API int lua_type(lua_State*, int);
LUA_API lua_Number lua_tonumber(lua_State*, int);
LUA_API const char* lua_tolstring(lua_State*, int, size_t*);
LUA_API int lua_toboolean(lua_State*, int);
LUA_API const char* luaL_checklstring(lua_State*, int, size_t*);
LUA_API lua_Number luaL_checknumber(lua_State*, int);
LUA_API lua_Number luaL_optnumber(lua_State*, int, lua_Number);
LUA_API void luaL_register(lua_State*, const char*, const luaL_Reg*);
}
