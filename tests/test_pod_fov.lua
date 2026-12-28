-- The pod's live field of view (armatak_pod_fov.lua): made-up pages in the
-- form list_indication gives, then the streamer and the KLV with them.
--   lua tests/test_pod_fov.lua .
local root = (arg and arg[1]) or '.'
package.path = root .. '/lua/?.lua;' .. package.path
local FOV = require('armatak_pod_fov')
local TV = require('armatak_tgp_video')

local fails = 0
local function check(name, ok, got)
    if not ok then fails = fails + 1 end
    print((ok and 'ok   ' or 'FAIL ') .. name .. ((not ok and got ~= nil) and (' -> ' .. tostring(got)) or ''))
end

-- { name, value } pairs -> a page; a value with '|' takes several lines
local function page(...)
    local t = {}
    for _, e in ipairs({ ... }) do
        t[#t + 1] = '-----------------------------------------\n' .. e[1] .. '\n' .. e[2]:gsub('|', '\n') .. '\n'
    end
    return table.concat(t)
end

local function is(unit, text, want, name)
    local h, v = FOV.fov(unit, text)
    local ok = (want == nil and h == nil and v == nil) or (want ~= nil and h ~= nil and math.abs(h - want) < 0.005 and v == h)
    check(name, ok, h)
end

check('right display ids', FOV.indication_id('A-10C_2') == 2 and FOV.indication_id('FA-18C_hornet') == 3
    and FOV.indication_id('F-16C_50') == 5)
check('no id where nothing can be read', FOV.indication_id('AH-64D_BLK_II') == nil and FOV.indication_id('OH58D') == nil
    and FOV.indication_id(nil) == nil)

-- A-10C Litening
local function a10(sensor, view, zoom)
    return page({ 'TGP_video_mode0', sensor }, { 'TGP_zoom_level', ' ' .. zoom }, { 'TGP_FOV', view })
end
is('A-10C_2', a10('CCD', 'WIDE', '0Z'), 3.5, 'A-10C TV wide')
is('A-10C_2', a10('WHOT', 'WIDE', '0Z'), 4.0, 'A-10C FLIR wide')
is('A-10C', a10('BHOT', 'NARO', '0Z'), 1.0, 'A-10C FLIR narrow, black hot')
is('A-10C_2', a10('WHOT', 'WIDE', '9Z'), 0.4, 'A-10C top zoom')
is('A-10C_2', a10('CCD', 'NARO', '3Z'), 0.25, 'A-10C zoom divides by Z + 1')
is('A-10C_2', page({ 'tgp_stby', 'STBY' }), nil, 'A-10C standby page')
is('A-10C_2', page({ 'TGP_FOV', 'WIDE' }, { 'TGP_video_mode0', 'CCD' }), nil, 'no zoom, no angle')
is('A-10C_2', (a10('CCD', 'WIDE', '0Z'):gsub('\n', '\r\n')), 3.5, 'CRLF page')

-- Hornet Litening: one letter a line, generated names
local function hlit(sensor, view, zoom)
    return 'children are {\n' .. page({ '_1__id:1', sensor }, { '_1__id:6', view }, { 'MPD_FLIR_ZoomValue', zoom }) .. '}\n'
end
is('FA-18C_hornet', hlit('F|L|I|R', 'WIDE', 'Z0'), 4.4, 'Hornet FLIR wide')
is('FA-18C_hornet', hlit('C|C|D', 'NAR', 'Z0'), 1.0, 'Hornet TV narrow')
is('FA-18C_hornet', hlit('F|L|I|R', 'WIDE', 'Z9'), 4.4 / 3.43, 'Hornet FLIR zoom')
is('FA-18C_hornet', hlit('C|C|D', 'WIDE', 'Z9'), 3.5 / 3.52, 'Hornet TV zoom')

-- ATFLIR
local function atflir(view, zoom)
    return page({ '_1__id:18', view }, { '_1__id:19', 'I|R' }, { 'MPD_AFLIR_ZoomValue_Z', zoom })
end
is('FA-18C_hornet', atflir('WFOV', 'Z1.0'), 6.0, 'ATFLIR wide')
is('FA-18C_hornet', atflir('MFOV', 'Z2.0'), 1.5, 'ATFLIR medium, zoomed')
is('FA-18C_hornet', atflir('NAR', 'Z1.0'), 0.7, 'ATFLIR narrow')
is('FA-18C_hornet', atflir('WFOV', 'Z2.0'), nil, 'ATFLIR step that does not exist')

-- Viper Litening
local function vlit(sensor, view, zoom)
    return page({ 'TGP_ZoomLevel', zoom }, { 'WHOT: _id:19. Text', sensor }, { 'WHOT: _id:20. Text', sensor },
        { 'WIDE: _id:7. Text', view }, { 'WIDE: _id:8. Text', view })
end
is('F-16C_50', vlit('WHOT', 'WIDE', '0Z'), 4.0, 'Viper Litening FLIR wide')
is('F-16C_50', vlit('TV', 'WIDE', '1Z'), 1.75, 'Viper Litening TV')
is('F-16C_50', vlit('TV', 'NARO', '0Z'), 1.0, 'Viper Litening TV narrow (as the A-10C)')

-- Sniper
local function sniper(sensor, view, zoom, xr)
    return page({ 'ATP_ZoomLevel', zoom }, { 'TV: _id:25. Text', sensor }, { 'WIDE: _id:13. Text', view },
        { 'ATP_XR_Processing_Label', xr or '' })
end
is('F-16C_50', sniper('WHOT', 'WIDE', '1.0X'), 4.5, 'Sniper wide')
is('F-16C_50', sniper('BHOT', 'NARO', '4.0X'), 1.25 / 4, 'Sniper zoom divides by X')
is('F-16C_50', sniper('WHOT', 'WIDE', '1.0X', 'W-XR'), 1.5, 'Sniper W-XR')
is('F-16C_50', sniper('WHOT', 'NARO', '1.0X', 'N-XR'), 0.42, 'Sniper N-XR')
is('F-16C_50', sniper('TV', 'TV', '1.0X'), 4.5, 'Sniper TV: the view label reads TV too')
is('F-16C_50', sniper('TV', 'TV', '2.0X'), 2.25, 'Sniper TV zoom')
is('F-16C_50', sniper('TV', 'TV', '1.0X', 'TVXR'), 0.21, 'Sniper TV with XR')
is('F-16C_50', sniper('TV', 'TV', '2.0X', 'TVXR'), nil, 'XR with a zoom that was never measured')
is('F-16C_50', sniper('WHOT', 'WIDE', '1.0X', 'N-XR'), nil, 'XR label that does not fit the view')
is('F-16C_50', sniper('WHOT', 'TV', '1.0X'), nil, 'FLIR and TV at once')

is('F-16C_50', page({ 'a', 'WIDE' }, { 'b', 'NARO' }, { 'TGP_ZoomLevel', '0Z' }, { 'c', 'TV' }), nil, 'two labels that disagree')
is('F-16C_50', '', nil, 'empty page')
is('F-16C_50', nil, nil, 'no page')
is('AH-64D_BLK_II', a10('CCD', 'WIDE', '0Z'), nil, 'the Apache is not read from a page alone')

-- ------------------------------------------- the Apache's TADS (front seat)
local cockpit = { a492 = 0, a493 = 0, seat = 1, sensor = 'FLIR', sight = ' TADS ' }
local calls = { args = 0, seat = 0 }
local export = { dostring_in = function(_, code)
    if cockpit.refused then return 'not allowed', false end
    if code:find('list_cockpit_params', 1, true) then
        calls.seat = calls.seat + 1
        return cockpit.seat and tostring(cockpit.seat) or '', true
    end
    calls.args = calls.args + 1
    return cockpit.a492 .. ' ' .. cockpit.a493, true
end }
local function tads()
    return page({ 'SelectedSensor_back', cockpit.sensor }, { 'SelectedSensor', cockpit.sensor }, { 'SightSelectStatus', cockpit.sight })
end
local applogs = {}
local ap = FOV.apache(export, function(id) return id == 20 and tads() or '' end, function(x) applogs[#applogs + 1] = x end)
local clock = 0
-- the switch held for one frame, then let go; long enough after for a seat check
local function press(a492, a493)
    cockpit.a492, cockpit.a493 = a492, a493
    clock = clock + 1; ap:frame(clock)
    cockpit.a492, cockpit.a493 = 0, 0
    clock = clock + 0.02; ap:frame(clock)
end
local function later() clock = clock + 1; ap:frame(clock) end
local function angle(want, name)
    local h, v = ap:fov()
    check(name, (want == nil and h == nil) or (want ~= nil and h ~= nil and math.abs(h - want) < 0.005
        and math.abs(v - want * 0.87) < 0.005), h)
end
later()
angle(nil, 'Apache: no angle before the first press')
press(0, 1); angle(34, 'Apache FLIR wide, remembered after the switch springs back')
press(-1, 0); angle(6.8, 'Apache FLIR medium')
press(0, -1); angle(2.1, 'Apache FLIR narrow')
press(1, 0); angle(1.0, 'Apache FLIR zoom')
cockpit.sensor = 'TV'; angle(0.31, 'Apache TV zoom')
press(0, 1); angle(2.7, 'Apache TV wide')
press(-1, 0); angle(2.7, 'Apache TV medium is the same picture')
press(0, -1); angle(0.62, 'Apache TV narrow')
cockpit.sensor = '1FLIR'; angle(nil, 'Apache: a sensor that was never seen')
cockpit.sensor, cockpit.sight = 'FLIR', ' HMD '; angle(nil, 'Apache: another sight than TADS')
cockpit.sight = ' TADS '
cockpit.seat = 0; later(); angle(nil, 'Apache back seat: no angle')
press(0, 1); angle(nil, 'Apache back seat: a press is not taken')
cockpit.seat = 1; later(); angle(nil, 'Apache back in front: unknown until the next press')
press(0, 1); angle(34, '... and known again after it')
cockpit.seat = nil; later(); angle(nil, 'Apache: a seat that cannot be read')
cockpit.seat = 1; later(); press(0, 1); ap:forget(); angle(nil, 'Apache: forgotten with the aircraft')
local n = calls.seat
for i = 1, 30 do clock = clock + 0.01; ap:frame(clock) end
check('Apache: the seat is not asked every frame', calls.seat - n <= 1 and calls.args > 30, calls.seat - n)
cockpit.refused = true; later(); later()
check('Apache: a refused export state gives nothing, and one log line', ap:fov() == nil and #applogs == 1, #applogs)
cockpit.refused = false

-- ------------------------------------------- where the page's text comes from
local logs, asked = {}, nil
local function log(x) logs[#logs + 1] = x end
local net = { dostring_in = function(state, code) asked = { state, code }; return 'from export state', true end }
local get = FOV.reader(nil, net, log)
check('read through the export state', get(3) == 'from export state' and asked[1] == 'export'
    and asked[2]:find('list_indication, 3', 1, true))
get(3)
check('how it is read is logged once', #logs == 1 and logs[1]:find('net.dostring_in', 1, true), #logs)
check('the hook\'s own list_indication first', FOV.reader({ list_indication = function() return 'direct' end }, net, log)(5) == 'direct')
check('... unless it gives nothing', FOV.reader({ list_indication = function() return '' end }, net, log)(5) == 'from export state')
logs = {}
get = FOV.reader(nil, { dostring_in = function() return 'not allowed', false end }, log)
check('refused: no text, one log line', get(2) == nil and get(2) == nil and #logs == 1 and logs[1]:find('not allowed', 1, true), #logs)

-- the seat code, run as the export state would
local function seatOf(params)
    local env = setmetatable({ list_cockpit_params = function() return params end }, { __index = _G })
    return setfenv(assert(loadstring(FOV.SEAT_CODE)), env)()
end
check('SEAT out of the cockpit params', seatOf('X:1\nSEAT:1.000000\nY:2') == '1.000000' and seatOf('SEAT:"0.000000"') == '0.000000')
check('another name ending in SEAT is not it', seatOf('PLT_SEAT:1') == '')

-- ------------------------------------------- the streamer: CoT cone and KLV
local sets = {}
local native = {
    proc_start = function() return 1, 4001 end,
    proc_alive = function() return true end,
    proc_stop = function() return true end,
    klv_start = function() return 1, 50123, 50456 end,
    klv_set = function(_, b) sets[#sets + 1] = b; return true end,
    klv_stop = function() return true end,
}
local reads, shown = 0, nil
local dirs = { indication = function(id) reads = reads + 1; if shown == 'error' then error('no export') end return shown end }
local function streamer(unit)
    local s = TV.new({ enabled = true, autostart = true, klv = true, log_path = 'L.log', region = { x = 0, y = 0, w = 600, h = 600 },
                       monitor = 0, encoder = 'libx264' }, native, function() end, dirs)
    s:tick(1, unit)
    return s
end
-- tag -> value of a KLV packet (one-byte tags and lengths are enough here)
local function read(p)
    local i, tags = 17, {}
    local n = p:byte(i)
    i = i + 1 + (n >= 128 and n - 128 or 0)
    while i <= #p do
        local tag = p:byte(i)
        if tag >= 128 then tag = (tag - 128) * 128 + p:byte(i + 1); i = i + 1 end
        local len = p:byte(i + 1)
        tags[tag] = p:sub(i + 2, i + 1 + len)
        i = i + 2 + len
    end
    return tags
end
local function deg(v) return (v:byte(1) * 256 + v:byte(2)) / 65535 * 180 end

local pos = { unit = 'Hog11', lat = 42.0, lon = 41.0, alt_m = 4000, heading_deg = 90 }
local spi = { lat = 42.05, lon = 41.0, alt_m = 100, source = 'TGP' }

shown = a10('WHOT', 'WIDE', '1Z')
local s = streamer('A-10C_2')
check('cone has the live angle', s:detail(pos, spi):find('fov="2.00" vfov="2.00"', 1, true), s:detail(pos, spi))
s:klv_update(1, pos, spi, 1)
local t = read(sets[#sets])
check('KLV field of view', t[16] and math.abs(deg(t[16]) - 2) < 0.01 and t[17] == t[16])
check('KLV target width with the look point', t[22] ~= nil)
s:klv_update(1.2, pos, nil, 1)
t = read(sets[#sets])
check('KLV field of view without a look point', t[16] ~= nil and t[22] == nil)
check('the page is not read on every packet', reads == 1, reads)
shown = a10('WHOT', 'NARO', '1Z')
s:tick(2, 'A-10C_2')
check('a zoom change shows', s:detail(pos, spi):find('fov="0.50"', 1, true), s:detail(pos, spi))

shown = 'error'
s:tick(3, 'A-10C_2')
check('a page that cannot be read: sensor_fov on the map', s:detail(pos, spi):find('fov="4.00" vfov="4.00"', 1, true))
s:klv_update(3, pos, spi, 1)
t = read(sets[#sets])
check('... and nothing in the KLV', t[16] == nil and t[17] == nil and t[22] == nil)

-- the Apache through the streamer: every frame is watched, stream or not
cockpit.seat, cockpit.sensor = 1, 'FLIR'
dirs.apache = ap
s = streamer('AH-64D_BLK_II')
cockpit.a493 = 1; s:frame(100); cockpit.a493 = 0; s:frame(100.02)
s:tick(101, 'AH-64D_BLK_II')
s:klv_update(101, pos, spi, 1)
t = read(sets[#sets])
check('Apache: KLV field of view, the picture less tall than wide', t[16] and math.abs(deg(t[16]) - 34) < 0.01
    and math.abs(deg(t[17]) - 34 * 0.87) < 0.01)
s:tick(102, 'A-10C_2'); s:frame(102); s:tick(103, 'AH-64D_BLK_II')
s:klv_update(103, pos, spi, 1)
check('Apache: another aircraft in between forgets the view', read(sets[#sets])[16] == nil)

dirs.apache = nil
shown, reads = a10('WHOT', 'WIDE', '0Z'), 0
s = streamer('AH-64D_BLK_II')
s:klv_update(1, pos, spi, 1)
t = read(sets[#sets])
check('Apache: no KLV field of view, the page is not read', t[16] == nil and t[22] == nil and reads == 0)
check('Apache: cone as before', s:detail(pos, spi):find('fov="4.00"', 1, true))

print(fails == 0 and 'all ok' or (fails .. ' failed'))
os.exit(fails == 0 and 0 or 1)
