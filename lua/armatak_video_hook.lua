-- DCS Video Downlink hook: the video-only edition of DCS Data Gateway.
-- install.ps1 puts it in Saved Games\DCS\Scripts\Hooks as armatak_sadl_hook.lua
-- (the same name, so that installing the full gateway later replaces it).
--
-- It streams the targeting pod picture to ATAK and does nothing else:
--   * nothing is written into the jet, and it takes no messages from anyone
--     (no 9-lines, no JTAC window, no hub, no listening socket);
--   * from the cockpit it reads only the pod's picture and, in the A-10C and
--     A-10C II, the SPI, for the line of sight on the map and the KLV marker;
--   * it sends the jet's CoT position, which carries the video link, only
--     while a stream is running.
-- The DLL of this edition is built without the code that writes into the jet.
local lfs = require('lfs')
local log = require('log')
local WD = lfs.writedir()
local MODDIR = WD .. 'Mods\\tech\\ArmaTAK-SADL\\'

local function L(level, msg) log.write('DCS_VIDEO', level, msg) end

-- ---------------------------------------------------------------- config
-- The same file as the full gateway, so that a pilot's video settings carry
-- over. Only tgp_video, cot_output and composer (the window) are read.
local cfg = {
    enabled = true,
    log_file = WD .. 'Logs\\DCS-Video-Downlink.log',
    -- this edition copies the display inside DCS, the screen being the fallback
    tgp_video = { capture = 'ingame' },
    cot_output = { host = '239.2.3.1', port = 6969, ttl = 1, iface = '', interval = 1, stale_s = 10 },
    composer = { hotkey = 'Ctrl+Shift+D', tgp_hotkey = nil, window_x = 120, window_y = 120, welcome = true },
}

local cfgError   -- where the settings file went wrong, for the window
-- Lua's message quotes the line, which may hold a token: only its number is kept.
local function badConfig(why)
    local line = tostring(why):match(':(%d+):')
    cfgError = line and ('line ' .. line) or 'it does not run'
    L(log.ERROR, 'config not loaded: Config\\ArmaTAK-SADL.lua has a mistake (' .. cfgError .. ')')
end

local function loadConfig()
    -- not loadfile: it rejects a UTF-8 byte-order mark (Notepad adds one)
    local path = WD .. 'Config\\ArmaTAK-SADL.lua'
    local fh = io.open(path, 'rb')
    if not fh then return end
    local src = fh:read('*a')
    fh:close()
    if src:sub(1, 3) == '\239\187\191' then src = src:sub(4) end
    local chunk, lerr = loadstring(src, '@' .. path)
    if not chunk then badConfig(lerr); return end
    local env = setmetatable({}, { __index = { math = math, string = string, tonumber = tonumber } })
    setfenv(chunk, env)
    local ok, err = pcall(chunk)
    if not ok then badConfig(err); return end
    if env.enabled == false then cfg.enabled = false end
    for _, k in ipairs({ 'tgp_video', 'cot_output', 'composer' }) do
        if type(env[k]) == 'table' then
            for key, v in pairs(env[k]) do cfg[k][key] = v end
        end
    end
    -- A pilot who set the screen area in the settings means the screen to be
    -- captured: the capture inside DCS would use none of it.
    local tv = env.tgp_video
    if type(tv) == 'table' and tv.capture == nil and ((tv.region ~= nil and tv.region ~= 'auto')
        or tv.viewport ~= nil or tv.aircraft ~= nil or tonumber(tv.monitor) ~= nil) then
        cfg.tgp_video.capture = nil     -- the module's default: the screen
        cfg.own_screen = true
    end
end
loadConfig()
if not cfg.enabled then L(log.INFO, 'disabled in config'); return end

