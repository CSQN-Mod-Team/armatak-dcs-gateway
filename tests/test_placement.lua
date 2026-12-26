-- Map placement (armatak_placement.lua) and, through the real gateway hook,
-- the round trip in direct mode: a 9-line in the Arma frame with a non-zero
-- shift, and the jet's SPI and PPLI back in the Arma frame.
-- usage: lua_host.exe tests\test_placement.lua <repo-dir>
local root = arg[1] or '.'
package.path = root .. '\\lua\\?.lua;' .. package.path
local F = require('armatak_sadl_format')
local PL = require('armatak_placement')

local passed, failed = 0, 0
local function check(name, cond, detail)
    if cond then passed = passed + 1
    else failed = failed + 1; print('FAIL ' .. name .. (detail and (': ' .. tostring(detail)) or '')) end
end
local function near(a, b) return type(a) == 'number' and math.abs(a - b) < 1e-6 end

local HPP = [[
// made by Map-placement.html
class SRS_A3_Map {
    world = "Salkhad";
    mode = 0;
    shift[] = {"0.25000000","-0.10000000"};
};
]]

-- the module
local p = PL.parse_hpp(HPP)
check('hpp', p and p.world == 'salkhad' and p.mode == 0 and near(p.dlat, 0.25) and near(p.dlon, -0.1))
check('hpp rejects other files', PL.parse_hpp('class Other {};') == nil)
check('nothing set', PL.new({}) == nil)
local bad, why = PL.new({ placement = { world = 'vr' } })
check('bad table says why', bad == nil and tostring(why):find('shift', 1, true), why)
local c = PL.new({ placement = { world = 'salkhad', shift = { 0.25, -0.1 } } })
local a, b = c.to_dcs(32, 36.5, 'Salkhad')
check('to_dcs', near(a, 32.25) and near(b, 36.4))
a, b = c.to_arma(a, b)
check('to_arma', near(a, 32) and near(b, 36.5) and c.frame() == 'arma:salkhad')
a, b, why = c.to_dcs(32, 36.5, 'altis')
check('other terrain refused', a == nil and tostring(why):find('altis', 1, true), why)
local m = PL.new({ map_coord = function(lat, lon, world) return lat * 1.001 + 0.5, lon * 0.999 - 2, world end })
a, b = m.to_arma(m.to_dcs(32, 36.5, 'VR'))
check('map_coord inverse', near(a, 32) and near(b, 36.5) and m.frame() == 'arma:vr', tostring(a) .. ' ' .. tostring(b))

-- the gateway hook in direct mode
local clock, callbacks = 0, nil
DCS = {
    getRealTime = function() return clock end,
    getPlayerUnit = function() return '16777472' end,
    getUnitProperty = function(_, prop) if prop == 4 then return nil end return 'Hog 1-1' end,
    UNIT_NAME = 3, UNIT_CALLSIGN = 4,
    setUserCallbacks = function(t) callbacks = t end,
}
Export = {
    LoCoordinatesToGeoCoordinates = function(x, z) return { latitude = 42 + x / 1e5, longitude = 42 + z / 1e5 } end,
}
local files = {
    ['ArmaTAK-SADL.lua'] = "placement = 'SRS_A3_Map.hpp'\nlink_coord_frame = 'arma'\naddons = {}\n",
    ['SRS_A3_Map.hpp'] = HPP,
}
local realOpen = io.open
io.open = function(path, mode)
    local body = files[tostring(path):match('[^\\/]+$') or '']
    if body and tostring(path):find('fake_writedir', 1, true) then
        return { read = function() return body end, close = function() end }
    end
    return realOpen(path, mode)
end
package.preload['lfs'] = function() return { writedir = function() return root .. '\\tests\\fake_writedir\\' end } end
package.preload['log'] = function() return { INFO = 1, ERROR = 2, write = function() end } end
local native = { queue = {}, sent = {}, injected = {}, out = {}, logs = {} }
package.preload['armatak_sadl'] = function()
    return {
        open_log = function() return true end,
        log = function(s) native.logs[#native.logs + 1] = s end,
        version = function() return 'mock' end,
        start = function() return true end,
        poll = function() local q = native.queue; native.queue = {}; return q end,
        send = function(_, _, d) native.sent[#native.sent + 1] = F.json_decode(d); return true end,
        find_sadl = function() return true end,
        state = function() return { joined = true, own_tn = '0101' } end,
        inject = function(raw) native.injected[#native.injected + 1] = raw; return true end,
        hook_wilco = function() return true end,
        wilco_events = function() return {} end,
        listen = function() return true, 'mock' end, unlisten = function() end,
        send_to = function(_, _, d) native.out[#native.out + 1] = d; return 1 end,
        takproto_decode = function() return nil, 'mock' end,
        release = function() end,
        spi = function() if native.spiRaw then return native.spiRaw end return nil, 'no SPI' end,
    }
end
dofile(root .. '\\lua\\armatak_sadl_hook.lua')
local function frame(dt) clock = clock + (dt or 0.25); callbacks.onSimulationFrame() end
callbacks.onSimulationStart()

native.queue = { { from = '127.0.0.1:50555', data =
    '{"type":"cas_request","version":1,"id":"p-1","coord_frame":"arma:Salkhad","recipient":{"dcs_unit":"Hog 1-1"},'
    .. '"nineline":{"lat":"42.1666667","lon":"42.5","description":"BTR","sender":"JTAC-1"}}' } }
frame()
-- 42.1666667 + 0.25, 42.5 - 0.1
check('9-line shifted onto the theatre', native.injected[1] and native.injected[1]:find('N42 25.000 E042 24.000', 1, true),
    native.injected[1] or table.concat(native.logs, ' | '))

-- the jet's SPI on that point, as DCS world metres
native.spiRaw = { x = 41666.667, y = 100, z = 40000, source_device = 11, broadcast_set = true, broadcast_on = true }
frame(1.5)
local spi
for _, msg in ipairs(native.sent) do if msg.type == 'spi' then spi = msg end end
check('SPI back at the Arma position', spi and near(spi.lat, 42.1666667) and near(spi.lon, 42.5),
    spi and (spi.lat .. ' ' .. spi.lon))
check('SPI marked with its frame', spi and spi.coord_frame == 'arma:salkhad', spi and spi.coord_frame)

-- a composer / theatre point is left alone; an Arma one is shifted
local function point(id, extra)
    local n = #native.injected
    native.queue = { { from = '127.0.0.1:50555', data = '{"type":"dl_message","version":1,"id":"' .. id .. '","kind":"mission",'
        .. '"recipient":{"dcs_unit":"Hog 1-1"},"lat":32,"lon":36.5' .. extra .. '}' } }
    frame()
    return native.injected[n + 1] or ''
end
check('dl_message without a frame is theatre', point('d-1', ''):find('32.00000,36.50000', 1, true))
check('dl_message in the Arma frame is shifted', point('d-2', ',"coord_frame":"arma:salkhad"'):find('32.25000,36.40000', 1, true))

print(string.format('%d passed, %d failed', passed, failed))
if failed > 0 then error('tests failed') end
