-- Live check of the DLL's WinHTTP WebSocket (ws_*) against a running hub.
-- Started by hub/live_ws_check.py, which runs the hub and prints the result.
-- usage: lua_host.exe tests\test_ws_live.lua <repo-dir> <url> <pin> <code> <ok|badpin> [admin token]
-- With the token, a DCS server's link is held open beside the pilot's (connection 1).
local root, url, pin, code, mode = arg[1], arg[2], arg[3], arg[4], arg[5] or 'ok'
package.path = root .. '\\lua\\?.lua;' .. package.path
package.cpath = root .. '\\out\\?.dll;' .. package.cpath
local N = require('armatak_sadl')
local F = require('armatak_sadl_format')
local HL = require('armatak_hub_link')
N.open_log(root .. '\\out\\ws_live.log')

local function now() return os.clock() end   -- CPU time; busy loop below keeps it moving
local function out(s) io.write(s, '\n'); io.flush() end

if mode == 'badpin' then
    N.ws_open(url, 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA')
    local t0 = os.time()
    while os.time() - t0 < 15 do
        local _, st, err = N.ws_poll()
        if st == 'failed' or st == 'closed' then out('RESULT badpin ' .. st .. ' ' .. tostring(err)); N.ws_close(); return end
        if st == 'open' then out('RESULT badpin OPEN (pin not enforced!)'); N.ws_close(); os.exit(1) end
    end
    out('RESULT badpin timeout'); os.exit(1)
end

local token, server = arg[6], nil
if token then
    server = HL.new{ transport = { open = function(u, p) return N.ws_open(u, p, 1) end, send = function(s) return N.ws_send(s, 1) end,
                                   poll = function() return N.ws_poll(1) end, close = function() return N.ws_close(1) end },
        encode = F.json_encode, decode = F.json_decode, log = function(s) out('server link: ' .. s) end,
        hello = function() return { role = 'server', server = 'live-test' } end }
    server:pair({ url = url, pin = pin, code = token }, now())
    local t0, up = os.time(), false
    while not up and os.time() - t0 < 20 do
        for _, m in ipairs(server:tick(now())) do up = up or m.type == 'welcome' end
    end
    out(up and 'SERVER LINKED' or 'RESULT fail server link')
    if not up then os.exit(1) end
end

local link = HL.new{ transport = { open = N.ws_open, send = N.ws_send, poll = N.ws_poll, close = N.ws_close },
    encode = F.json_encode, decode = F.json_decode, log = function(s) out('link: ' .. s) end,
    hello = function() return { unit = 'Hog 1-1', mod = 'live-test', dll = N.version() } end }
link:pair({ url = url, pin = pin, code = code, unit = 'Hog 1-1' }, now())
local t0, replied = os.time(), false
while os.time() - t0 < 20 do
    for _, m in ipairs(link:tick(now())) do
        if m.type == 'welcome' then out('LINKED ' .. tostring(m.unit)) end
        if m.type == 'deliver' then
            out('DELIVER ' .. tostring(m.msg and m.msg.id))
            link:send({ type = 'cas_status', ref = m.ref, status = 'delivered' })
            link:send({ type = 'cas_response', ref = m.ref, response = 'WILCO', seconds = 1 })
            replied, t0 = true, os.time() - 18
        end
    end
end
link:reset('done')
if server then
    -- the pilot's link is closed: the server's must still answer
    server:send({ type = 'ping' })
    local t1, pong = os.time(), false
    while not pong and os.time() - t1 < 10 do
        for _, m in ipairs((N.ws_poll(1))) do pong = pong or m:find('pong', 1, true) ~= nil end
    end
    out(pong and 'SERVER STILL LINKED' or 'RESULT fail server link lost')
    server:reset('done')
end
out(replied and 'RESULT ok' or ('RESULT fail ' .. link:status()))
if not replied then os.exit(1) end
