-- Drives the video DLL's tak_* for tests\test_tak_stream.py (not run by itself).
-- usage: lua_host.exe tests\test_tak_stream_driver.lua <repo> <host> <port> <client.p12> <password>
--            <ca> <ca password> <server name or -> <seconds> <log>
local root = arg[1]
package.cpath = root .. '\\out\\video\\?.dll;' .. package.cpath
local N = require('armatak_sadl')
N.open_log(arg[10])
local function out(s) io.write(s, '\n'); io.flush() end
local ok, err = N.tak_start(arg[2], tonumber(arg[3]), arg[4], arg[5], arg[6], arg[7], arg[8] == '-' and '' or arg[8])
if not ok then out('START ' .. tostring(err)); return end
local last, nextSend, n = '', 0, 0
local stop = N.now_us() + tonumber(arg[9]) * 1e6
while N.now_us() < stop do
    local state, why = N.tak_state()
    if state .. why ~= last then last = state .. why; out('STATE ' .. state .. ' ' .. why) end
    if N.now_us() >= nextSend then
        nextSend = N.now_us() + 2e5
        n = n + 1
        N.tak_send('<event uid="DCS-test" n="' .. n .. '"/>')
    end
end
N.tak_stop()
out('DONE')