-- ---------------------------------------------------------------- modules
package.path = package.path .. ';' .. MODDIR .. 'lua\\?.lua'
package.cpath = package.cpath .. ';' .. MODDIR .. 'bin\\?.dll'
local mods = {}
for _, name in ipairs({ 'armatak_sadl', 'armatak_tgp_video', 'armatak_cot_out', 'armatak_spi',
                        'armatak_sadl_format', 'armatak_dl_ui' }) do
    local ok, m = pcall(require, name)
    if not ok then L(log.ERROR, 'load failed: ' .. name .. ': ' .. tostring(m)); return end
    mods[name] = m
end
local N, TV, CO = mods.armatak_sadl, mods.armatak_tgp_video, mods.armatak_cot_out
local SPI, F, U = mods.armatak_spi, mods.armatak_sadl_format, mods.armatak_dl_ui

pcall(F.rotate_log, cfg.log_file)
N.open_log(cfg.log_file)
N.log(N.version() .. ' loaded')
if cfg.own_screen then
    N.log('video: your settings choose the screen area, so the screen is captured (capture = \'ingame\' copies inside DCS)')
end

-- ---------------------------------------------------------------- DCS reads
local function try(fn, ...) local ok, a = pcall(fn, ...); if ok then return a end end
-- This PC's aircraft as its own export sees it; nil when it is in none.
local function selfType()
    local t = try(function()
        if type(Export) == 'table' and Export.LoGetSelfData then return (Export.LoGetSelfData() or {}).Name end
        return net.dostring_in('export', "local s = LoGetSelfData() return s and s.Name or ''")
    end)
    if t ~= '' then return t end
end
-- true: the server forbids ownship export, so the export sees no aircraft even
-- in the jet.
local function exportForbidden()
    return try(function()
        if type(Export) == 'table' and Export.LoIsOwnshipExportAllowed then
            return Export.LoIsOwnshipExportAllowed() == false
        end
        return net.dostring_in('export',
            "return LoIsOwnshipExportAllowed and tostring(LoIsOwnshipExportAllowed()) or ''") == 'false'
    end)
end
-- The unit and seat the player is in (2: the other crew member of a two-seater).
local asked      -- the answer for the simulation step now running: one step, one look
local function crew()
    if asked then return asked[1], asked[2] end
    local id = try(DCS.getPlayerUnit)
    local slot = try(function() return net.get_player_info(net.get_my_player_id(), 'slot') end)
    local unit, seat = TV.crew(id, slot)
    -- the slot '<unit>_2' alone does not say the jet is there: not while the
    -- cockpit loads, nor after a death. Where the export is forbidden it is all
    -- there is to go by.
    if unit and tostring(id or '') == '' and not selfType() and not exportForbidden() then return nil, 1 end
    return unit, seat
end
local function playerUnit(prop)
    return try(function()
        local id = crew()
        if not id then return nil end
        return DCS.getUnitProperty(id, prop)
    end)
end
local function playerUnitName() return playerUnit(DCS.UNIT_NAME) end
local function playerUnitType()
    local id, seat = crew()
    if not id then return nil end
    local t = try(DCS.getUnitType, id)
    if (not t or t == '') and seat > 1 then t = selfType() end   -- the jet as this PC's export sees it
    if t == '' then return nil end
    return t
end
local function playerName()
    return try(function() return net.get_player_info(net.get_my_player_id(), 'name') end)
end

local EXPORT_CODE = [[local s = LoGetSelfData() if not s or not s.LatLongAlt then return '' end
local v = LoGetVectorVelocity and LoGetVectorVelocity() or { x = 0, y = 0, z = 0 }
local north, p = '', s.Position
if p and LoCoordinatesToGeoCoordinates then
  pcall(function() local a = LoCoordinatesToGeoCoordinates(p.x, p.z) local b = LoCoordinatesToGeoCoordinates(p.x + 1000, p.z)
    north = string.format('%.9f,%.9f,%.9f,%.9f', a.latitude, a.longitude, b.latitude, b.longitude) end)
end
return string.format('%.9f|%.9f|%.2f|%.6f|%.3f|%.3f|%s|%s', s.LatLongAlt.Lat, s.LatLongAlt.Long,
  s.LatLongAlt.Alt, s.Heading or 0, v.x or 0, v.z or 0, north, s.UnitName or '')]]

