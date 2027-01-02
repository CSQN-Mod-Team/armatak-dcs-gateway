-- DCS Video Downlink: lua\armatak_video_hook.lua with mocked DCS, widgets and a
-- native module that has only what the video-only DLL has. Any other call fails.
-- usage: lua_host.exe tests\test_video_hook.lua <repo-dir>
local root = arg[1] or '.'
package.path = root .. '/lua/?.lua;' .. root .. '\\lua\\?.lua;' .. package.path

local passed, failed = 0, 0
local function check(name, cond, detail)
    if cond then passed = passed + 1
    else failed = failed + 1; print('FAIL ' .. name .. (detail ~= nil and (': ' .. tostring(detail)) or '')) end
end

-- widgets: every method works; text and visibility are remembered
local widgets, hotkeys = {}, {}
local function widget(kind, text)
    local w = { kind = kind, text = text, visible = true }
    function w.new(...) local t = widget(kind, ...); widgets[#widgets + 1] = t; return t end
    return setmetatable(w, { __index = function(_, k)
        if k == 'setText' then return function(s, v) s.text = v end end
        if k == 'getText' then return function(s) return type(s.text) == 'string' and s.text or '' end end
        if k == 'setVisible' then return function(s, v) s.visible = v end end
        if k == 'addHotKeyCallback' then return function(_, key, fn) hotkeys[key] = fn end end
        if k == 'addChangeCallback' then return function(s, fn) s.click = fn end end
        if k == 'addKeyDownCallback' then return function(s, fn) s.key = fn end end
        return function() end
    end })
end
for _, n in ipairs({ 'Window', 'Panel', 'Static', 'EditBox', 'Button' }) do
    package.preload[n] = function() return widget(n) end
end
package.preload['Skin'] = function() return setmetatable({}, { __index = function() return function() return {} end end }) end
package.preload['lfs'] = function()
    return { writedir = function() return root .. '/tests/no_writedir/' end, currentdir = function() return '' end,
             attributes = function() return nil end, dir = function() return function() return nil end end }
end
package.preload['log'] = function() return { INFO = 1, ERROR = 2, WARNING = 3, write = function() end } end

local native = { out = {}, procs = {}, logs = {}, theatre = 'Caucasus' }
package.preload['armatak_sadl'] = function()
    local t = {
        open_log = function() return true end,
        log = function(s) native.logs[#native.logs + 1] = s end,
        version = function() return 'video_downlink mock' end,
        now_us = function() return 0 end,
        send_to = function(h, p, d) native.out[#native.out + 1] = { host = h, port = p, data = d }; return 1 end,
        spi = function() return { x = 1000, y = 10, z = 2000, source_device = 11 } end,
        proc_start = function(cmd) native.procs[#native.procs + 1] = cmd; return #native.procs, 4000 end,
        proc_alive = function(id) return not (native.ended or {})[id] end,
        proc_stop = function() return true end,
        proc_quit = function(id) native.ended = native.ended or {}; native.ended[id] = true; return true, true end,
        klv_start = function() return 1, 50123, 17400 end, klv_set = function(_, b) native.klv = b; return true end,
        utc_us = function() return 1798405201500000 end, uuid = function() return string.rep('\17', 16) end, klv_stop = function() return true end,
        display_outputs = function() return { { idx = 0, x = 0, y = 0, w = 1920, h = 1080 } } end,
    }
    return setmetatable(t, { __index = function(_, k) error('not in the video DLL: ' .. tostring(k)) end })
end

local clock, callbacks = 0, nil
DCS = {
    getRealTime = function() return clock end,
    getPlayerUnit = function() return '16777472' end,
    getUnitProperty = function(_, p) if p == 3 then return 'Hog11' end return 'Hog 1-1' end,
    UNIT_NAME = 3, UNIT_CALLSIGN = 4,
    getUnitType = function() return 'A-10C_2' end,
    getCurrentMission = function() return { mission = { theatre = native.theatre } } end,
    setUserCallbacks = function(t) callbacks = t end,
}
net = { get_my_player_id = function() return 1 end, get_player_info = function() return 'Rob' end }
Export = {
    LoGetSelfData = function() return { LatLongAlt = { Lat = 42.1, Long = 42.5, Alt = 1000 }, Heading = 0.5, Pitch = -0.1, Bank = -0.5, UnitName = 'Hog11' } end,
    LoGetVectorVelocity = function() return { x = 100, y = 0, z = 0 } end,
    LoCoordinatesToGeoCoordinates = function() return { latitude = 42.2, longitude = 42.6 } end,
}
-- a fixed capture region, so that no monitor setup file is needed
local realOpen = io.open
io.open = function(path, mode)
    if type(path) == 'string' and path:find('ArmaTAK-SADL.lua', 1, true) then
        local src = "tgp_video = { klv_security = { classification = 'UNCLASSIFIED', classifying_country = 'NATO', object_countries = 'map' }, region = { x = 0, y = 0, w = 600, h = 600 }, monitor = 0, ffmpeg = 'ffmpeg.exe', encoder = 'libx264' }"
        return { read = function() return src end, close = function() end }
    end
    if type(path) == 'string' and path:find('no_writedir', 1, true) then return nil end
    return realOpen(path, mode)
end
loadstring = loadstring or load

dofile(root .. '/lua/armatak_video_hook.lua')
check('callbacks set', callbacks and callbacks.onSimulationFrame)
check('no chat callback', callbacks and callbacks.onChatMessage == nil)

local function run(seconds)
    for _ = 1, seconds * 10 do clock = clock + 0.1; callbacks.onSimulationFrame() end
end
callbacks.onSimulationStart()
run(3)
check('hotkey', hotkeys['Ctrl+Shift+D'] ~= nil)
check('nothing sent before START', #native.out == 0 and #native.procs == 0, #native.out)

local function find(text)
    for _, w in ipairs(widgets) do if w.text == text then return w end end
end
check('TGP button', find('START STREAM'))
for _, tab in ipairs({ 'DATALINK', 'MANUAL', 'HELP' }) do
    local b = find(tab)
    check('no ' .. tab .. ' tab', b == nil or b.visible == false)
end
hotkeys['Ctrl+Shift+D']()
run(1)
find('START STREAM').click()
run(3)
check('ffmpeg started', #native.procs >= 1)
check('position sent while streaming', #native.out >= 2, #native.out)
local last = native.out[#native.out]
check('to SA multicast', last and last.host == '239.2.3.1' and last.port == 6969)
check('video link on it', last and last.data:find('__video', 1, true))
check('pod line of sight', last and last.data:find('<sensor', 1, true))
local spiEvents = 0
for _, o in ipairs(native.out) do if o.data:find('b-m-p-s-p-i', 1, true) then spiEvents = spiEvents + 1 end end
check('no SPI marker of its own', spiEvents == 0)
-- the course in the PPLI is from true north, through both export routes
local function course() local d = native.out[#native.out].data; return d:match('<track course="([%d%.]+)"') end
check('no map north: the old course', course() == '0.0', course())
local direct = Export
local function leaned(x, z)   -- the jet, and 1 km along a map north 5 degrees east
    if z ~= 200 then return { latitude = 42.2, longitude = 42.6 } end
    local d = x == 1100 and 0.008993216 or 0
    return { latitude = 42.1 + d * math.cos(math.rad(5)),
             longitude = 42.5 + d * math.sin(math.rad(5)) / math.cos(math.rad(42.1)) }
end
local function placed() local s = direct.LoGetSelfData(); s.Position = { x = 100, y = 1000, z = 200 }; return s end
Export = { LoGetSelfData = placed, LoGetVectorVelocity = direct.LoGetVectorVelocity, LoCoordinatesToGeoCoordinates = leaned }
run(2)
check('true course on the PPLI', course() == '5.0', course())
local function state(conv)
    Export = nil
    net.dostring_in = function(_, code)
        local f = loadstring(code)
        setfenv(f, setmetatable({ LoGetSelfData = placed, LoGetVectorVelocity = direct.LoGetVectorVelocity,
                                  LoCoordinatesToGeoCoordinates = conv }, { __index = _G }))
        return f()
    end
end
state(leaned)
run(2)
check('true course through the export state', course() == '5.0', course())
state(function() error('no conversion') end)
run(3)
check('a failed conversion: the old course', course() == '0.0', course())
local said = 0
for i = 1, #native.logs do if native.logs[i]:find('map north', 1, true) then said = said + 1 end end
check('a missing map north is logged once in the whole run', said == 1, said)
Export = direct
find('STOP STREAM').click()
run(1)
local sent = #native.out
run(5)
check('nothing sent after STOP', #native.out == sent)
-- a pasted address: Enter saves it, START STREAM saves it first
local boxes = {}
for _, w in ipairs(widgets) do if w.kind == 'EditBox' and rawget(w, 'key') then boxes[#boxes + 1] = w end end
check('Enter on both boxes', #boxes == 2, #boxes)
local addr = boxes[1]
local function saved()
    for _, s in ipairs(native.logs) do if s:find('stream address set (pilot)', 1, true) then return true end end
    return false
end
addr:setText('rtsp://map.example.com/a b')
local started = #native.procs
find('START STREAM').click()
run(3)
check('bad address: no start', find('START STREAM') and #native.procs == started and not saved())
addr.key(addr, 'x')
check('other keys do nothing', addr:getText() ~= '' and not saved())
addr:setText('rtsp://map.example.com/abc')
addr.key(addr, 'return')
check('Enter saves', saved() and addr:getText() == '')
addr:setText('rtsp://map.example.com/def')
find('START STREAM').click()
run(3)
check('START saves first', addr:getText() == '' and (native.procs[#native.procs] or ''):find('publish:def', 1, true),
      native.procs[#native.procs])
find('STOP STREAM').click()
run(1)
callbacks.onSimulationStop()
for _, s in ipairs(native.logs) do if s:find('error', 1, true) then check('no errors logged', false, s) end end

-- the KLV carries the DLL's clock, with its fraction of a second
find('KLV MARKER: OFF').click()
if find('START STREAM') then find('START STREAM').click() end
run(8)
local stamp = '\2\8'
for i = 7, 0, -1 do stamp = stamp .. string.char(math.floor(1798405201500000 / 256 ^ i) % 256) end
check('KLV time to the fraction of a second', native.klv and native.klv:find(stamp, 1, true), native.klv and #native.klv)

-- the marking names the country of the mission's map, read again for each mission
check('map country in the marking', native.klv and native.klv:find('\0G\0E\0;\0R\0U', 1, true))
callbacks.onSimulationStop()
native.theatre = 'Nevada'
callbacks.onSimulationStart()
run(8)
if find('START STREAM') then find('START STREAM').click() end
run(8)
check('map country of the next mission', native.klv and native.klv:find('\13\4\0U\0S', 1, true))

-- items 90 and 91: nose down and left wing down, read through either export route
local function item4(tag, deg)
    local v = math.floor(math.abs(deg) / 90 * 2147483647 + 0.5)
    if deg < 0 then v = 4294967296 - v end
    local s = string.char(tag, 4)
    for i = 3, 0, -1 do s = s .. string.char(math.floor(v / 256 ^ i) % 256) end
    return s
end
local function attitude()
    return native.klv and native.klv:find(item4(90, math.deg(-0.1)), 1, true) and native.klv:find(item4(91, math.deg(-0.5)), 1, true)
end
Export = { LoGetSelfData = placed, LoGetVectorVelocity = direct.LoGetVectorVelocity, LoCoordinatesToGeoCoordinates = leaned }
if find('START STREAM') then find('START STREAM').click() end
native.klv = nil
run(8)
check('pitch and roll in the KLV', attitude())
local function heading()
    local k = native.klv
    local i = k and k:find('\5\2', 1, true)
    return i and (k:byte(i + 2) * 256 + k:byte(i + 3)) / 65535 * 360
end
local function trueHeading() local h = heading(); return h and math.abs(h - math.deg(0.5) - 5) < 0.05 end
check('true heading in the KLV', trueHeading(), heading())
local selfData = placed
local convert = leaned
Export = nil
net.dostring_in = function(_, code)
    local env = setmetatable({ LoGetSelfData = function() return selfData() end, LoGetVectorVelocity = direct.LoGetVectorVelocity,
        LoCoordinatesToGeoCoordinates = function(x, z) return convert(x, z) end }, { __index = _G })
    local f = loadstring(code)
    setfenv(f, env)
    return f()
end
native.klv = nil
run(3)
check('pitch and roll through the export state', attitude())
check('true heading through the export state', trueHeading(), heading())
convert = function() error('no conversion') end
native.klv = nil
run(3)
check('a failed conversion: the packet goes, with no heading', native.klv and attitude() and not heading(), heading())
convert = leaned
selfData = function() local s = placed(); s.Pitch, s.Bank = nil, nil; return s end
native.klv = nil
run(3)
check('no attitude: still a position, no items 90 and 91', native.klv and not native.klv:find('\90\4', 1, true)
    and not native.klv:find('\91\4', 1, true))
Export = direct

print(string.format('%d passed, %d failed', passed, failed))
os.exit(failed == 0 and 0 or 1)
