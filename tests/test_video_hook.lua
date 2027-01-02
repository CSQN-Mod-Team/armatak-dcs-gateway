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
local dcsLog = {}       -- dcs.log
package.preload['log'] = function()
    return { INFO = 1, ERROR = 2, WARNING = 3, write = function(...) dcsLog[#dcsLog + 1] = tostring(select('#', ...) > 0 and select(-1, ...)) end }
end

local native = { out = {}, procs = {}, logs = {}, tak = { starts = 0, stops = 0 } }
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
        klv_start = function() return true end, klv_set = function() return true end, klv_stop = function() return true end,
        display_outputs = function() return { { idx = 0, x = 0, y = 0, w = 1920, h = 1080 } } end,
        tak_start = function(h, p) native.tak.starts = native.tak.starts + 1; native.tak.server = h .. ':' .. p; return true end,
        tak_send = function(x) native.tak[#native.tak + 1] = x; return true end,
        tak_state = function() return 'open', '' end,
        tak_stop = function() native.tak.stops = native.tak.stops + 1 end,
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
    setUserCallbacks = function(t) callbacks = t end,
}
net = { get_my_player_id = function() return 1 end, get_player_info = function() return 'Rob' end }
Export = {
    LoGetSelfData = function() return { LatLongAlt = { Lat = 42.1, Long = 42.5, Alt = 1000 }, Heading = 0.5, UnitName = 'Hog11' } end,
    LoGetVectorVelocity = function() return { x = 100, y = 0, z = 0 } end,
    LoCoordinatesToGeoCoordinates = function() return { latitude = 42.2, longitude = 42.6 } end,
}
-- a fixed capture region, so that no monitor setup file is needed
local realOpen = io.open
io.open = function(path, mode)
    if type(path) == 'string' and path:find('ArmaTAK-TGP-cloudtak.lua', 1, true) then
        if not native.cloudtak then return nil end
        return { read = function() return native.cloudtak end, close = function() end }
    end
    -- a TAK Server is set up, with its certificate files
    if type(path) == 'string' and path:find('ArmaTAK-TAK', 1, true) then
        if path:find('password.txt', 1, true) then return nil end
        local src = "tak_server = { host = 'tak.example.com' }"
        return { read = function() return src end, close = function() end }
    end
    if type(path) == 'string' and path:find('ArmaTAK-SADL.lua', 1, true) then
        if native.sadl then return { read = function() return native.sadl end, close = function() end } end
        local src = "tgp_video = { region = { x = 0, y = 0, w = 600, h = 600 }, monitor = 0, ffmpeg = 'ffmpeg.exe', encoder = 'libx264' }"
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
check('TAK Server gets the jet with its video', native.tak.starts == 1 and #native.tak >= 2
    and native.tak[#native.tak]:find('__video', 1, true) and native.tak.server == 'tak.example.com:8089', #native.tak)
find('STOP STREAM').click()
run(1)
check('TAK Server connection closed at STOP', native.tak.stops == 1, native.tak.stops)
local sent, takSent = #native.out, #native.tak
run(5)
check('nothing sent after STOP', #native.out == sent and #native.tak == takSent)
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

-- a CloudTAK login handed out as its own file: START asks CloudTAK for a lease
native.cloudtak = "cloudtak = { url = 'https://map.example.com', token = 'etl.not-a-token' }"
local before = #native.logs
widgets, hotkeys = {}, {}
dofile(root .. '/lua/armatak_video_hook.lua')
callbacks.onSimulationStart()
run(3)
hotkeys['Ctrl+Shift+D']()
run(1)
find('START STREAM').click()
run(3)
local leased, leaked = false, false
for i = before + 1, #native.logs do
    if native.logs[i]:find('video: lease', 1, true) then leased = true end
    if native.logs[i]:find('etl.not-a-token', 1, true) then leaked = true end
end
check('the cloudtak file is used', leased)
check('the token is not logged', not leaked)
callbacks.onSimulationStop()

-- the same login to publish and to watch, typed into both addresses: the TAK
-- Server gets the link without it
native.cloudtak = nil
native.sadl = "tgp_video = { region = { x = 0, y = 0, w = 600, h = 600 }, monitor = 0, ffmpeg = 'ffmpeg.exe', encoder = 'libx264', "
    .. "url = 'rtsp://pub:s3cretpub@media.example.com:8554/jet', advertise_url = 'rtsp://pub:s3cretpub@media.example.com:8554/jet' }"
widgets, hotkeys = {}, {}
dofile(root .. '/lua/armatak_video_hook.lua')
callbacks.onSimulationStart()
run(3)
hotkeys['Ctrl+Shift+D']()
run(1)
local first = #native.tak + 1
find('START STREAM').click()
run(4)
local told, secret = false, false
for i = first, #native.tak do
    if native.tak[i]:find('__video', 1, true) then told = true end
    if native.tak[i]:find('s3cretpub', 1, true) then secret = true end
end
check('TAK Server: the video link without the publishing password', told and not secret, #native.tak - first + 1)
find('STOP STREAM').click()
run(1)
callbacks.onSimulationStop()

-- a mistake in the settings file: its line, which may hold a token, is not logged
native.sadl = "tgp_video = { cloudtak = { token = 'etl.in-the-settings }"
before = #dcsLog
widgets, hotkeys = {}, {}
dofile(root .. '/lua/armatak_video_hook.lua')
local said, quoted = false, false
for i = before + 1, #dcsLog do
    if dcsLog[i]:find('config not loaded', 1, true) then said = true end
    if dcsLog[i]:find('etl.in-the-settings', 1, true) then quoted = true end
end
check('a settings mistake is said without quoting it', said and not quoted)

print(string.format('%d passed, %d failed', passed, failed))
os.exit(failed == 0 and 0 or 1)
