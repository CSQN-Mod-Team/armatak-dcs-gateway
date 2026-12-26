-- Tests armatak_geoid.lua against EGM96 reference values.
-- usage: lua_host.exe tests\test_geoid.lua <repo-dir>
local root = arg[1] or '.'
package.path = root .. '\\lua\\?.lua;' .. package.path
local G = require('armatak_geoid')
local F = require('armatak_sadl_format')
local CO = require('armatak_cot_out')
local EP = require('armatak_eplrs')
local pass, fail = 0, 0
local function ok(c, name) if c then pass = pass + 1 else fail = fail + 1; print('FAIL ' .. name) end end
local function near(a, b, tol, name) ok(math.abs(a - b) <= tol, string.format('%s (%.2f vs %.2f)', name, a, b)) end

-- EGM96 reference undulations (m) at grid nodes / known places
near(G.undulation(0, 0), 17.16, 0.2, 'gulf of guinea')
near(G.undulation(90, 0), 13.61, 0.3, 'north pole')
near(G.undulation(-90, 0), -29.53, 0.3, 'south pole')
near(G.undulation(41.6, 41.6), 20.78, 1.5, 'Batumi area (Caucasus)')
near(G.undulation(36.2, -115.0), -28.36, 1.5, 'Nevada')
near(G.undulation(25.2, 55.3), -33.78, 3, 'Persian Gulf')
near(G.undulation(13.5, 144.8), 54.64, 6, 'Guam (steep trench area, 1 degree grid)')
near(G.undulation(41.6, 41.6), G.undulation(41.6, 41.6 + 360), 1e-9, 'longitude wraps')
near(G.undulation(41.6, 181), G.undulation(41.6, -179), 1e-9, '181 = -179')
ok(G.undulation(nil, 1) == 0 and G.undulation(0 / 0, 1) == 0, 'bad input gives 0')
ok(math.abs(G.undulation(95, 10) - G.undulation(90, 10)) < 1e-9, 'latitude clamps')

local n = G.undulation(41.6, 41.6)
near(G.msl_to_hae(100, 41.6, 41.6), 100 + n, 1e-9, 'msl to hae')
near(G.hae_to_msl(100 + n, 41.6, 41.6), 100, 1e-9, 'hae to msl')
G.enabled = false
ok(G.msl_to_hae(100, 41.6, 41.6) == 100 and G.hae_to_msl(100, 41.6, 41.6) == 100, 'disabled is a no-op')
G.enabled = true

-- 9-line: hae turns into MSL feet in both frames; alt_ref msl does not
local function elev(frame, alt_ref)
    local f = assert(F.from_cas_request({ type = 'cas_request', id = 't', coord_frame = frame,
        nineline = { lat = 41.6, lon = 41.6, hae = 1000, alt_ref = alt_ref, description = 'X' } }))
    return f.elevation_ft
end
near(elev('wgs84'), (1000 - n) * 3.28084, 1, '9-line wgs84 hae -> msl ft')
near(elev('wgs84', 'msl'), 1000 * 3.28084, 1, '9-line alt_ref msl untouched')
near(elev('arma'), (1000 - n) * 3.28084, 1, '9-line arma frame hae -> msl ft')

-- CoT out: alt_m MSL -> hae in the point
local xml = CO.ppli({ unit = 'U1', lat = 41.6, lon = 41.6, alt_m = 1000, course_deg = 0, speed_mps = 0 }, os.time())
local hae = tonumber(xml:match('hae="([%-%d%.]+)"'))
near(hae, 1000 + n, 0.06, 'ppli hae = msl + N')

print(string.format('test_geoid: %d passed, %d failed', pass, fail))
if fail > 0 then error('tests failed') end
