-- The wire contract with ArmaTAK (docs\WIRE.md), against the real hook:
-- every file in tests\fixtures\dcs\requests\ (ArmaTAK's own datagrams) goes in,
-- and each reply must match its file in tests\fixtures\dcs\replies\ (which
-- ArmaTAK's tests read). UPDATE_FIXTURES=1 rewrites the reply files.
-- usage: lua_host.exe tests\test_wire.lua .   (or lua5.1 tests/test_wire.lua .)
local root = arg[1] or '.'
local sep = package.config:sub(1, 1)    -- also runs under lua5.1 on Linux
local function path(...) return table.concat({ root, ... }, sep) end
package.path = path('lua', '?.lua') .. ';' .. package.path
local F = require('armatak_sadl_format')
local passed, failed = 0, 0
local function check(name, cond, detail)
    if cond then passed = passed + 1; print('  ok   ' .. name)
    else failed = failed + 1; print('  FAIL ' .. name .. (detail and (': ' .. tostring(detail)) or '')) end
end

local clock, callbacks = 0, nil
DCS = {
    getRealTime = function() return clock end,
    getPlayerUnit = function() return '1' end,
    getUnitProperty = function(_, p) if p == 4 then return nil end return 'Hog 1-1' end,
    UNIT_NAME = 3, UNIT_CALLSIGN = 4,
    setUserCallbacks = function(t) callbacks = t end,
}
package.preload['lfs'] = function() return { writedir = function() return path('tests', 'fake_writedir') .. sep end } end
package.preload['log'] = function() return { INFO = 1, ERROR = 2, write = function() end } end
local native = { queue = {}, sent = {}, events = {} }
package.preload['armatak_sadl'] = function()
    local yes = function() return true end
    return {
        open_log = yes, log = function() end, version = function() return 'mock' end, start = yes,
        poll = function() local q = native.queue; native.queue = {}; return q end,
        send = function(_, _, d) native.sent[#native.sent + 1] = F.json_decode(d); return true end,
        find_sadl = yes, inject = yes, hook_wilco = yes, listen = yes, unlisten = yes, send_to = yes,
        send_from = yes, release = yes,
        state = function() return { joined = true, own_tn = '0101' } end,
        wilco_events = function() local e = native.events; native.events = {}; return e end,
        takproto_decode = function() return nil, 'mock' end,
        spi = function() if native.spiRaw then return native.spiRaw end return nil, 'no SPI (mock)' end,
    }
end
Export = { LoCoordinatesToGeoCoordinates = function(x, z) return { latitude = 42 + x / 1e5, longitude = 42 + z / 1e5 } end }
dofile(path('lua', 'armatak_sadl_hook.lua'))
callbacks.onSimulationStart()

local function read(dir, name)
    local f = io.open(path('tests', 'fixtures', 'dcs', dir, name .. '.json'), 'rb')
    if not f then return nil end
    local s = f:read('*a'); f:close()
    return s
end
local function sorted(t)
    local keys = {}
    for k in pairs(t) do keys[#keys + 1] = k end
    table.sort(keys)
    return keys
end
local function same(a, b)
    if type(a) ~= 'table' or type(b) ~= 'table' then return a == b end
    for k, v in pairs(a) do if not same(v, b[k]) then return false end end
    for k in pairs(b) do if a[k] == nil then return false end end
    return true
end
local function frame(dt) clock = clock + (dt or 0.25); callbacks.onSimulationFrame() end

-- Feed one request file; returns the replies it caused.
local function send(name, change)
    local data = read('requests', name)
    assert(data, 'no request fixture ' .. name)
    data = data:gsub('1796700000000', string.format('%.0f', os.time() * 1000))
    if change then data = change(data) end
    local n = #native.sent
    native.queue = { { from = '192.0.2.10:50000', data = data } }
    frame()
    local out = {}
    for i = n + 1, #native.sent do out[#out + 1] = native.sent[i] end
    return out
end

-- Compare a reply with replies\<name>.json. Ids and timings are made fixed.
local function reply(name, got)
    if not got then return check(name, false, 'no reply') end
    local t = {}
    for k, v in pairs(got) do t[k] = v end
    if t.id then t.id = 'fixture-' .. name end
    if t.seconds then t.seconds = 4.2 end
    if t.status == 'expired' and t.reason then t.reason = t.reason:gsub('%d+ s$', '600 s') end
    if os.getenv('UPDATE_FIXTURES') then
        local lines = {}
        for _, k in ipairs(sorted(t)) do lines[#lines + 1] = '  ' .. F.json_encode(k) .. ': ' .. F.json_encode(t[k]) end
        local f = assert(io.open(path('tests', 'fixtures', 'dcs', 'replies', name .. '.json'), 'wb'))
        f:write('{\n' .. table.concat(lines, ',\n') .. '\n}\n'); f:close()
    end
    local want = read('replies', name)
    check(name, want and same(F.json_decode(want), t), F.json_encode(t))
end
local function last(list) return list[#list] end

reply('cas_status_delivered', last(send('cas_request_direct')))
local function answered(response)
    local n = #native.sent
    native.events = { response }
    frame(4)
    return native.sent[n + 1]
end
reply('cas_response_wilco', answered('WILCO'))
for _, c in ipairs({ { 'cas_request_dest', 'cas_response_cantco', 'CANTCO' },
                     { 'cas_request_keyhole', 'cas_response_acknowledged', 'ACKNOWLEDGED' } }) do
    local r = last(send(c[1]))
    check(c[1] .. ' delivered', r and r.status == 'delivered', r and F.json_encode(r))
    reply(c[2], answered(c[3]))
end
local r = last(send('cas_request_rotary'))
check('cas_request_rotary delivered', r and r.status == 'delivered', r and F.json_encode(r))
local n = #native.sent
frame(700)
reply('cas_status_expired', native.sent[n + 1])
check('broadcast is left alone', #send('cas_request_broadcast') == 0)
reply('cas_status_rejected', last(send('cas_request_direct', function(d)
    return (d:gsub('arma:altis', 'mgrs'):gsub('fixture%-cas_request_direct', 'bad-frame')) end)))

reply('dl_status_delivered', last(send('dl_message_chat')))
for _, name in ipairs({ 'dl_message_point', 'dl_message_drop' }) do
    local d = last(send(name))
    check(name .. ' delivered', d and d.status == 'delivered', d and F.json_encode(d))
end
reply('dl_status_rejected', last(send('dl_message_point', function(d) return (d:gsub('"lat": [%d%.]+', '"lat": 999')) end)))
for _, name in ipairs({ 'dl_message_subscribe', 'dl_message_subscribe_roster', 'keepalive' }) do
    check(name .. ' needs no answer', #send(name) == 0)
end

local function spi()
    for i = #native.sent, 1, -1 do
        local m = native.sent[i]
        if m.type == 'spi' or m.type == 'spi_stop' then return table.remove(native.sent, i) end
    end
end
native.spiRaw = { x = 1000, y = 300, z = 0, source_device = 11, broadcast_set = true, broadcast_on = true }
frame(1.1)
reply('spi', spi())
native.spiRaw.broadcast_on = false
frame(1.1)
reply('spi_stop', spi())

print(string.format('%d passed, %d failed', passed, failed))
if failed > 0 then error('tests failed') end
