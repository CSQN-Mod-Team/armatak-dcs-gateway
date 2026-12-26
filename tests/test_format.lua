-- Unit tests for armatak_sadl_format.lua, run on DCS's lua.dll via lua_host.
-- usage: lua_host.exe tests\test_format.lua <repo-dir>
local root = arg[1] or '.'
package.path = root .. '\\lua\\?.lua;' .. package.path
local F = require('armatak_sadl_format')

local passed, failed = 0, 0
local function check(name, cond, detail)
    if cond then passed = passed + 1
    else failed = failed + 1; print('FAIL ' .. name .. (detail and (': ' .. tostring(detail)) or '')) end
end
local function eq(name, got, want) check(name, got == want, 'got [' .. tostring(got) .. '] want [' .. tostring(want) .. ']') end

-- JSON ------------------------------------------------------------------
local j = F.json_decode('{"a":1,"b":[true,false,null],"c":"x\\"y\\u00e9","d":-2.5e1,"e":{}}')
eq('json int', j.a, 1)
eq('json bool', j.b[1], true)
eq('json null', j.b[3], F.null)
eq('json escape', j.c, 'x"y\195\169')
eq('json exp', j.d, -25)
check('json empty obj', type(j.e) == 'table' and next(j.e) == nil)
check('json trailing rejected', not pcall(F.json_decode, '{"a":1} x'))
check('json unterminated rejected', not pcall(F.json_decode, '{"a":"x'))
check('json garbage rejected', not pcall(F.json_decode, 'hello'))
-- L4: strict numbers, nesting limit, mixed tables encode as objects
check('json 1-2 rejected', not pcall(F.json_decode, '{"a":1-2}'))
check('json 1. rejected', not pcall(F.json_decode, '[1.]'))
eq('json exp sign', F.json_decode('[2.5E+1]')[1], 25)
check('json deep nesting rejected', not pcall(F.json_decode, string.rep('[', 200) .. string.rep(']', 200)))
check('json nesting 20 ok', pcall(F.json_decode, string.rep('[', 20) .. string.rep(']', 20)))
eq('json mixed table is an object', F.json_encode({ 1, 2, x = 3 }), '{"1":1,"2":2,"x":3}')
eq('json time in ms is not cut to 32 bits', F.json_encode({ 1797944400123, 0, -5 }), '[1797944400123,0,-5]')
eq('json array still array', F.json_encode({ 1, 2 }), '[1,2]')
-- L3: one mark table for every input
eq('mark 12 = IR', F.MARK_TYPES['12'], 'IR')
eq('mark 2 = LASER', F.MARK_TYPES['2'], 'LASER')
eq('json roundtrip', F.json_encode(F.json_decode('{"b":[1,2],"a":"q"}')), '{"a":"q","b":[1,2]}')

-- helpers -----------------------------------------------------------------
eq('ddm north east', F.ddm(42 + 10 / 60, 42.5), 'N42 10.000 E042 30.000')
eq('ddm south west', F.ddm(-33.5, -70.25), 'S33 30.000 W070 15.000')
eq('ddm rollover', F.ddm(41.99999999, 41.99999999), 'N42 00.000 E042 00.000')
eq('clean commas', F.clean('a,b//c'), 'A B/C')
eq('clean len', F.clean('abcdefgh', 4), 'ABCD')
local tn = F.track_number('JTAC-1')
check('tn octal 5', tn:match('^[0-7][0-7][0-7][0-7][0-7]$') ~= nil, tn)
eq('tn stable', F.track_number('JTAC-1'), tn)
check('tn avoids own', F.track_number('JTAC-1', tn) ~= tn)

