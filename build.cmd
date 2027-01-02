@echo off
rem Builds the DCS Data Gateway mod and its test tools (x64).
rem Needs Visual Studio Build Tools 2022+ (C++). Output: out\
rem What ships (armatak_sadl.dll, armatak_vdd.exe) carries the C runtime in it (/MT),
rem so a missing, damaged or older one on the PC cannot stop it loading. Built /MD by a
rem 14.40 or later compiler, a DLL that locks a std::mutex crashes on an older runtime.
setlocal
set VCVARS=C:\Program Files (x86)\Microsoft Visual Studio\18\BuildTools\VC\Auxiliary\Build\vcvars64.bat
if not exist "%VCVARS%" set VCVARS=C:\Program Files\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat
call "%VCVARS%" >nul 2>nul
cd /d "%~dp0"
if not exist out mkdir out

rem Import library for DCS's lua.dll (Lua 5.1) from the functions we use.
> out\lua.def echo LIBRARY lua.dll
>> out\lua.def echo EXPORTS
for %%f in (lua_gettop lua_settop lua_pushnil lua_pushnumber lua_pushinteger lua_pushstring lua_pushlstring lua_pushboolean lua_createtable lua_setfield lua_rawseti lua_type lua_tonumber lua_tolstring lua_toboolean luaL_checklstring luaL_checknumber luaL_optnumber luaL_optlstring luaL_register lua_newuserdata lua_pushcclosure lua_setmetatable luaL_newstate luaL_openlibs luaL_loadfile lua_pcall lua_close) do >> out\lua.def echo   %%f
lib /nologo /def:out\lua.def /machine:x64 /out:out\lua.lib >nul || exit /b 1

cl /nologo /std:c++20 /O2 /MD /EHsc /W4 tests\lua_host.cpp out\lua.lib /Fo:out\ /Fe:out\lua_host.exe >nul || exit /b 1
if exist src\armatak_sadl.cpp (
  cl /nologo /std:c++20 /O2 /MT /EHa /W4 /LD src\armatak_sadl.cpp src\l16.cpp src\video_proc.cpp src\rt_capture.cpp src\klv_relay.cpp out\lua.lib ws2_32.lib winhttp.lib bcrypt.lib crypt32.lib dxgi.lib d3d11.lib user32.lib /Fo:out\ /Fe:out\armatak_sadl.dll || exit /b 1
)
rem DCS Video Downlink: the same DLL without the code that writes to the jet.
if exist src\armatak_sadl.cpp (
  if not exist out\video mkdir out\video
  cl /nologo /std:c++20 /O2 /MT /EHa /W4 /wd4505 /LD /DARMATAK_VIDEO_ONLY src\armatak_sadl.cpp src\video_proc.cpp src\rt_capture.cpp src\klv_relay.cpp out\lua.lib ws2_32.lib bcrypt.lib dxgi.lib d3d11.lib user32.lib /Fo:out\video\ /Fe:out\video\armatak_sadl.dll || exit /b 1
)
cl /nologo /std:c++20 /O2 /MD /EHsc /W4 tests\test_klv_relay.cpp src\klv_relay.cpp ws2_32.lib /Fo:out\ /Fe:out\test_klv_relay.exe >nul || exit /b 1
cl /nologo /std:c++20 /O2 /MD /EHsc /W4 tests\test_redact.cpp /Fo:out\ /Fe:out\test_redact.exe >nul || exit /b 1
out\test_redact.exe || exit /b 1
cl /nologo /std:c++20 /O2 /MD /EHsc /W4 tests\test_rt_pixels.cpp /Fo:out\ /Fe:out\test_rt_pixels.exe >nul || exit /b 1
out\test_rt_pixels.exe || exit /b 1
rem Parsec virtual display keep-alive for the hidden TGP MFCD (docs\tgp-video.md).
cl /nologo /std:c++20 /O2 /MT /EHsc /W4 tools\armatak_vdd.cpp /Fo:out\ /Fe:out\armatak_vdd.exe /link /SUBSYSTEM:WINDOWS >nul || exit /b 1
rem Fails the build if anything that ships needs an installed C runtime.
for %%f in (out\armatak_sadl.dll out\video\armatak_sadl.dll out\armatak_vdd.exe) do (
  dumpbin /nologo /dependents %%f | findstr /i "msvcp vcruntime api-ms-win-crt" && (echo %%f needs an installed C runtime & exit /b 1)
)
echo build ok
rem findstr above leaves ERRORLEVEL 1 when it finds nothing, which is the good case.
exit /b 0