-- Two points 1 km apart along the map's north (x) at the jet, as lat, lon:
-- DCS's Heading is from map north, and these give its angle to true north.
local function mapNorth(s)
    local p, convert, out = s.Position, Export.LoCoordinatesToGeoCoordinates, nil
    if p and convert then
        pcall(function()
            local a, b = convert(p.x, p.z), convert(p.x + 1000, p.z)
            out = string.format('%.9f,%.9f,%.9f,%.9f', a.latitude, a.longitude, b.latitude, b.longitude)
        end)
    end
    return out
end

local function exportSelf()
    if type(Export) == 'table' and Export.LoGetSelfData then
        local s = Export.LoGetSelfData()
        if not s or not s.LatLongAlt then return nil end
        local v = Export.LoGetVectorVelocity and Export.LoGetVectorVelocity() or {}
        return s.LatLongAlt.Lat, s.LatLongAlt.Long, s.LatLongAlt.Alt, s.Heading or 0, v.x or 0, v.z or 0, s.UnitName, mapNorth(s)
    end
    local r = net.dostring_in('export', EXPORT_CODE)
    if type(r) ~= 'string' or r == '' then return nil end
    local la, lo, al, hd, vx, vz, no, un = r:match('^([^|]+)|([^|]+)|([^|]+)|([^|]+)|([^|]+)|([^|]+)|([^|]*)|(.*)$')
    if not la then return nil end
    return tonumber(la), tonumber(lo), tonumber(al), tonumber(hd), tonumber(vx), tonumber(vz), un, no
end

local northLogged = false
local function ownShip()
    local ok, lat, lon, alt, hdg, vx, vz, selfName, north = pcall(exportSelf)
    if not ok or not lat or not lon then return nil end
    selfName = (selfName and selfName ~= '' and selfName ~= 'New callsign') and selfName or nil
    local unit = playerUnitName() or selfName or 'UNKNOWN'
    local mission = playerUnit(DCS.UNIT_CALLSIGN)
    local cs = cfg.cot_output.callsign or (mission ~= '' and mission) or selfName or playerName() or unit
    local _, seat = crew()
    local map_north = north and north ~= '' and { north:match('^([^,]+),([^,]+),([^,]+),([^,]+)$') } or nil
    local course = math.deg(math.atan2(vz or 0, vx or 0)) % 360
    local trueCourse = CO.true_deg(course, map_north)
    if not trueCourse and not northLogged then
        northLogged = true
        N.log('own-ship: map north could not be worked out, so the course sent is from map north')
    end
    return {
        seat = seat, seat_name = TV.seat_name(playerUnitType(), seat),
        unit = unit, callsign = cs, lat = lat, lon = lon, alt_m = alt or 0,
        heading_deg = math.deg(hdg or 0) % 360,
        map_north = map_north,
        course_deg = course,
        true_course_deg = trueCourse,   -- the same from true north; nil when not known
        speed_mps = math.sqrt((vx or 0) ^ 2 + (vz or 0) ^ 2),
        time = os.time(),
    }
end

-- The mission's map, for the KLV marking. DCS builds the whole mission on each
-- call, so it is kept until the next mission.
local theatre = nil
local function missionTheatre()
    if not theatre then
        local ok, t = pcall(function() return DCS.getCurrentMission().mission.theatre end)
        if ok then theatre = t end
    end
    return theatre
end

-- ---------------------------------------------------------------- video
local tgp, tgpWhy
if cfg.tgp_video.enabled == false then
    tgpWhy = 'off in Config\\ArmaTAK-SADL.lua (tgp_video.enabled = false)'
