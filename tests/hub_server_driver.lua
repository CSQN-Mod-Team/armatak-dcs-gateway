-- Drives lua\armatak_hub_server.lua with REAL LuaSocket against a running hub
-- (hub/test_integration.py starts both), with a mocked DCS server roster.
-- Prints what the server hook would do in DCS as JSON lines on stdout:
--   {"chat_to":id,"line":...}  {"dostring":env,"code":...,"compiles":bool}
-- usage: lua5.1 tests/hub_server_driver.lua <repo-dir> <hub control port> <token> [seconds]
--    or: lua5.1 tests/hub_server_driver.lua <repo-dir> <wss url> <token> <seconds> <pin>
local root, port, token, secs = arg[1], tonumber(arg[2]), arg[3], tonumber(arg[4] or '4')
local url, pin = not port and arg[2] or nil, arg[5]
package.path = root .. '/lua/?.lua;' .. root .. '/tests/?.lua;' .. package.path
local socket = require('socket')
local F = require('armatak_sadl_format')
local HS = require('armatak_hub_server')

local function out(t) io.write(F.json_encode(t), '\n'); io.flush() end

local players = {
    [1] = { id = 1, name = 'server', side = 0, slot = '', ucid = 'u1' },
    [2] = { id = 2, name = 'Rob', side = 2, slot = '101', ucid = 'u2' },
    [3] = { id = 3, name = 'Wingman', side = 2, slot = '102', ucid = 'u3' },
    [4] = { id = 4, name = 'Wso', side = 2, slot = '102_2', ucid = 'u4' },
}
local units = { ['101'] = { 'Hog 1-1', 'Hog11', 'Hog 1', 11, 'A-10C_2' }, ['102'] = { 'Hog 1-2', 'Hog12', 'Hog 1', 11, 'A-10C_2' } }
local net = {
    get_player_list = function() local l = {} for id in pairs(players) do l[#l + 1] = id end table.sort(l) return l end,
    get_player_info = function(id) return players[id] end,
    get_my_player_id = function() return 1 end,
    send_chat_to = function(line, id) out({ chat_to = id, line = line }) end,
    dostring_in = function(env, code)
        local inner = code:match('^a_do_script%((.*)%)$')
        local src = inner and loadstring('return ' .. inner)()
        out({ dostring = env, code = src, compiles = src and loadstring(src) ~= nil or false })
        return ''
    end,
}
local DCS = {
    UNIT_NAME = 1, UNIT_CALLSIGN = 2, UNIT_GROUPNAME = 3, UNIT_GROUP_MISSION_ID = 4,
    getUnitProperty = function(slot, p) local u = units[slot]; return u and u[p] end,
    getUnitType = function(slot) local u = units[slot]; return u and u[5] end,
}
local srv = HS.new{ socket = socket, transport = url and require('ws_luasec').new(), net = net, DCS = DCS, encode = F.json_encode, decode = F.json_decode,
    log = function(s) io.stderr:write('server: ' .. s .. '\n') end,
    cfg = { port = port, url = url, pin = pin, admin_token = token, roster_s = 1, server_name = 'driver' } }
local t0 = socket.gettime()
local left = false
while socket.gettime() - t0 < secs do
    local now = socket.gettime() - t0
    if not left and now > secs / 2 then
        players[3] = nil; left = true
        srv:roster_changed()
    end
    srv:tick(now)
    socket.sleep(0.05)
end
srv:close()