-- cas_request mapping (sample from ArmaTAK docs/dcs-gateway.md) ------------
local sample = [[{
  "type": "cas_request", "version": 1,
  "id": "080c4ed5-4fbf-44e2-b1c5-d2f91ecb7de1", "via": "direct",
  "source": "192.168.1.20", "received_ms": 1796700000000,
  "recipient": {"dcs_unit": "Hog 1-1", "contact_uid": "abc", "callsign": "HOG11"},
  "dest": null,
  "nineline": {
    "uid": "080c4ed5", "callsign": "TGT.21.040522",
    "lat": "39.9330517", "lon": "25.2139205", "hae": "55.3",
    "type_of_control": "2", "method_of_attack": "BOT",
    "ip_name": "Park", "ip_uid": "x", "heading": "35.88", "distance": "5.0029", "distance_m": "9265.4",
    "description": "Custom, with comma", "mark_type": "2", "laser_code": "1511",
    "friendly_uid": "y", "egress_name": "Pumphouse", "egress_uid": "z",
    "egress_heading": "322.0", "egress_distance": "4688.28", "egress_pull": "R Pull",
    "block_low": "12000", "block_high": "15000", "remarks": "r", "sender": "JTAC-1",
    "munition_category": "GBU", "has_fah": "false", "munition": "GBU-12"
  }
}]]
local msg = F.json_decode(sample)
local f, err = F.from_cas_request(msg, { own_tn = '0101' })
check('map ok', f ~= nil, err)
eq('map unit', f.dcs_unit, 'Hog 1-1')
eq('map id', f.id, '080c4ed5-4fbf-44e2-b1c5-d2f91ecb7de1')
eq('map ip', f.ip, 'PARK')
eq('map hdg', f.heading, 36)
eq('map dist', string.format('%.2f', f.distance_nm), '5.00')
eq('map elev', string.format('%.0f', f.elevation_ft), '50')   -- 55.3 m HAE, geoid +40 m at Altis
eq('map desc', f.description, 'CUSTOM WITH COMMA GBU-12')
eq('map mark', f.mark, 'LASER 1511')
eq('map egress', f.egress, 'PUMPHOUSE R PULL')
eq('map egress hdg', f.egress_heading, 322)
eq('map sender tn', f.sender_tn, F.track_number('JTAC-1', '0101'))

local t28 = F.nine_line_text(f, '0101')
eq('J28.2 text', t28, 'J28.2,' .. f.sender_tn .. ',0101,1: IP:PARK//2: HDG:036//3: DIST:5.0//4: ELEV:50//' ..
    '5: DESC:CUSTOM WITH COMMA GBU-12//6: N39 55.983 E025 12.835//7: MARK:LASER 1511//' ..
    '8: FRND:SEE ATAK//9: EGRS:PUMPHOUSE R PULL 322//')
local fields = 0
for _ in t28:gmatch(',') do fields = fields + 1 end
eq('J28.2 has exactly 3 commas', fields, 3)

local t12 = F.mission_assignment_text(f, '0101')
eq('J12.0 text', t12, 'J12.0,' .. f.sender_tn .. ',0101,41,0,,39.93305,25.21392,5,0,,25,25,0,7,,,,,0,0,,,,')
-- the string we tested in the jet must still come out byte-identical
local tested = F.mission_assignment_text({ sender_tn = '00077', lat = 42.16667, lon = 42.5, elevation_ft = 425 }, '0101')
eq('J12.0 matches in-jet test', tested, 'J12.0,00077,0101,41,0,,42.16667,42.50000,5,0,,425,425,0,7,,,,,0,0,,,,')

-- coordinate mapping hook
local f2 = F.from_cas_request(msg, { coord = function(la, lo) return la + 1, lo - 1 end })
eq('coord hook lat', string.format('%.4f', f2.lat), '40.9331')

-- rejects
check('reject non cas', F.from_cas_request({ type = 'track' }) == nil)
check('reject no latlon', F.from_cas_request({ type = 'cas_request', nineline = {} }) == nil)
check('reject bad lat', F.from_cas_request({ type = 'cas_request', nineline = { lat = '99', lon = '1' } }) == nil)
local bc = F.from_cas_request(F.json_decode('{"type":"cas_request","via":"broadcast","recipient":null,"nineline":{"lat":"1","lon":"2"}}'))
check('broadcast ok', bc ~= nil and bc.dcs_unit == nil)

-- response
local r = F.json_decode(F.response_json('abc', 'Hog 1-1', 'WILCO'))
eq('resp type', r.type, 'cas_response')
eq('resp response', r.response, 'WILCO')

