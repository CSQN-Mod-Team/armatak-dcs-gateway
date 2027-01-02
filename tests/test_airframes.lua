-- The CoT type and airframe name a jet reports (armatak_cot_out), pure Lua.
-- usage: lua_host.exe tests\test_airframes.lua <repo-dir>
local root = arg[1] or '.'
package.path = root .. '\\lua\\?.lua;' .. package.path
local CO = require('armatak_cot_out')

local passed, failed = 0, 0
local function check(name, cond, detail)
    if cond then passed = passed + 1
    else failed = failed + 1; print('FAIL ' .. name .. (detail ~= nil and (': ' .. tostring(detail)) or '')) end
end
local function is(unitType, typ, name)
    local t, n = CO.airframe(unitType)
    check(tostring(unitType), t == typ and n == name, tostring(t) .. ' ' .. tostring(n))
end

is('A-10C_2', 'a-f-A-M-F-A', 'A-10C II')
is('F-16C_50', 'a-f-A-M-F-F', 'F-16C')
is('FA-18C_hornet', 'a-f-A-M-F-F', 'F/A-18C')
is('AH-64D_BLK_II', 'a-f-A-M-H-A', 'AH-64D')
is('UH-1H', 'a-f-A-M-H-U', 'UH-1H')
is('CH-47Fbl1', 'a-f-A-M-H-C', 'CH-47F')
-- a mod or a new module: its DCS name, and no claim about what it is
is('Some-Mod_1', 'a-f-A-M', 'Some-Mod_1')
is(nil, 'a-f-A-M', 'aircraft')
is('', 'a-f-A-M', 'aircraft')

-- cot_output.type: set by hand it wins. The value every installed config
-- holds from the old example means "not set".
local function pick(cfgType, unitType) return (CO.airframe(unitType, cfgType)) end
check('configured type wins', pick('a-f-A-M-F-Q', 'F-16C_50') == 'a-f-A-M-F-Q', pick('a-f-A-M-F-Q', 'F-16C_50'))
check('old example value is automatic', pick('a-f-A-M-F-A', 'F-16C_50') == 'a-f-A-M-F-F', pick('a-f-A-M-F-A', 'F-16C_50'))

local pos = { unit = 'Viper 1-1', callsign = 'VIPER 11', lat = 42, lon = 43, alt_m = 1000 }
local typ, name = CO.airframe('F-16C_50')
local ppli = CO.ppli(pos, 0, { type = typ, aircraft = name })
check('ppli type', ppli:find('type="a-f-A-M-F-F"', 1, true), ppli)
check('ppli takv', ppli:find('<takv platform="DCS World" device="F-16C"', 1, true), ppli)
check('ppli remarks', ppli:find('<remarks>DCS F-16C Viper 1-1</remarks>', 1, true), ppli)
check('spi names its parent type', CO.spi(pos, { lat = 42, lon = 43 }, 0, { type = typ }):find('type="a-f-A-M-F-F" relation="p-p"', 1, true))
local chat = CO.geochat({ from_uid = 'DCS-Viper_1-1', to_uid = 'ANDROID-1', text = 'WILCO', from_type = typ }, 0)
check('chat names its sender type', chat:find('type="a-f-A-M-F-F" relation="p-p"', 1, true), chat)

-- The map's angle to true north: pos.map_north is two points 1 km apart along
-- map north at the jet. Map north leans east of true north on one side of a
-- map's centre line and west on the other.
local function north(deg, lat, lon)
    local d = 0.008993216
    return { string.format('%.9f', lat), string.format('%.9f', lon),
             string.format('%.9f', lat + d * math.cos(math.rad(deg))),
             string.format('%.9f', lon + d * math.sin(math.rad(deg)) / math.cos(math.rad(lat))) }
end
local function near(a, b) return a ~= nil and math.abs(a - b) < 0.01 end
check('map angle, west of the centre line', near(CO.map_angle(north(4.9, 43.1, 40.6)), 4.9), CO.map_angle(north(4.9, 43.1, 40.6)))
check('map angle, east of the centre line', near(CO.map_angle(north(-3.2, 41.6, 45.0)), -3.2), CO.map_angle(north(-3.2, 41.6, 45.0)))
check('course through 360', near(CO.true_deg(358, north(4.9, 43.1, 40.6)), 2.9), CO.true_deg(358, north(4.9, 43.1, 40.6)))
check('course back through 0', near(CO.true_deg(1, north(-3.2, 41.6, 45.0)), 357.8), CO.true_deg(1, north(-3.2, 41.6, 45.0)))
check('no points, no true course', CO.true_deg(90, nil) == nil and CO.true_deg(90, {}) == nil)
check('no course, no true course', CO.true_deg(nil, north(1, 42, 43)) == nil)
local function course(p) return CO.ppli(p, 0):match('<track course="([%d%.]+)"') end
pos.course_deg, pos.heading_deg = 90, 80
pos.true_course_deg = 94.9
check('ppli sends the true course', course(pos) == '94.9' and pos.course_deg == 90, course(pos))
pos.true_course_deg = nil
check('ppli without it sends the old course', course(pos) == '90.0', course(pos))

-- DCS x, z -> lat, lon: either of the two names DCS's documents give, else the
-- terrain module; one that errors falls through to the next.
local function geo(lat) return function(x, z) return { latitude = lat, longitude = x + z } end end
local function first(E) return (CO.geo_converter(E)(1, 2)) end
check('converter: the Export.lua name', first({ LoLoCoordinatesToGeoCoordinates = geo(11) }) == 11)
check('converter: the API page name', first({ LoCoordinatesToGeoCoordinates = geo(12) }) == 12)
check('converter: none', first({}) == nil and first(nil) == nil)
package.loaded.terrain = { convertMetersToLatLon = function() return 13, 14 end }
check('converter: the terrain module', first(nil) == 13)
check('converter: one that errors falls through', first({ LoLoCoordinatesToGeoCoordinates = function() error('no') end }) == 13)
package.loaded.terrain = nil

print(string.format('test_airframes: %d passed, %d failed', passed, failed))
if failed > 0 then error('test_airframes failed') end