else
    cfg.tgp_video.log_path = cfg.tgp_video.log_path or (WD .. 'Logs\\ArmaTAK-TGP-ffmpeg.log')
    local inst = lfs.currentdir() or ''
    if inst ~= '' and not inst:match('[\\/]$') then inst = inst .. '\\' end
    local fs = {
        mod = MODDIR,
        exists = function(p) local a = lfs.attributes(p); return a ~= nil and a.mode == 'file' end,
        dir = function(p)
            local out = {}
            if lfs.attributes(p) == nil then return out end
            for n in lfs.dir(p) do if n ~= '.' and n ~= '..' then out[#out + 1] = n end end
            return out
        end,
    }
    tgp = TV.new(cfg.tgp_video, N, N.log, { theatre = missionTheatre, writedir = WD, installdir = inst ~= '' and inst or nil,
                                            outputs = N.display_outputs, player = playerName, fs = fs })
    N.log('video: ready (' .. (tgp.on and 'autostart' or 'start it from the window') .. ')')
end

-- ---------------------------------------------------------------- position, SPI, KLV
local spi, spiConv, nextSpi = nil, nil, 0
local nextOut, outErr = 0, nil

local function readSpi(now)
    if now < nextSpi then return end
    nextSpi = now + 1
    spiConv = spiConv or SPI.default_converter()
    spi = SPI.read(N, spiConv)
end

-- The jet's CoT with the video link, once a second while a stream runs.
local function sendPosition(now)
    if not tgp:running() or now < nextOut then return end
    local co = cfg.cot_output
    nextOut = now + (co.interval or 1)
    local pos = ownShip()
    if not pos then return end
    local typ, aircraft = CO.airframe(playerUnitType(), co.type)
    local xml = CO.ppli(pos, os.time(), { type = typ, aircraft = aircraft, stale_s = co.stale_s,
                                          extra = tgp:detail(pos, spi) })
    if not xml then return end
    local ok, err = N.send_to(co.host, co.port, xml, co.iface or '', co.ttl or 1)
    if not ok and err ~= outErr then outErr = err; N.log('position not sent: ' .. tostring(err)) end
end

local function sendKlv(now)
    if not tgp:klv_due(now) then return end
    local pos = ownShip()
    if pos then tgp:klv_update(now, pos, spi) end
end

-- ---------------------------------------------------------------- window
local ui, welcome, welcomed
local keyboardLocked = false
local WELCOME_NOTE = WD .. 'Config\\ArmaTAK-SADL-welcome.txt'

local function lockKeyboard(lock)
    pcall(function()
        if lock and not keyboardLocked then
            local Input = require('Input')
            DCS.lockKeyboardInput(Input.getDeviceKeys(Input.getKeyboardDeviceName()))
            keyboardLocked = true
        elseif not lock and keyboardLocked then
            DCS.unlockKeyboardInput(true)
            keyboardLocked = false
        end
    end)
end

local function status()
    if not tgp then return { enabled = false, why = tgpWhy } end
    local _, seat = crew()
    local st = tgp:status(DCS.getRealTime(), playerUnitType(), playerUnitName(), seat)
    st.settings_error = cfgError
    return st
end

local function refresh()
    if ui and not ui.hidden then ui.set_tgp(status()) end
end

local function toggle()
    if not tgp then return end
    tgp:set_on(not tgp.on)
    N.log('video ' .. (tgp.on and 'on' or 'off') .. ' (pilot)')
    refresh()
end

local function endWelcome()
    if welcome then pcall(welcome.note.hide); welcome = nil end
end

local function createUi()
    local handlers = {
        on_hide = function() lockKeyboard(false); ui.hide() end,
        on_focus = lockKeyboard,
        on_tgp_toggle = toggle,
        on_tgp_display = function()
            if not tgp then return end
            local _, seat = crew()
            tgp:next_display(playerUnitType(), seat)
            refresh()
        end,
        on_tgp_klv = function()
            if tgp then tgp:set_klv(not tgp.o.klv); refresh() end
        end,
        on_tgp_address = function(text, viewer)
            if not tgp then return false, 'Not saved: ' .. tostring(tgpWhy) .. '.' end
            local done, why = tgp:set_address(text, viewer)
            if not done then return false, 'Not saved: ' .. tostring(why) .. '.' end
            N.log('video: stream address set (pilot)')
            refresh()
            return true, why and ('Saved: ' .. tostring(why) .. '.') or 'Saved. It is used from now on, and after a restart.'
        end,
        on_tgp_address_clear = function()
            local done = tgp and tgp:clear_address()
            refresh()
            return done and true or false, done and 'Cleared.' or 'There was no saved address to clear.'
        end,
    }
    ui = U.create(handlers, { x = cfg.composer.window_x, y = cfg.composer.window_y, video_only = true })
    ui.window:addHotKeyCallback(cfg.composer.hotkey, function()
        if ui.hidden then endWelcome(); ui.show(); refresh()
        else lockKeyboard(false); ui.hide() end
    end)
    local key = cfg.composer.tgp_hotkey
    if key and key ~= '' then ui.window:addHotKeyCallback(key, function() pcall(toggle) end) end
end

-- "Ready, press Ctrl+Shift+D", once, on the first flight in a jet that can stream.
local function stepWelcome(now)
    if welcome then
        if now >= welcome.until_t then endWelcome() end
        return
    end
    if welcomed or cfg.composer.welcome == false or not tgp or not ui.hidden
        or not tgp:supports(playerUnitType()) then return end
    welcomed = true
    local fh = io.open(WELCOME_NOTE, 'rb')
    if fh then fh:close(); return end
    welcome = { note = U.welcome(cfg.composer.hotkey, 'DCS VIDEO DOWNLINK', 'DCS Video Downlink is ready'), until_t = now + 15 }
    pcall(function()
        local w = assert(io.open(WELCOME_NOTE, 'w'))
        w:write('The "ready" message has been shown. Delete this file to see it once more.\n')
        w:close()
    end)
end

-- ---------------------------------------------------------------- callbacks
local cb = {}
local inMission = true   -- false from the end of a mission to the next one
local nextTick, nextRefresh, lastErr = 0, 0, nil

-- Each part on its own: one that fails must not stop the others.
local function step(name, fn, now)
    local ok, err = pcall(fn, now)
    if not ok and lastErr ~= name .. tostring(err) then
        lastErr = name .. tostring(err)
        N.log(name .. ' error: ' .. tostring(err))
    end
end

function cb.onSimulationStart()
    inMission = true
    spi, nextSpi, nextOut, theatre = nil, 0, 0, nil
end

function cb.onSimulationFrame()
    if not ui then
        local ok, err = pcall(createUi)
        if not ok then
            L(log.ERROR, 'window failed: ' .. tostring(err))
            cb.onSimulationFrame = function() end
            return
        end
    end
    local now = DCS.getRealTime()
    if now < nextTick then return end
    nextTick = now + 0.1
    asked = nil
    asked = { crew() }     -- everything below shares it
    if tgp then
        if tgp.on then step('SPI', readSpi, now) end
        step('video', function()
            -- out of the jet, tick is given no aircraft, so the stream stops
            if TV.flying(DCS, net, inMission) then
                local _, seat = crew()
                tgp:tick(now, playerUnitType(), playerUnitName(), seat)
            else tgp:tick(now) end
        end, now)
        step('position', sendPosition, now)
        step('KLV', sendKlv, now)
    end
    step('welcome', stepWelcome, now)
    if now >= nextRefresh then nextRefresh = now + 1; step('window', refresh, now) end
    asked = nil            -- a button press looks for itself
end

function cb.onSimulationStop()
    inMission = false
    lockKeyboard(false)
    endWelcome()
    if tgp then pcall(tgp.reset, tgp, 'mission stop') end
    if ui then pcall(ui.hide) end
end

DCS.setUserCallbacks(cb)
L(log.INFO, 'video downlink hook armed, hotkey ' .. cfg.composer.hotkey)