-- Non-finite and out-of-range numbers never reach DCS's parser
local nf = F.from_cas_request({ type = 'cas_request', id = 'nf', nineline = { lat = '41.5', lon = '45',
    heading = '1e400', hae = '1e400', distance = '-1e400', egress_heading = 'nan' } }, { own_tn = '00001' })
local nft, nfm = F.nine_line_text(nf, '00001'), F.mission_assignment_text(nf, '00001')
check('non-finite: no inf/nan in J28.2', not nft:lower():find('inf') and not nft:lower():find('nan') and not nft:find('9223372036854775808'), nft)
check('non-finite: no garbage in J12.0', not nfm:lower():find('inf') and not nfm:find('9223372036854775808'), nfm)
check('non-finite heading -> 000', nft:find('2: HDG:000//', 1, true) ~= nil, nft)
local big = F.from_cas_request({ type = 'cas_request', id = 'big', nineline = { lat = '41.5', lon = '45', hae = '1e9', distance = '1e12' } }, {})
eq('elevation clamped', big.elevation_ft, 30000)
eq('distance clamped', big.distance_nm, 999)
check('num rejects inf/nan', F.num('1e400') == nil and F.num(0 / 0) == nil and F.num('12.5') == 12.5)
local dm = F.from_dl_message({ type = 'dl_message', kind = 'mission', id = 'm', lat = 41.5, lon = 45, elev_ft = 1e400 }, { own_tn = '00001' })
check('composer mission: non-finite elevation', dm and not dm.msgs[1]:lower():find('inf') and not dm.msgs[1]:find('9223372036854775808'), dm and dm.msgs[1])

-- Coordinate frames: map_coord only for ArmaTAK's projection ("arma[:world]" or none)
local seen
local function shift(lat, lon, world) seen = world; return lat + 1, lon + 1 end
local function req(frame)
    return { type = 'cas_request', id = 'f', coord_frame = frame, nineline = { lat = '41.5', lon = '45' } }
end
local fa = F.from_cas_request(req(nil), { coord = shift })
check('no frame = arma (legacy ArmaTAK): mapped', fa and fa.lat == 42.5)
local fw = F.from_cas_request(req('arma:altis'), { coord = shift })
check('arma:<world> mapped, world passed on', fw and fw.lat == 42.5 and seen == 'altis', seen)
local fg = F.from_cas_request(req('wgs84'), { coord = shift })
check('wgs84 not mapped', fg and fg.lat == 41.5 and fg.lon == 45)
local fu, ue = F.from_cas_request(req('utm'), { coord = shift })
-- #52: an Arma frame takes the DCS ground at the mapped point
do
    local asked
    local function ground(lat, lon) asked = { lat, lon }; return 1000 end
    local function cr(frame, hae)
        return { type = 'cas_request', id = 'e', coord_frame = frame, nineline = { lat = '41.5', lon = '45', hae = hae } }
    end
    local map = function(lat, lon) return lat + 1, lon + 1 end
    local a = F.from_cas_request(cr('arma:altis', '10'), { coord = map, ground = ground })
    check('arma frame uses DCS terrain at the mapped point', asked and asked[1] == 42.5 and asked[2] == 46
        and math.abs(a.elevation_ft - 3280.84) < 0.1 and a.elevation_source == 'dcs_terrain', a.elevation_ft)
    check('9-line ELEV follows it', F.nine_line_text(a, '0101'):find('4: ELEV:3281//', 1, true), F.nine_line_text(a, '0101'))
    local b = F.from_cas_request(cr('arma:altis', '10'), { coord = map, ground = ground, line4 = 'sender' })
    check('line4 = sender keeps the text only', F.nine_line_text(b, '0101'):find('4: ELEV:-21//', 1, true)
        and math.abs(b.elevation_ft - 3280.84) < 0.1, F.nine_line_text(b, '0101'))
    local c = F.from_cas_request(cr('arma', '10'), { ground = function() return nil end })
    local G = require('armatak_geoid')
    check('no terrain: the sender value, and it says so', c.elevation_source == 'sender'
        and math.abs(c.elevation_ft - (10 - G.undulation(41.5, 45)) * 3.28083989501) < 0.1, c.elevation_ft)
    -- ArmaTAK's hae is HAE: MSL uses the geoid at the Arma map's real position, not the mapped one
    local am = F.from_cas_request(cr('arma:altis', '55.3'), { coord = function() return 25, 55 end })
    check('arma frame: HAE to MSL at the sender position', am.lat == 25 and math.abs(G.undulation(25, 55) - G.undulation(41.5, 45)) > 5
        and math.abs(am.elevation_ft - (55.3 - G.undulation(41.5, 45)) * 3.28083989501) < 0.1, am.elevation_ft)
    local moved = cr('wgs84', '55.3'); moved.sender_pos = { lat = 25, lon = 55 }
    local mv = F.from_cas_request(moved, {})
    check('a moved 9-line uses sender_pos', math.abs(mv.elevation_ft - (55.3 - G.undulation(25, 55)) * 3.28083989501) < 0.1, mv.elevation_ft)
    local mg = F.from_cas_request(moved, { ground = ground })
    check('a 9-line the hub moved from Arma takes the DCS ground', mg.elevation_source == 'dcs_terrain', mg.elevation_source)
    local un = F.from_cas_request(cr('arma:altis', '9999999.0'), { ground = ground })
    check('unknown hae takes the terrain', un.elevation_source == 'dcs_terrain' and math.abs(un.elevation_ft - 3280.84) < 0.1)
    local dl = F.from_dl_message({ type = 'dl_message', kind = 'nine_line', id = 'm', recipient = { dcs_unit = 'x' },
        nineline = { lat = '41.5', lon = '45', hae = 100 } }, { own_tn = '00101' })
    check('composer 9-line height is MSL already', dl and dl.msgs[1]:find('4: ELEV:328//', 1, true) ~= nil, dl and dl.msgs[1])
    asked = nil
    local w = F.from_cas_request(cr('wgs84', '100'), { ground = ground })
    check('wgs84 keeps the sender height, converted to MSL', not asked and w.elevation_source == 'sender_msl'
        and math.abs(w.elevation_ft - (100 - require('armatak_geoid').undulation(41.5, 45)) * 3.28083989501) < 0.1, w.elevation_ft)
