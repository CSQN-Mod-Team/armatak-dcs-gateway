-- Tests armatak_spi.lua with a mocked native module and Export table, plus the
-- real armatak_sadl.dll's spi() failing cleanly outside DCS.
-- usage: lua_host.exe tests\test_spi.lua <repo-dir>
local root = arg[1] or '.'
package.path = root .. '\\lua\\?.lua;' .. package.path
package.cpath = root .. '\\out\\?.dll;' .. package.cpath
local SPI = require('armatak_spi')

local passed, failed = 0, 0
local function check(name, cond, detail)
    if cond then passed = passed + 1
    else failed = failed + 1; print('FAIL ' .. name .. (detail and (': ' .. tostring(detail)) or '')) end
end
local function eq(name, got, want) check(name, got == want, 'got [' .. tostring(got) .. '] want [' .. tostring(want) .. ']') end

-- mock: 1 m of x = 1e-5 deg lat, 1 m of z = 1e-5 deg lon, origin 42N 42E
local Export = function(x, z) return 42 + x * 1e-5, 42 + z * 1e-5 end
local raw
local native = { spi = function() if raw then return raw end return nil, 'A-10C cockpit not loaded' end }

-- read -------------------------------------------------------------------
raw = nil
local s, why = SPI.read(native, Export)
check('no cockpit -> nil', s == nil and why == 'A-10C cockpit not loaded', why)

raw = { x = 0, y = 0, z = 0 }
s, why = SPI.read(native, Export)
check('zero point -> no SPI', s == nil and why == 'no SPI', why)

raw = { x = 0 / 0, y = 0, z = 1 }
s, why = SPI.read(native, Export)
check('NaN rejected', s == nil, why)

raw = { x = 1000, y = 350.5, z = -2000, source = 'avTGP_Interface', source_device = 11,
        broadcast_set = true, broadcast_on = true }
s = SPI.read(native, Export)
check('read ok', s ~= nil)
eq('lat', s.lat, 42.01)
eq('lon', s.lon, 41.98)
eq('alt', s.alt_m, 350.5)
eq('source by device', s.source, 'TGP')
eq('source class kept', s.source_class, 'avTGP_Interface')
eq('transmitting', s.transmitting, true)

raw = { x = 1, y = 0, z = 1, source = 'avMaverick_Interface' }
s = SPI.read(native, Export)
eq('source by class', s.source, 'MAVERICK')
eq('unknown broadcast -> not transmitting', s.transmitting, false)

raw = { x = 1, y = 0, z = 1, source_device = 21, broadcast_set = true, broadcast_on = false }
s = SPI.read(native, Export)
eq('steerpoint source', s.source, 'STEERPOINT')
eq('set but not on -> not transmitting', s.transmitting, false)

eq('unknown source', SPI.source_name({}), 'UNKNOWN')
eq('odd class passes through', SPI.source_name({ source = 'avSomething' }), 'avSomething')
check('no converter -> nil', SPI.read(native, nil) == nil)
check('bad conversion -> nil', SPI.read(native, function() error('x') end) == nil)
check('non-number conversion -> nil', SPI.read(native, function() return nil end) == nil)

-- default converter: Export first, then terrain
_G.Export = { LoCoordinatesToGeoCoordinates = function(x, z) return { latitude = x, longitude = z } end }
local c = SPI.default_converter()
local la, lo = c(1, 2)
check('default converter uses Export', la == 1 and lo == 2)
_G.Export = nil
package.loaded.terrain = { convertMetersToLatLon = function(x, z) return -x, -z end }
c = SPI.default_converter()
la, lo = c(1, 2)
check('default converter falls back to terrain', la == -1 and lo == -2)
package.loaded.terrain = nil
package.preload.terrain = function() error('no terrain') end
check('no converter outside DCS', SPI.default_converter() == nil)

-- tracker ------------------------------------------------------------------
local function snap(x, on, src)
    return { x = x, y = 0, z = 0, lat = 42, lon = 42, source = src or 'TGP', transmitting = on }
end
local tr = SPI.tracker{ min_move_m = 10, refresh_s = 5 }
check('idle -> nothing', tr:update(snap(0, false), 0) == nil)
check('nil snapshot while idle -> nothing', tr:update(nil, 0) == nil)
local ev = tr:update(snap(0, true), 1)
check('start -> spi', ev and ev.kind == 'spi' and ev.source == 'TGP')
check('small move -> nothing', tr:update(snap(5, true), 2) == nil)
ev = tr:update(snap(20, true), 3)
check('big move -> spi', ev and ev.kind == 'spi' and ev.x == 20)
check('still within refresh -> nothing', tr:update(snap(20, true), 7.9) == nil)
ev = tr:update(snap(20, true), 8)
check('refresh -> spi', ev and ev.kind == 'spi')
ev = tr:update(snap(20, true, 'MAVERICK'), 8.1)
check('source change -> spi', ev and ev.source == 'MAVERICK')
ev = tr:update(snap(20, false), 9)
check('stop -> spi_stop', ev and ev.kind == 'spi_stop')
check('stop once', tr:update(snap(20, false), 10) == nil)
check('unreadable after stop -> nothing', tr:update(nil, 11) == nil)
ev = tr:update(snap(0, true), 12)
check('restart -> spi', ev and ev.kind == 'spi')
ev = tr:update(nil, 13)
check('unreadable while sending -> spi_stop', ev and ev.kind == 'spi_stop')

-- real DLL outside DCS -------------------------------------------------------
local okN, N = pcall(require, 'armatak_sadl')
check('native loads', okN, N)
if okN then
    check('native has spi()', type(N.spi) == 'function')
    local r, w = N.spi()
    check('native spi fails cleanly', r == nil and w == 'A-10C cockpit not loaded', w)
    local s2, w2 = SPI.read(N, Export)
    check('read over real DLL fails cleanly', s2 == nil and type(w2) == 'string', w2)
end

print(string.format('%d passed, %d failed', passed, failed))
if failed > 0 then error('tests failed') end
