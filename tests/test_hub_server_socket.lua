-- The DCS server hook's plain link to the hub (armatak_hub_server) over real
-- sockets. The link is made in the DCS server's simulation thread, so no call
-- may hold it, whether the hub answers, refuses or says nothing at all.
-- Needs LuaSocket: the system's, or DCS's own from the DCS folder.
-- usage: lua_host.exe tests\test_hub_server_socket.lua <repo-dir> [<DCS folder>]
local root = arg[1] or '.'
local named = arg[2] or os.getenv('DCS_DIR')
local dcs = named or 'D:\\DCS World'
package.path = root .. '\\lua\\?.lua;' .. package.path
local okS, socket = pcall(require, 'socket')
local coreWhy
if not okS then
    -- DCS keeps LuaSocket's Lua files in LuaSocket\ and its binary in
    -- bin\lua-socket.dll. socket.lua has to be the one that asks for the core:
    -- asked for on its own first, the core alone would answer `require 'socket'`.
    package.path = package.path .. ';' .. dcs .. '\\LuaSocket\\?.lua'
    package.cpath = package.cpath .. ';' .. dcs .. '\\LuaSocket\\?.dll'
    package.preload['socket.core'], coreWhy = package.loadlib(dcs .. '\\bin\\lua-socket.dll', 'luaopen_socket_core')
    package.loaded['socket'] = nil
    okS, socket = pcall(require, 'socket')
end
if not okS then
    -- With no folder named, a machine without DCS skips this test. A folder
    -- that was named has to have LuaSocket: a skip there would read as a pass.
    if named then
        -- Windows ends its reason with a line break. With no reason the binary
        -- loaded, so LuaSocket's Lua files are what is missing.
        local why = coreWhy and tostring(coreWhy):gsub('%s+$', '') or 'the binary loaded, LuaSocket\\socket.lua did not'
        error('test_hub_server_socket: no LuaSocket in ' .. dcs .. ' (LuaSocket\\socket.lua and bin\\lua-socket.dll: ' .. why .. ')', 0)
    end
    print('test_hub_server_socket: skipped, no LuaSocket here or in ' .. dcs)
    return
end
local F = require('armatak_sadl_format')
local HS = require('armatak_hub_server')

local passed, failed = 0, 0
local function check(name, cond, detail)
    if cond then passed = passed + 1
    else failed = failed + 1; print('FAIL ' .. name .. (detail ~= nil and (': ' .. tostring(detail)) or '')) end
end

local net = { get_player_list = function() return {} end, get_player_info = function() return nil end,
              get_my_player_id = function() return 1 end, send_chat_to = function() end }
local DCS = { getUnitProperty = function() return nil end, getUnitType = function() return nil end }
local function server(port, logs)
    return HS.new{ socket = socket, net = net, DCS = DCS, encode = F.json_encode, decode = F.json_decode,
                   log = function(s) logs[#logs + 1] = s end,
                   cfg = { host = '127.0.0.1', port = port, admin_token = 'secret-token-123456', retry_s = 5, server_name = 'socket-test' } }
end
local function logged(logs, s) for _, l in ipairs(logs) do if l:find(s, 1, true) then return true end end return false end

-- Tick every 20 ms for `secs` (or until `each` returns true). -> the longest
-- any single tick took, in seconds.
local function run(servers, secs, each)
    local t0, worst = socket.gettime(), 0
    while socket.gettime() - t0 < secs do
        for _, srv in ipairs(servers) do
            local a = socket.gettime()
            srv:tick(a - t0)
            worst = math.max(worst, socket.gettime() - a)
        end
        if each and each() then break end
        socket.sleep(0.02)
    end
    return worst
end
local HELD = 0.25       -- a tick this long would be felt in the game (the old connect held 0.5 s)

-- 1. a hub that answers
local listener = assert(socket.bind('127.0.0.1', 0))
listener:settimeout(0)
local _, port = listener:getsockname()
local logs1, conn, line = {}, nil, nil
local s1 = server(port, logs1)
local worst = run({ s1 }, 3, function()
    conn = conn or listener:accept()
    if conn then
        conn:settimeout(0)
        line = line or conn:receive('*l')
    end
    return line ~= nil
end)
local hello = line and F.json_decode(line)
check('hub there: hello arrives', hello and hello.type == 'hello' and hello.token == 'secret-token-123456' and hello.server == 'socket-test', line)
check('hub there: says it is up', logged(logs1, 'hub link up 127.0.0.1:' .. port), logs1[#logs1])
check('hub there: no tick was held', worst < HELD, worst)
-- the hub goes away: noticed, and no tick is held while the link is tried again
if conn then conn:close() end
listener:close()
worst = run({ s1 }, 1)
check('hub gone: link down', logged(logs1, 'hub link down'), logs1[#logs1])
check('hub gone: no tick was held', worst < HELD, worst)
s1:close()

-- 2. no hub: nothing listens on the port, and 3. a hub that says nothing: its
-- queue is full, so Linux drops the connect and Windows refuses it.
local probe = assert(socket.bind('127.0.0.1', 0))
local _, closed_port = probe:getsockname()
probe:close()
local full = assert(socket.tcp())
assert(full:bind('127.0.0.1', 0))
assert(full:listen(1))
local _, full_port = full:getsockname()
local fillers = {}
for i = 1, 8 do
    local c = socket.tcp(); c:settimeout(0); c:connect('127.0.0.1', full_port)
    fillers[i] = c
end
socket.sleep(0.2)
local logs2, logs3 = {}, {}
local s2, s3 = server(closed_port, logs2), server(full_port, logs3)
worst = run({ s2, s3 }, 3.6)
check('no hub: no tick was held', worst < HELD, worst)
check('no hub: not taken for a link', not logged(logs2, 'hub link up') and logged(logs2, 'hub not reachable at 127.0.0.1:' .. closed_port), logs2[#logs2])
check('silent hub: not taken for a link', not logged(logs3, 'hub link up') and logged(logs3, 'hub not reachable at 127.0.0.1:' .. full_port), logs3[#logs3])
s2:close(); s3:close()
for _, c in ipairs(fillers) do c:close() end
full:close()

-- 4. a hub that takes the connection and closes it at once, as the real hub
-- does to a wrong admin token: one try per retry_s (5 s here), not one per tick
local door = assert(socket.bind('127.0.0.1', 0))
door:settimeout(0)
local _, door_port = door:getsockname()
local logs4, taken = {}, 0
local s4 = server(door_port, logs4)
worst = run({ s4 }, 2, function()
    local c = door:accept()
    if c then taken = taken + 1; c:close() end
end)
local ups = 0
for _, l in ipairs(logs4) do if l:find('hub link up', 1, true) then ups = ups + 1 end end
check('closed by the hub: one connection in 2 s', taken == 1 and ups == 1, taken .. ' connections, ' .. ups .. ' "hub link up" lines')
check('closed by the hub: it is noticed', logged(logs4, 'hub link down'), logs4[#logs4])
check('closed by the hub: no tick was held', worst < HELD, worst)
s4:close(); door:close()

print(string.format('test_hub_server_socket: %d passed, %d failed (%s)', passed, failed, tostring(socket._VERSION)))
if failed > 0 then error('test_hub_server_socket failed') end
