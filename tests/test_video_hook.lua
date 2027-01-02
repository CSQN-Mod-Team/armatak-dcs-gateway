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
        if k == 'setFocused' then return function(s, v) s.focused = v end end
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
local dcslog = {}
package.preload['log'] = function()
    return { INFO = 1, ERROR = 2, WARNING = 3, write = function(_, _, msg) dcslog[#dcslog + 1] = tostring(msg) end }
end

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
        rt_open = function(names, x0) native.rt = names; native.rt_x0 = x0; return true end, rt_close = function() return true end,
        rt_status = function() return 'ok', 'ccMFCD_Bake_SRC', 640, 640, 1 end,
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
    LoGetSelfData = function() return { LatLongAlt = { Lat = 42.1, Long = 42.5, Alt = 1000 }, Heading = 0.5, UnitName = 'Hog11' } end,
    LoGetVectorVelocity = function() return { x = 100, y = 0, z = 0 } end,
    LoCoordinatesToGeoCoordinates = function() return { latitude = 42.2, longitude = 42.6 } end,
}
-- a fixed capture region: such a setting means the screen is captured
local realOpen = io.open
local settings = "tgp_video = { klv_security = { classification = 'UNCLASSIFIED', classifying_country = 'NATO', object_countries = 'map' }, region = { x = 0, y = 0, w = 600, h = 600 }, monitor = 0, ffmpeg = 'ffmpeg.exe', encoder = 'libx264' }"
io.open = function(path, mode)
    if type(path) == 'string' and path:find('ArmaTAK-SADL.lua', 1, true) then
        local src = settings
        return { read = function() return src end, close = function() end }
    end
    if type(path) == 'string' and path:find('no_writedir', 1, true) then return nil end   -- nothing saved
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
check('a screen area in the settings is captured from the screen', (native.procs[1] or ''):find('ddagrab', 1, true)
      and not native.rt, native.procs[1])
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
-- a viewer login typed on its own is not saved: the window says so, and keeps it
local viewer = boxes[2]
local function shown(text)
    for _, w in ipairs(widgets) do if type(w.text) == 'string' and w.text:find(text, 1, true) then return w.text end end
end
viewer:setText('viewer:secret')
viewer.key(viewer, 'return')
check('a viewer login on its own is said not to be saved', shown('Viewer login not saved'))
check('and it stays in the box', viewer:getText() == 'viewer:secret', viewer:getText())
viewer:setText('')

-- closing the window takes the keys off its boxes: none may go on into a hidden one
boxes[1].focused, boxes[2].focused = true, true
hotkeys['Ctrl+Shift+D']()
check('a closed window holds no keys', boxes[1].focused == false and boxes[2].focused == false,
    tostring(boxes[1].focused) .. ' ' .. tostring(boxes[2].focused))
hotkeys['Ctrl+Shift+D']()
run(1)

-- The stream must stop when the pilot is no longer in the jet, although DCS
-- still names it: it would send whatever is on the screen in the menus.
do
    local function live()
        local n = 0
        for id = 1, #native.procs do
            if not (native.ended or {})[id] then n = n + 1 end
        end
        return n
    end
    local function started(since) return #native.procs - since end
    check('streaming in the mission', live() == 1, live())
    local sent = #native.procs
    callbacks.onSimulationStop()
    run(10)
    check('no stream after the mission ends', started(sent) == 0 and live() == 0, started(sent))
    callbacks.onSimulationStart()
    run(3)
    check('the same jet streams in the next mission without a new START', started(sent) == 1 and live() == 1, started(sent))

    -- multiplayer: spectators and the slot screen
    local info, me = net.get_player_info, { side = 2, slot = '16777472', name = 'Rob' }
    net.get_player_info = function(_, attr) return me[attr] end
    DCS.isMultiplayer = function() return true end
    run(3)
    check('in a slot on a server: still streaming', live() == 1, live())
    sent = #native.procs
    me.side, me.slot = 0, ''
    run(10)
    check('no stream for a spectator', started(sent) == 0 and live() == 0, started(sent))
    me.side, me.slot = 2, '16777472'
    run(3)
    check('back in the jet: streaming again', started(sent) == 1 and live() == 1, started(sent))

    -- the server restarts the mission or changes map: back to the slot screen
    sent = #native.procs
    callbacks.onSimulationStop()
    me.side, me.slot = 0, ''
    run(5)
    callbacks.onSimulationStart()
    run(10)
    check('server restart: no stream on the slot screen', started(sent) == 0 and live() == 0, started(sent))
    me.side, me.slot = 2, '16777472'
    run(3)
    check('server restart: streaming once in a jet', started(sent) == 1 and live() == 1, started(sent))
    net.get_player_info, DCS.isMultiplayer = info, nil
    hotkeys['Ctrl+Shift+D']()   -- a mission end hides the window: open it for STOP below
    run(1)
end

find('STOP STREAM').click()
run(1)
callbacks.onSimulationStop()

-- the other crew member of a two-seater, in slot '<unit>_2'
DCS.getPlayerUnit = function() return '16777472_2' end
DCS.getUnitType = function(id) assert(id == '16777472', id); return 'AH-64D_BLK_II' end
callbacks.onSimulationStart()
native.out = {}
hotkeys['Ctrl+Shift+D']()
run(1)
find('START STREAM').click()
run(3)
check('second seat streams', find('STOP STREAM') and #native.out >= 1)
local crewMsg = (native.out[#native.out] or {}).data or ''
check('as its own contact', crewMsg:find('uid="DCS-Hog11.s2"', 1, true) and crewMsg:find('CPG', 1, true), crewMsg)
find('STOP STREAM').click()
run(1)
callbacks.onSimulationStop()
for _, s in ipairs(native.logs) do if s:find('error', 1, true) then check('no errors logged', false, s) end end

-- the KLV carries the DLL's clock, with its fraction of a second
callbacks.onSimulationStart()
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

-- no player unit (the cockpit still loading, or after a death): the slot
-- '<unit>_2' alone counts only while this PC's export has an aircraft
callbacks.onSimulationStop()
DCS.getPlayerUnit = function() return '' end
net.get_player_info = function(_, what) if what == 'slot' then return '16777472_2' end return 'Rob' end
Export = { LoGetSelfData = function() return nil end, LoGetVectorVelocity = direct.LoGetVectorVelocity }
local procs = #native.procs
callbacks.onSimulationStart()
hotkeys['Ctrl+Shift+D']()                  -- the window shows whether the stream is on
if find('START STREAM') then find('START STREAM').click() end
run(5)
check('second seat, no jet yet: no stream', #native.procs == procs and find('STOP STREAM'), #native.procs - procs)
Export = { LoGetSelfData = function() local s = direct.LoGetSelfData(); s.Name = 'AH-64D_BLK_II'; return s end,
           LoGetVectorVelocity = direct.LoGetVectorVelocity }
run(3)
check('second seat, the jet is there: it streams', #native.procs > procs, #native.procs - procs)
-- the same where the hook has no Export table: the export state is asked
callbacks.onSimulationStop()
local inJet = ''
Export = nil
net.dostring_in = function(_, code) if code:find('s.Name or', 1, true) then return inJet end return '' end
procs = #native.procs
callbacks.onSimulationStart()
run(5)
check('export state, no jet yet: no stream', #native.procs == procs, #native.procs - procs)
inJet = 'AH-64D_BLK_II'
run(3)
check('export state, the jet is there: it streams', #native.procs > procs, #native.procs - procs)

-- a server that forbids ownship export: LoGetSelfData says nothing even in the
-- jet, so the slot is trusted as before
local function restart()
    callbacks.onSimulationStop()
    procs = #native.procs
    callbacks.onSimulationStart()
    run(5)
end
Export = { LoGetSelfData = function() return nil end, LoGetVectorVelocity = direct.LoGetVectorVelocity,
           LoIsOwnshipExportAllowed = function() return false end }
restart()
check('export forbidden: the slot is trusted', #native.procs > procs, #native.procs - procs)
Export.LoIsOwnshipExportAllowed = function() return true end
restart()
check('export allowed, no jet: no stream', #native.procs == procs and find('STOP STREAM'), #native.procs - procs)
-- without Export.LoIsOwnshipExportAllowed the export state is asked
net.dostring_in = function(_, code)
    local f = loadstring(code)
    setfenv(f, setmetatable({ LoGetSelfData = function() return nil end,
                              LoIsOwnshipExportAllowed = function() return false end }, { __index = _G }))
    return f()
end
Export.LoIsOwnshipExportAllowed = nil
restart()
check('export forbidden, asked in the export state: the slot is trusted', #native.procs > procs, #native.procs - procs)
Export = nil
restart()
check('export forbidden, no Export table: the slot is trusted', #native.procs > procs, #native.procs - procs)

-- the second seat's DISPLAY, with the display copied inside DCS (no screen area
-- in the settings)
callbacks.onSimulationStop()
settings = "tgp_video = { ffmpeg = 'ffmpeg.exe', encoder = 'libx264' }"
native.procs, native.rt, native.ended, callbacks, widgets, hotkeys = {}, nil, nil, nil, {}, {}
DCS.getPlayerUnit = function() return '16777472_2' end
net.get_player_info, net.dostring_in, Export = function() return 'Rob' end, nil, direct
dofile(root .. '/lua/armatak_video_hook.lua')
callbacks.onSimulationStart()
run(1)
hotkeys['Ctrl+Shift+D']()
run(1)
if find('START STREAM') then find('START STREAM').click() end
run(3)
check('with the TEDAC', (native.rt or ''):find('TEDAC', 1, true), native.rt)
local disp
for _, w in ipairs(widgets) do if type(w.text) == 'string' and w.text:find('^DISPLAY: ') then disp = w end end
check('DISPLAY button', disp and disp.text:find('CPG TEDAC', 1, true) and disp.text:find('your seat: CPG', 1, true), disp and disp.text)
disp.click()
run(3)
check('DISPLAY changes the display', disp.text:find('CPG LEFT MPD', 1, true) and (native.rt or ''):find('LEFT_CPG', 1, true), disp.text)
-- the second seat's unit takes the export too: DCS is asked once a step, however
-- many parts of the hook need it
local asked, own = 0, DCS.getPlayerUnit
DCS.getPlayerUnit = function() asked = asked + 1; return own() end
for _ = 1, 20 do clock = clock + 0.2; callbacks.onSimulationFrame() end
check('the crew is worked out once a step', asked == 20, asked)
DCS.getPlayerUnit = own
find('STOP STREAM').click()
run(1)

-- back to one seat, in the A-10C II
DCS.getPlayerUnit, DCS.getUnitType = function() return '16777472' end, function() return 'A-10C_2' end
net.get_player_info, net.dostring_in, Export = function() return 'Rob' end, nil, direct

-- with no screen area in the settings, the display is copied inside DCS
callbacks.onSimulationStop()
settings = "tgp_video = { autostart = true, ffmpeg = 'ffmpeg.exe', encoder = 'libx264' }"
native.procs, native.rt, callbacks, widgets, hotkeys = {}, nil, nil, {}, {}
dofile(root .. '/lua/armatak_video_hook.lua')
callbacks.onSimulationStart()
run(5)
check('no screen area set: captured inside DCS', native.rt ~= nil and (native.procs[1] or ''):find('pipe:0', 1, true),
      native.procs[1])

-- a mistake in the settings file: none of it is used, and the window says so
callbacks.onSimulationStop()
settings = "tgp_video = { capture = 'ddagrab' ,, }"
native.procs, native.rt, callbacks, widgets, hotkeys = {}, nil, nil, {}, {}
dofile(root .. '/lua/armatak_video_hook.lua')
callbacks.onSimulationStart()
run(3)
hotkeys['Ctrl+Shift+D']()
run(2)
local body
for _, w in ipairs(widgets) do
    if type(w.text) == 'string' and w.text:find('Aircraft: ', 1, true) then body = w.text end
end
check('a mistake in the settings file is shown in the window', body and body:find('ArmaTAK-SADL.lua has a mistake (line 1)', 1, true), body)

-- A mistake in the settings file may be on the line that holds a token. Lua's message quotes that
-- line: neither the window nor dcs.log may.
do
    local seen, logged = #widgets, #native.logs
    dcslog = {}
    settings = "tgp_video = {\n  cloudtak = { url = 'https://map.example.com', token = 'etl.SECRET123 } }\n}"
    native.procs, native.rt, callbacks, widgets, hotkeys = {}, nil, nil, {}, {}
    seen = 0
    dofile(root .. '/lua/armatak_video_hook.lua')
    callbacks.onSimulationStart()
    run(3)
    hotkeys['Ctrl+Shift+D']()
    run(2)
    local window = {}
    for i = seen + 1, #widgets do
        if type(widgets[i].text) == 'string' then window[#window + 1] = widgets[i].text end
    end
    window = table.concat(window, '\n')
    local logs = table.concat(dcslog, '\n') .. table.concat(native.logs, '\n', logged + 1)
    check('a settings mistake is shown by its line', window:find('(line 2)', 1, true), window)
    check('and the line itself is not repeated', not window:find('SECRET123', 1, true)
        and not logs:find('SECRET123', 1, true), logs)
end

print(string.format('%d passed, %d failed', passed, failed))
os.exit(failed == 0 and 0 or 1)
