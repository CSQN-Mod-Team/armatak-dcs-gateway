-- KLV metadata for the pod video: the MISB ST 0601 packet (written, read back
-- and compared) and the streamer's use of the DLL's relay, mocked.
-- usage: lua_host.exe tests\test_klv.lua <repo-dir>
local root = arg[1] or '.'
package.path = root .. '/lua/?.lua;' .. root .. '\\lua\\?.lua;' .. package.path
local KLV = require('armatak_klv')
local TV = require('armatak_tgp_video')

local passed, failed = 0, 0
local function check(name, cond, detail)
    if cond then passed = passed + 1
    else failed = failed + 1; print('FAIL ' .. name .. (detail ~= nil and (': ' .. tostring(detail)) or '')) end
end
local function near(a, b, tol) return type(a) == 'number' and math.abs(a - b) <= tol end

-- ---------------------------------------------------------------- a reader
local function uint(s) local v = 0; for i = 1, #s do v = v * 256 + s:byte(i) end return v end
local function sint(s) local v = uint(s); if v >= 2 ^ (8 * #s - 1) then v = v - 2 ^ (8 * #s) end return v end
local function read(p)
    local i = 17
    local n = p:byte(i); i = i + 1
    if n >= 128 then local k = n - 128; n = uint(p:sub(i, i + k - 1)); i = i + k end
    local tags, order = {}, {}
    local stop = i + n
    while i < stop do
        local t = p:byte(i); i = i + 1
        if t >= 128 then t = (t - 128) * 128 + p:byte(i); i = i + 1 end
        local len = p:byte(i)
        tags[t == 136 and 'leap' or t], order[#order + 1] = p:sub(i + 1, i + len), t
        i = i + 1 + len
    end
    return tags, order, stop == #p + 1
end
local U = function(s, lo, hi) return lo + uint(s) / (2 ^ (8 * #s) - 1) * (hi - lo) end
local I = function(s, max) return sint(s) / (2 ^ (8 * #s - 1) - 1) * max end

-- ---------------------------------------------------------------- the packet
local p = KLV.packet{ time_us = 1798405200000000, sensor_lat = 60.17682296961, sensor_lon = -128.42675904204,
    sensor_alt = 14190.72, platform_heading = 159.97, hfov = 4, rel_azimuth = 312.5, rel_elevation = -27.25,
    rel_roll = 0, slant_range = 8500, center_lat = -10.54238863314, center_lon = 29.15789012292,
    center_elevation = 3216 }
local tags, order, whole = read(p)
check('universal key', p:sub(1, 16) == KLV.KEY and #KLV.KEY == 16)
check('length matches', whole)
check('time first, checksum last', order[1] == 2 and order[#order] == 1, table.concat(order, ','))
check('checksum', uint(tags[1]) == KLV.checksum(p:sub(1, -3)))
check('time', uint(tags[2]) == 1798405200000000, uint(tags[2]))
-- the worked example of ST 0601 for tag 13: 60.17682296961 -> 55 95 B6 6D
check('ST 0601 latitude example', tags[13] == '\85\149\182\109', uint(tags[13]))
check('sensor position', near(I(tags[13], 90), 60.176823, 1e-6) and near(I(tags[14], 180), -128.426759, 1e-6))
check('sensor altitude', near(U(tags[15], -900, 19000), 14190.72, 0.31))
check('heading', near(U(tags[5], 0, 360), 159.97, 0.01))
check('field of view', near(U(tags[16], 0, 180), 4, 0.01))
check('sensor angles', near(U(tags[18], 0, 360), 312.5, 1e-5) and near(I(tags[19], 180), -27.25, 1e-5) and uint(tags[20]) == 0)
check('slant range', near(U(tags[21], 0, 5000000), 8500, 0.01))
check('frame centre', near(I(tags[23], 90), -10.542389, 1e-6) and near(I(tags[24], 180), 29.157890, 1e-6)
    and near(U(tags[25], -900, 19000), 3216, 0.31))
check('version', tags[65] == string.char(19))
tags = read(KLV.packet{ time_us = 0, sensor_lat = 95, platform_heading = -90, platform_pitch = -30 })
check('out of range is clamped', near(I(tags[13], 90), 90, 1e-6) and near(U(tags[5], 0, 360), 270, 0.01)
    and near(I(tags[6], 20), -20, 0.001))
check('missing fields are left out', tags[23] == nil and tags[15] == nil)

-- ---------------------------------------------------------------- stage 1 items
local function hex(x) return (tostring(x):gsub('.', function(c) return string.format('%02x', c:byte()) end)) end
local sensorId, platformId = string.rep('\17', 16), string.rep('\34', 16)
tags = read(KLV.packet{ time_us = 0, mission_id = 'DCS SIMULATION', target_width = 5000, leap_seconds = 29,
    security = { classification = 'UNCLASSIFIED', classifying_country = 'CA', object_countries = 'CA' },
    core_id = { sensor = sensorId, platform = platformId } })
check('mission ID', tags[3] == 'DCS SIMULATION', tags[3])
check('target width', tags[22] and near(U(tags[22], 0, 10000), 5000, 0.1))
check('leap seconds', tags[136 % 128] == nil and tags.leap == '\29', tags.leap and hex(tags.leap))
-- ST 0102 local set: classification, coding method (ISO-3166 two letter), //CA,
-- object coding method, object country in UTF-16, version 12
check('security set', tags[48] and hex(tags[48]) == '010101' .. '020101' .. '03042f2f4341' .. '0c0101' .. '0d0400430041' .. '1602000c',
    tags[48] and hex(tags[48]))
-- ST 1204 core identifier: version 1, virtual sensor and virtual platform
check('core identifier', tags[94] == '\1\80' .. sensorId .. platformId, tags[94] and hex(tags[94]))
-- NATO is not an ISO 3166 code: a field with it takes the "mixed" method, ISO
-- 3166 Mixed = 11 in item 2 (ST 0102)
local nato = KLV.security({ classification = 'UNCLASSIFIED', classifying_country = 'nato', object_countries = 'CA' })
check('NATO classifies', nato and nato.classifying_country == 'NATO')
tags = read(KLV.packet{ time_us = 0, security = nato })
check('NATO marking bytes', tags[48] and hex(tags[48]) == '010101' .. '02010b' .. '03062f2f4e41544f' .. '0c0101' .. '0d0400430041' .. '1602000c',
    tags[48] and hex(tags[48]))
check('security: no other four letters', KLV.security({ classification = 'SECRET', classifying_country = 'ABCD', object_countries = 'CA' }) == nil)
-- item 12 has no known value for a mixed method, so NATO is not an object country yet
check('security: NATO as object country is refused', KLV.security({ classification = 'SECRET', classifying_country = 'NATO', object_countries = 'NATO' }) == nil)
check('misp offset', KLV.MISP_OFFSET_US == 28999918 and KLV.LEAP_SECONDS == 29)

check('security: complete settings', KLV.security({ classification = 'unclassified', classifying_country = 'ca', object_countries = 'ca;us' }).object_countries == 'CA;US')
for name, cfg in pairs{ ['nothing'] = false, ['no country'] = { classification = 'UNCLASSIFIED', object_countries = 'CA' },
    ['no object country'] = { classification = 'UNCLASSIFIED', classifying_country = 'CA' },
    ['unknown classification'] = { classification = 'PUBLIC', classifying_country = 'CA', object_countries = 'CA' },
    ['country name'] = { classification = 'SECRET', classifying_country = 'Canada', object_countries = 'CA' } } do
    check('security: not guessed from ' .. name, KLV.security(cfg or nil) == nil)
end

-- ---------------------------------------------------------------- the streamer
local procs, relays, sets, stops, said = {}, {}, {}, {}, {}
local native = {
    proc_start = function(cmd) procs[#procs + 1] = { cmd = cmd, alive = true }; return #procs, 100 end,
    proc_alive = function(id) if procs[id].alive then return true end return false, 1 end,
    proc_stop = function(id) procs[id].alive = false; return true end,
    klv_start = function(host, port, ttl, iface)
        relays[#relays + 1] = { host, port, ttl, iface }
        return #relays, 50123, port == 0 and 50456 or port
    end,
    klv_set = function(id, bytes) sets[#sets + 1] = { id, bytes }; return true end,
    klv_stop = function(id) stops[#stops + 1] = id; return true end,
}
local function log(s) said[#said + 1] = s end
local function streamer(user, n)
    user.autostart, user.enabled, user.log_path = true, true, 'L.log'
    user.region, user.monitor, user.encoder = { x = 0, y = 0, w = 600, h = 600 }, 0, 'libx264'
    return TV.new(user, n or native, log, {})
end
local pos = { unit = 'Hog11', callsign = 'Hog 1-1', lat = 42.0, lon = 41.0, alt_m = 4000, heading_deg = 90, pitch_deg = 0, bank_deg = 0,
    map_north = { 42.0, 41.0, 42.009, 41.0 } }
local spi = { lat = 42.05, lon = 41.0, alt_m = 100, source = 'TGP' }

local s = streamer({})
s:tick(1, 'A-10C_2')
check('off by default', s:running() and #relays == 0 and not s:klv_due(2) and procs[1].cmd:find('239.255.17.40:17400', 1, true))
s:stop('test')

s = streamer({ klv = true })
s:tick(1, 'A-10C_2')
check('relay takes the multicast address', #relays == 1 and relays[1][1] == '239.255.17.40' and relays[1][2] == 17400 and relays[1][3] == 1)
check('ffmpeg sends to the relay', procs[#procs].cmd:find('udp://127.0.0.1:50123?pkt_size=1316', 1, true)
    and not procs[#procs].cmd:find('239.255', 1, true), procs[#procs].cmd)
check('ATAK is still told the real address', s:detail(pos, spi):find('udp://239.255.17.40:17400', 1, true))
check('metadata due', s:klv_due(1))
s:klv_update(1, pos, spi, 1798405200)
tags = read(sets[1][2])
check('metadata sent', sets[1][1] == 1 and near(I(tags[13], 90), 42, 1e-6) and near(I(tags[23], 90), 42.05, 1e-6))
-- the point is due north of a jet heading east: 270 degrees from the nose
check('angle from the nose', near(U(tags[18], 0, 360), 270, 0.1), U(tags[18], 0, 360))
check('looks down', I(tags[19], 180) < -20)
check('mission ID marks a simulation', tags[3] == 'DCS SIMULATION')
check('no made-up pitch and roll', tags[6] == nil and tags[7] == nil)
check('no made-up field of view or target width', tags[16] == nil and tags[17] == nil and tags[22] == nil)
check('no marking unless set', tags[48] == nil)
check('UTC by default, no leap seconds', uint(tags[2]) == 1798405200000000 and tags.leap == nil)
check('no core identifier without the DLL\'s random IDs', tags[94] == nil)
check('not again at once', not s:klv_due(1.1) and s:klv_due(1.25))
s:klv_update(2, pos, { lat = 42.05, lon = 41, source = 'steerpoint' }, 1798405201)
tags = read(sets[2][2])
check('no look point unless the pod owns the SPI', tags[23] == nil and tags[18] == nil and tags[13] ~= nil)
s:stop('test')
check('relay stops with the stream', #stops == 1 and not s:klv_due(9))

-- one packet through a new streamer
local function sample(user, pos_, spi_, utc, nat, dirs)
    user.klv, user.autostart, user.enabled, user.log_path = true, true, true, 'L.log'
    user.region, user.monitor, user.encoder = { x = 0, y = 0, w = 600, h = 600 }, 0, 'libx264'
    local x = TV.new(user, nat or native, log, dirs or {})
    x:tick(1, 'A-10C_2')
    x:klv_update(1, pos_, spi_, utc)
    x:stop('test')
    return read(sets[#sets][2])
end
tags = sample({}, pos, spi, 1798405200.25)
check('time to the fraction of a second', uint(tags[2]) == 1798405200250000, uint(tags[2]))
tags = sample({ klv_misp_time = true }, pos, spi, 1798405200)
check('MISP time when set', uint(tags[2]) == 1798405228999918 and tags.leap == '\29', uint(tags[2]))
tags = sample({}, pos, { lat = 42.05, lon = 41, alt_m = 100, source = 'TGP', hfov = 4, vfov = 3 }, 1)
local rng = uint(tags[21]) / (2 ^ 32 - 1) * 5000000
check('a field of view that is known is sent, with the target width', near(U(tags[16], 0, 180), 4, 0.01)
    and near(U(tags[17], 0, 180), 3, 0.01) and near(U(tags[22], 0, 10000), 2 * rng * math.tan(math.rad(2)), 0.2))
tags = sample({}, { lat = 42, lon = 41 }, spi, 1)
check('unknown altitude and heading are left out', tags[15] == nil and tags[5] == nil and tags[18] == nil
    and tags[19] == nil and tags[21] == nil and tags[23] ~= nil)
tags = sample({}, pos, { lat = 42.05, lon = 41, source = 'TGP' }, 1)
check('unknown target height is left out, and with it the angles', tags[25] == nil and tags[18] == nil and tags[19] == nil
    and tags[20] == nil and tags[21] == nil and tags[23] ~= nil)

-- platform pitch and roll (items 90, 91) and the pod's angles in the jet's own frame
local function fromHex(h) return (h:gsub('%x%x', function(x) return string.char(tonumber(x, 16)) end)) end
local ex = KLV.packet{ time_us = 0, platform_pitch_full = -0.43152510208614414, platform_roll_full = 3.4058139815022304 }
check('the document\'s pitch bytes', ex:find(fromHex('5a04ff62e2f2'), 1, true))
check('the document\'s roll bytes', ex:find(fromHex('5b0404d804df'), 1, true))
check('roll beyond 90 is "out of range", not clamped', read(KLV.packet{ time_us = 0, platform_roll_full = 90.5 })[91] == '\128\0\0\0'
    and read(KLV.packet{ time_us = 0, platform_roll_full = -179 })[91] == '\128\0\0\0')

local function same(a, b) return math.abs((a - b + 180) % 360 - 180) < 0.001 end
for _, c in ipairs({
    { 90, 0, 0, 120, -30,      30, -30, 0 },
    { 0, 10, 0, 0, -30,        0, -40, 0 },
    { 0, 0, 30, 90, -30,       90, 0, 0 },
    { 0, 0, 30, 270, -30,      270, -60, 0 },
    { 0, 0, 30, 0, -30,        16.1021, -25.6589, 326.3099 },
    { 45, 5, 60, 100, -25,     58.1745, 24.1912, 324.2898 },
    { 200, -12, -45, 150, -40, 308.0137, 2.4502, 20.0117 },
    { 0, 20, -80, 300, -10,    310.3551, 51.4746, 60.8242 },
}) do
    local az, el, roll = TV.relative(c[1], c[2], c[3], c[4], c[5])
    check('pod angles for ' .. table.concat(c, ' ', 1, 5), same(az, c[6]) and same(el, c[7]) and same(roll, c[8]),
        string.format('%.4f %.4f %.4f', az, el, roll))
end

local function att(pitch, bank) return { lat = 42, lon = 41, alt_m = 4000, heading_deg = 90, pitch_deg = pitch, bank_deg = bank,
    map_north = { 42, 41, 42.009, 41 } } end
tags = sample({}, att(5, -30), spi, 1)
check('attitude sent as items 90 and 91', tags[90] and tags[91] and near(I(tags[90], 90), 5, 1e-6) and near(I(tags[91], 90), -30, 1e-6))
check('not as items 6 and 7', tags[6] == nil and tags[7] == nil)
local az, el = TV.look(att(5, -30), spi)
local wa, we, wr = TV.relative(90, 5, -30, az, el)
check('pod angles are the jet\'s own', tags[18] and near(U(tags[18], 0, 360), wa, 1e-5) and near(I(tags[19], 180), we, 1e-5)
    and near(U(tags[20], 0, 360), wr, 1e-5))
tags = sample({}, att(0, 25), nil, 1)
check('attitude without a look point', tags[91] and tags[18] == nil)
tags = sample({}, att(2, 150), spi, 1)
check('inverted: roll out of range, no pod angles', tags[91] == '\128\0\0\0' and tags[90] ~= nil
    and tags[18] == nil and tags[19] == nil and tags[20] == nil)
check('inverted: frame centre, range and width stay', tags[23] ~= nil and tags[21] ~= nil)
-- DCS's Heading is from the map's north, which is off true north by an angle
-- that changes with place: two points 1 km apart along map north give it
local function northAt(deg)
    local d = 0.008993216     -- 1 km in degrees of latitude
    return { 42, 41, 42 + d * math.cos(math.rad(deg)), 41 + d * math.sin(math.rad(deg)) / math.cos(math.rad(42)) }
end
for _, off in ipairs({ 4.9, -4.9 }) do     -- east and west of the map's centre line
    local j = att(0, 0); j.map_north = northAt(off)
    tags = sample({}, j, spi, 1)
    check('item 5 is the true heading, map north ' .. off, near(U(tags[5], 0, 360), 90 + off, 0.02), U(tags[5], 0, 360))
    check('and the pod angle is from it, ' .. off, near(U(tags[18], 0, 360), (TV.look(j, spi) - 90 - off) % 360, 0.02))
end
local lost = att(2, 3); lost.map_north = nil
tags = sample({}, lost, spi, 1)
check('map north unknown: no heading, no pod angles', tags[5] == nil and tags[18] == nil and tags[19] == nil and tags[20] == nil)
check('map north unknown: attitude and look point stay', tags[90] ~= nil and tags[91] ~= nil and tags[23] ~= nil)
for name, p_ in pairs{ none = att(nil, nil), ['pitch only'] = att(3, nil), ['bank only'] = att(nil, 3) } do
    tags = sample({}, p_, spi, 1)
    check('attitude ' .. name .. ': nothing of it, no level jet', tags[90] == nil and tags[91] == nil and tags[18] == nil
        and tags[19] == nil and tags[20] == nil and tags[23] ~= nil)
end

local marking = { classification = 'UNCLASSIFIED', classifying_country = 'CA', object_countries = 'CA' }
tags = sample({ klv_security = marking }, pos, spi, 1)
check('marking from the settings', tags[48] and tags[48]:find('//CA', 1, true))
-- a wrong setting sends nothing, and nothing is filled in
for name, bad in pairs{ ['one part only'] = { classification = 'SECRET' }, ['an empty one'] = {}, ['a word'] = 'secret', ['true'] = true } do
    said = {}
    tags = sample({ klv_security = bad }, pos, spi, 1)
    check('no marking from ' .. name .. ', and the log says why', tags[48] == nil
        and table.concat(said, '|'):find('klv_security', 1, true))
end
said = {}
tags = sample({ klv_security = false }, pos, spi, 1)
check('false sends none, quietly', tags[48] == nil and not table.concat(said, '|'):find('klv_security', 1, true))

-- object_countries = 'map': the country (or countries) the mission's map covers
local onMap = { classification = 'UNCLASSIFIED', classifying_country = 'NATO', object_countries = 'map' }
local function of(theatre)
    local m = KLV.security(onMap, theatre)
    return m and m.object_countries
end
check('a map with one country', of('Nevada') == 'US', of('Nevada'))
-- ST 0102.10-26: the country under the centre of the picture must be listed, so
-- every country the pod could look at on the map is
for theatre, list in pairs{ Caucasus = 'GE;RU;TR;AM;AZ;UA', PersianGulf = 'AE;IR;OM;QA;SA;BH', Syria = 'SY;LB;CY;TR;IL;JO;IQ;PS',
    SinaiMap = 'EG;IL;JO;SA;PS;LB;SY', Normandy = 'FR;GB;BE;JE;GG', TheChannel = 'FR;GB;BE;NL', Kola = 'NO;SE;FI;RU',
    Afghanistan = 'AF;PK;IR;TM;UZ;TJ;CN', Iraq = 'IQ;IR;SY;TR;JO;SA;KW', GermanyCW = 'DE;PL;CZ;DK;NL;BE;LU;FR;AT;CH' } do
    check('every country on ' .. theatre, of(theatre) == list, of(theatre))
end
for _, t in ipairs({ 'Caucasus', 'Nevada', 'PersianGulf', 'Syria', 'SinaiMap', 'Falklands', 'MarianaIslands', 'MarianaIslandsWWII', 'Normandy',
                     'TheChannel', 'Kola', 'Afghanistan', 'Iraq', 'GermanyCW' }) do
    check('map has a country list: ' .. t, of(t) ~= nil)
end
check('unknown map, no marking', of('Narnia') == nil and of(nil) == nil)
check('explicit codes ignore the map', KLV.security(marking, 'Nevada').object_countries == 'CA')

do
    local theatre = 'Caucasus'
    local x = TV.new({ klv = true, autostart = true, enabled = true, log_path = 'L.log', klv_security = onMap,
        region = { x = 0, y = 0, w = 600, h = 600 }, monitor = 0, encoder = 'libx264' }, native, log,
        { theatre = function() return theatre end })
    said = {}
    x:tick(1, 'A-10C_2')
    local function send(t)
        theatre = t
        x:klv_update(1, pos, spi, 1)
        return read(sets[#sets][2])[48]
    end
    local function logged(text)
        local n = 0
        for _, l in ipairs(said) do if l:find(text, 1, true) then n = n + 1 end end
        return n
    end
    local m = send('Caucasus')
    check('NATO marks the map\'s country', m and m:find('//NATO', 1, true) and m:find('\0G\0E\0;\0R\0U', 1, true))
    m = send('Nevada')
    check('the next mission has its own map', m and m:find('\13\4\0U\0S', 1, true))
    check('unknown map sends no marking', send('Narnia') == nil and send('Narnia') == nil)
    check('and the log says why, once', logged('Narnia') == 1, logged('Narnia'))
    check('no map yet sends no marking', send(nil) == nil and send(nil) == nil and logged('not known yet') == 1)
    check('the marking comes back with a map', send('Iraq') ~= nil)
    check('no complaint about the setting', logged('klv_security needs') == 0)
    x:stop('test')
end

-- the DLL's clock and random IDs
local nat = {}
for k, v in pairs(native) do nat[k] = v end
local made = 0
nat.utc_us = function() return 1798405201500000 end
nat.uuid = function() made = made + 1; return string.rep(string.char(made), 16) end
local disk = {}
local idDirs = { klv_id_file = 'ID.txt', klv_read = function(p) return disk[p] end,
                 klv_write = function(p, v) disk[p] = v; return true end }
tags = sample({}, pos, spi, nil, nat, idDirs)
check('time from the DLL\'s clock', uint(tags[2]) == 1798405201500000, uint(tags[2]))
local first94 = tags[94]
check('core identifier from two new IDs', first94 and #first94 == 34 and made == 2)
tags = sample({}, pos, spi, nil, nat, idDirs)
check('the same identifier at the next DCS start', tags[94] == first94 and made == 2, made)
disk['ID.txt'] = 'not an id\n'
tags = sample({}, pos, spi, nil, nat, idDirs)
check('a broken file gets new ones', tags[94] ~= first94 and made == 4)

local stopped = #stops
s = streamer({ klv = true })
s:tick(1, 'A-10C_2')
procs[#procs].alive = false
local n = #relays
s:tick(100, 'A-10C_2')
s:tick(106, 'A-10C_2')
check('a restart has its own relay', #stops == stopped + 1 and #relays == n + 1 and s:running())
s:stop('test')

n = #relays
s = streamer({ klv = true, url = 'rtsp://10.0.0.2:8554/jet', advertise_url = 'rtsp://10.0.0.2:8554/jet' })
s:tick(1, 'A-10C_2')
check('not over rtsp', s:running() and #relays == n and said[#said - 1]:find('only a udp', 1, true), said[#said - 1])
s:stop('test')

-- a video lease: published over SRT by a second ffmpeg behind the relay
said = {}
s = streamer({ klv = true, mediamtx = { host = 'video.example.com', path = 'lease1', publish_user = 'u', publish_pass = 'secret' } })
local first = #procs + 1
s:tick(1, 'A-10C_2')
local fwd, enc = procs[first], procs[first + 1]
check('lease: relay to this PC', relays[#relays][1] == '127.0.0.1' and relays[#relays][2] == 0)
check('lease: the second ffmpeg takes the relay\'s stream to the server', fwd and fwd.cmd:find('udp://127.0.0.1:50456?', 1, true)
    and fwd.cmd:find('-map 0 -c copy', 1, true) and fwd.cmd:find('srt://video.example.com:8890?streamid=publish:lease1:u:secret', 1, true), fwd and fwd.cmd)
check('lease: the encoder sends to the relay', enc and enc.cmd:find('udp://127.0.0.1:50123?', 1, true)
    and not enc.cmd:find('example.com', 1, true), enc and enc.cmd)
-- without this, -c copy holds the video back for as long as the metadata pauses
check('lease: a pause in the metadata does not hold the video', fwd and fwd.cmd:find('-max_interleave_delta 100000 ', 1, true), fwd and fwd.cmd)
check('lease: password not logged', not table.concat(said, '|'):find('secret', 1, true))
check('lease: ATAK gets the RTSP address', s:detail(pos, spi):find('rtsp://video.example.com:8554/lease1', 1, true))
s:klv_update(1, pos, spi, 1798405200)
check('lease: metadata sent', sets[#sets][1] == #relays)
s:stop('test')
check('lease: STOP ends both', not fwd.alive and not enc.alive)

s = streamer({ klv = true, mediamtx = { host = 'video.example.com', path = 'lease1' } })
first = #procs + 1
s:tick(1, 'A-10C_2')
procs[first].alive = false      -- the server is away
s:tick(3, 'A-10C_2')
check('lease: the second one stopping ends the stream', not s:running() and not procs[first + 1].alive)
s:tick(30, 'A-10C_2')
check('lease: and both start again', s:running() and #procs == first + 3)
procs[#procs].alive = false     -- the encoder
s:tick(60, 'A-10C_2')
check('lease: the encoder stopping ends the second too', not procs[#procs - 1].alive)
s:stop('test')
local old = { proc_start = native.proc_start, proc_alive = native.proc_alive, proc_stop = native.proc_stop }
s = streamer({ klv = true }, old)
s:tick(1, 'A-10C_2')
check('older DLL: streams without it', s:running() and procs[#procs].cmd:find('239.255.17.40', 1, true) and not s:klv_due(2))

-- ---------------------------------------------------------------- the TGP tab button
do
    local disk, n0 = {}, #stops
    local dirs = { klv_file = 'K.txt', klv_read = function(p) return disk[p] end,
                   klv_write = function(p, v) disk[p] = v; return true end }
    local function make(user, nat)
        user.autostart, user.enabled, user.log_path = true, true, 'L.log'
        user.region, user.monitor, user.encoder = { x = 0, y = 0, w = 600, h = 600 }, 0, 'libx264'
        return TV.new(user, nat or native, log, dirs)
    end
    local b = make({})
    b:tick(200, 'A-10C_2', 'Hog')
    local st = b:status(200, 'A-10C_2', 'Hog')
    check('button: off by default', st.klv.on == false and st.klv.why == nil)
    local relaysBefore = #relays
    check('button: on', b:set_klv(true) == true and disk['K.txt'] == 'on\n')
    check('button: a running stream is restarted', b.on and b.id == nil)
    for t = 201, 215 do b:tick(t, 'A-10C_2', 'Hog') end
    st = b:status(215, 'A-10C_2', 'Hog')
    check('button: the restarted stream has the relay', b.id ~= nil and #relays == relaysBefore + 1 and st.klv.on and st.klv.why == nil,
        tostring(b.id) .. ' ' .. #relays)
    check('button: kept for the next DCS start', make({}).o.klv == true)
    check('button: comes before the settings file', make({ klv = false }).o.klv == true)
    b:set_klv(false)
    check('button: off stops the relay', disk['K.txt'] == 'off\n' and #stops > n0 and make({ klv = true }).o.klv == false)
    local r = make({ url = 'rtsp://video.example.com:8554/x' })
    r:set_klv(true)
    st = r:status(300, 'A-10C_2', 'Hog')
    check('button: says why an rtsp stream has none', st.klv.why and st.klv.why:find('udp:// or srt://', 1, true))
    local old = make({}, { proc_start = native.proc_start, proc_alive = native.proc_alive, proc_stop = native.proc_stop })
    st = old:status(300, 'A-10C_2', 'Hog')
    check('button: says why an old DLL has none', st.klv.why and st.klv.why:find('too old', 1, true))
    local U2 = require('armatak_dl_ui')
    local body = select(3, U2.tgp_lines(st))
    check('tab text: not sent', body:find('KLV marker: on, but not sent: ', 1, true), body)
    check('tab text: on', select(3, U2.tgp_lines({ klv = { on = true } })):find('look point goes with the video', 1, true))
    check('tab text: off says nothing', not select(3, U2.tgp_lines({ klv = { on = false } })):find('KLV', 1, true))
    local q = TV.new({}, native, log, { klv_file = 'K.txt', klv_read = dirs.klv_read, klv_write = function() return false end })
    local ok, why = q:set_klv(true)
    check('button: says when it cannot save', ok == true and why:find('could not be saved', 1, true))
end

print(string.format('klv: %d passed, %d failed', passed, failed))
if failed > 0 then os.exit(1) end
