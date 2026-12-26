@echo off
rem Builds the recon tools with the VS 2026 Build Tools (x64, /MD).
setlocal
call "C:\Program Files (x86)\Microsoft Visual Studio\18\BuildTools\VC\Auxiliary\Build\vcvars64.bat" >nul
cd /d "%~dp0"
if not exist out mkdir out
cl /nologo /std:c++20 /O2 /MD /EHsc /W4 pack9_harness.cpp /Fo:out\ /Fe:out\pack9_harness.exe || exit /b 1
cl /nologo /std:c++20 /O2 /MD /EHsc pack_tracks_harness.cpp /Fo:out\ /Fe:out\pack_tracks_harness.exe || exit /b 1

rem Import library for DCS's lua.dll (Lua 5.1) from its export list.
if not exist out\lua.lib (
  > out\lua.def echo LIBRARY lua.dll
  >> out\lua.def echo EXPORTS
  for %%f in (lua_gettop lua_settop lua_pushnil lua_pushnumber lua_pushinteger lua_pushstring lua_pushlstring lua_pushboolean lua_createtable lua_setfield lua_type lua_tonumber lua_tolstring lua_toboolean luaL_checklstring luaL_checknumber luaL_optnumber luaL_register) do >> out\lua.def echo   %%f
  lib /nologo /def:out\lua.def /machine:x64 /out:out\lua.lib || exit /b 1
)
cl /nologo /std:c++20 /O2 /MD /EHa /W4 /LD sadl_probe.cpp out\lua.lib /Fo:out\ /Fe:out\sadl_probe.dll || exit /b 1