end

check('unknown frame rejected', fu == nil and tostring(ue):find('coord_frame', 1, true) ~= nil, ue)

-- Line 3 units: km for rotary wing, NM for fixed wing
eq('line3 point IP NM', F.line3_metres('5.0', 'GBU'), 5 * 1852)
-- a real capture: IP in Manitoba, target in the Aegean, 8691 km apart
eq('line3 point IP NM, far apart', string.format('%.0f', F.line3_metres('4692.861350841631', 'GBU') / 1000), '8691')
eq('line3 rotary km', F.line3_metres('8.0', 'Rotary'), 8000)
eq('line3 no munition NM', F.line3_metres('5', nil), 5 * 1852)
local fd = F.from_cas_request({ type = 'cas_request', id = 'd', nineline = { lat = '41.5', lon = '45', distance = '8.0', distance_m = '8000' } }, {})
check('distance_m wins over raw distance', fd and math.abs(fd.distance_nm - 8000 / 1852) < 1e-9, fd and fd.distance_nm)

-- log rotation
local lp = os.getenv('TEMP') and (os.getenv('TEMP') .. '\\armatak_rotate_test.log') or os.tmpname()   -- os.tmpname is unusable on Windows
os.remove(lp); os.remove(lp .. '.1')
local fhl = io.open(lp, 'wb'); fhl:write(string.rep('x', 2000)); fhl:close()
check('small log kept', F.rotate_log(lp, 5000) == false)
check('big log rotated', F.rotate_log(lp, 1000) == true)
check('log starts again', io.open(lp, 'rb') == nil)
local old = io.open(lp .. '.1', 'rb')
check('old log kept as .1', old and #old:read('*a') == 2000)
if old then old:close() end
fhl = io.open(lp, 'wb'); fhl:write(string.rep('y', 3000)); fhl:close()
check('second rotation replaces .1', F.rotate_log(lp, 1000) == true)
old = io.open(lp .. '.1', 'rb')
check('.1 is the newer log', old and old:read('*a') == string.rep('y', 3000))
if old then old:close() end
os.remove(lp .. '.1')
check('missing log', F.rotate_log(lp .. '.nope') == false and F.rotate_log(nil) == false)

-- Inside DCS a file object has no seek (calling it raises an error, which the
-- hooks' pcall hid, so no log was ever rotated there). The size comes from
-- lfs.attributes instead.
do
    local real_open, real_lfs = io.open, rawget(_G, 'lfs')
    -- whatever LuaFileSystem this machine has is kept out of the way: each case says where lfs is
    local real_loaded, real_preload = package.loaded.lfs, package.preload.lfs
    package.loaded.lfs, package.preload.lfs = nil, function() error('no lfs in this test') end
    local function dcs_file(fh)             -- read, write, lines and close; no seek
        return { read = function(_, ...) return fh:read(...) end,
                 write = function(_, ...) return fh:write(...) end,
                 lines = function() return fh:lines() end,
                 close = function() return fh:close() end }
    end
    local function write_log(n) local fh = real_open(lp, 'wb'); fh:write(string.rep('z', n)); fh:close() end
    io.open = function(p, m)
        local fh, why = real_open(p, m)
        if not fh then return nil, why end
        return dcs_file(fh)
    end
    local dcs_lfs = { attributes = function(p)      -- as LuaFileSystem: a table, or nil and a reason
        local fh = real_open(p, 'rb')
        if not fh then return nil, 'cannot obtain information from file' end
        local n = fh:seek('end'); fh:close()
        return { mode = 'file', size = n }
    end }
    lfs = dcs_lfs
    os.remove(lp); os.remove(lp .. '.1')
    write_log(2500)
    local ok, r = pcall(F.rotate_log, lp, 5000)
    check('in DCS: small log kept', ok and r == false, r)
    ok, r = pcall(F.rotate_log, lp, 1000)
    check('in DCS: big log rotated without seek', ok and r == true, r)
    check('in DCS: log starts again', real_open(lp, 'rb') == nil)
    local kept = real_open(lp .. '.1', 'rb')
    check('in DCS: old log kept as .1', kept and #kept:read('*a') == 2500)
    if kept then kept:close() end
    ok, r = pcall(F.rotate_log, lp .. '.nope', 1000)
    check('in DCS: missing log', ok and r == false, r)
    -- the hooks reach lfs with require('lfs'), not as a global: that is enough
    lfs = nil
    package.loaded.lfs = dcs_lfs
    write_log(2500)
    ok, r = pcall(F.rotate_log, lp, 5000)
    check('lfs by require only: small log kept', ok and r == false, r)
    ok, r = pcall(F.rotate_log, lp, 1000)
    check('lfs by require only: big log rotated without seek', ok and r == true, r)
    kept = real_open(lp .. '.1', 'rb')
    check('lfs by require only: old log kept as .1', kept and #kept:read('*a') == 2500 and real_open(lp, 'rb') == nil)
    if kept then kept:close() end
    -- neither lfs nor seek: the size cannot be read, so the log is left alone
    package.loaded.lfs = nil
    write_log(2500)
    ok, r = pcall(F.rotate_log, lp, 1000)
    check('size cannot be read: log left alone, no error', ok and r == false, r)
    local still = real_open(lp, 'rb')
    check('size cannot be read: log still there', still ~= nil)
    if still then still:close() end
    io.open, lfs = real_open, real_lfs
    package.loaded.lfs, package.preload.lfs = real_loaded, real_preload
    os.remove(lp); os.remove(lp .. '.1')
end

-- CoT points with numbers that are not numbers (armatak_link_in.event, EPLRS)
local LIp = require('armatak_link_in')
local function pt(lat, lon, hae)
    return LIp.event('<event uid="u" type="a-f-G" how="m-g"><point lat="' .. lat .. '" lon="' .. lon .. '" hae="' .. hae ..
        '"/><detail><contact callsign="J"/><track course="nan" speed="inf"/></detail></event>')
end
local e1 = pt('42.5', '41.5', '120')
check('good point', e1.lat == 42.5 and e1.lon == 41.5 and e1.hae == 120)
for _, bad in ipairs({ { 'nan', '1' }, { '1', 'inf' }, { '91', '1' }, { '1', '-181' }, { 'x', '1' } }) do
    local e = pt(bad[1], bad[2], 'nan')
    check('bad point ' .. bad[1] .. ' ' .. bad[2], e.lat == nil and e.lon == nil and e.hae == 0)
end
local et = LIp.event({ uid = 'u', type = 'a-f-G', lat = 0 / 0, lon = 5, hae = math.huge })
check('bad protobuf point', et.lat == nil and et.lon == nil and et.hae == 0)
local okE, EP = pcall(require, 'armatak_eplrs')
if okE then
    local r = EP.read('<event uid="u" type="a-f-G" how="m-g"><point lat="1" lon="2" hae="3"/><detail><track course="nan" speed="inf"/></detail></event>')
    check('EPLRS course/speed finite or nil', r.course == nil and r.speed == nil)
    r = EP.read({ uid = 'u', type = 'a-f-G', lat = 1, lon = 2, hae = 3, course = 90, speed = 0 / 0 })
    check('EPLRS protobuf course kept, NaN speed dropped', r.course == 90 and r.speed == nil)
else
    print('skip EPLRS checks: ' .. tostring(EP))
end

-- #53: headings in the theatre's variation for the mission date
do
    local W = require('armatak_wmm')
    check('WMM2025 test value', math.abs(W.declination(80, 0, 2025.0) - 1.28) < 0.02)
    check('WMM2025 test value south', math.abs(W.declination(-80, 240, 2025.0) - 68.78) < 0.02)
    check('decimal year', math.abs(W.decimal_year({ Year = 1991, Month = 7, Day = 2 }) - 1991.4986) < 0.001)
    local old, today = W.decimal_year({ Year = 1991, Month = 1, Day = 17 }), 2026.97
    local function tvar(lat, lon) return W.declination(lat, lon, old) end
    local function svar(lat, lon) return W.declination(lat, lon, today) end
    -- an Arma terrain shifted onto Syria; the IP is 10 km due (true) south of the target
    local function shift(lat, lon) return lat - 6, lon + 12 end
    local msg = { type = 'cas_request', id = 'h', coord_frame = 'arma:x',
        nineline = { lat = '39', lon = '25', heading = '123', egress_heading = '200', distance_m = '1' } }
    local opts = { coord = shift, theatre_var = tvar, sender_var = svar }
    local f = F.from_cas_request(msg, opts)
    local want = math.floor((123 + svar(39, 25) - tvar(33, 37)) % 360 + 0.5)
    check('line 2 converted to the theatre and date', f.heading == want and want ~= 123, f.heading)
    check('egress converted too', f.egress_heading == math.floor((200 + svar(39, 25) - tvar(33, 37)) % 360 + 0.5))
    msg.positions = { ip = { lat = tostring(39 - 10000 / 111320), lon = '25' } }
    f = F.from_cas_request(msg, opts)
    check('line 2 from the mapped IP and target', f.heading == math.floor((0 - tvar(33, 37)) % 360 + 0.5), f.heading)
    check('line 3 from the mapped points', math.abs(f.distance_nm - 10000 / 1852) < 0.05, f.distance_nm)
    f = F.from_cas_request(msg, { coord = shift })
    check('no mission date: headings as sent', f.heading == 123 and f.egress_heading == 200)
end

-- #53: line 8 with a variation worked out at the target (CoT input)
do
    local asked
    local t = LIp.new({ magvar = function(lat, lon) asked = { lat, lon }; return 30 end })
    t:cot('<event uid="F1" type="a-f-G" how="m-g"><point lat="33" lon="36.99" hae="0"/><detail/></event>', 'x', 1, 'Hog')
    local req = t:cot('<event uid="T1" type="a-h-G" how="h-g-i-g-o"><point lat="33" lon="37" hae="0"/><detail>' ..
        '<link uid="F1"/><nineline closestUID="F1"/></detail></event>', 'x', 2, 'Hog')
    check('line 8 uses the variation at the target', req ~= nil and asked ~= nil and asked[1] == 33 and
        tostring(req.nineline.friendly_text):match('^SW ') ~= nil, req and req.nineline.friendly_text)
end

print(string.format('%d passed, %d failed', passed, failed))
if failed > 0 then error('tests failed') end
