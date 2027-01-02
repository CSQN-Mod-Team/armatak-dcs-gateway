-- ArmaTAK datalink composer hook  (install to Saved Games\DCS\Scripts\Hooks)
--
-- An in-game window for any player, meant for the Combined Arms roles (JTAC,
-- tactical commander), to send SADL messages to A-10C II jets on their side:
-- 9-lines (J28.2 + J12.0), target / mission assignments (J12.0), free text
-- (J28.2), points (J3.5 / J12.6, experimental) and point drops.
--
-- The pilot's client must run DCS Data Gateway (armatak_sadl_hook.lua): the
-- message travels to it as hidden chat lines (armatak_dl_link), and WILCO /
-- CANTCO comes back the same way. For your own jet it is handed over
-- in-process. Toggle the window with the hotkey (default Ctrl+Shift+D).
local lfs = require('lfs')
local log = require('log')
local WD = lfs.writedir()
local MODDIR = WD .. 'Mods\\tech\\ArmaTAK-SADL\\'

local function L(level, msg) log.write('ARMATAK_DL', level, msg) end

local cfg = {
    enabled = true,
    hotkey = 'Ctrl+Shift+D',
    -- Starts / stops the TGP video without opening the window (e.g.
    -- 'Ctrl+Shift+V'); nil: none. The TGP VIDEO tab does the same.
    tgp_hotkey = nil,
    callsign = nil,          -- default FROM; nil: your player name
    window_x = 120, window_y = 120,
    welcome = true,          -- a short "ready" message on the first flight
    subscribe_s = 120,       -- ask the jets for their SPIs this often
    spi_stale_s = 60,        -- drop an SPI from PICK after this long without news
}

local function loadConfig()
    -- not loadfile: it rejects a UTF-8 byte-order mark (Notepad adds one),
    -- and the composer settings were then ignored without a word
    local path = WD .. 'Config\\ArmaTAK-SADL.lua'
    local fh = io.open(path, 'rb')
    if not fh then return end
    local src = fh:read('*a')
    fh:close()
    if src:sub(1, 3) == '\239\187\191' then src = src:sub(4) end
    local chunk, lerr = loadstring(src, '@' .. path)
    if not chunk then L(log.ERROR, 'config not loaded: ' .. tostring(lerr)); return end
    local env = setmetatable({}, { __index = { math = math, string = string, tonumber = tonumber } })
    setfenv(chunk, env)
    if not pcall(chunk) then return end
    local c = env.composer
    if type(c) == 'table' then for k, v in pairs(c) do cfg[k] = v end end
end
loadConfig()
if not cfg.enabled then L(log.INFO, 'composer disabled in config'); return end

package.path = package.path .. ';' .. MODDIR .. 'lua\\?.lua'
local okF, F = pcall(require, 'armatak_sadl_format')
local okK, K = pcall(require, 'armatak_dl_link')
local okC, C = pcall(require, 'armatak_dl_compose')
local okU, U = pcall(require, 'armatak_dl_ui')
if not (okF and okK and okC and okU) then
    L(log.ERROR, 'load failed: ' .. tostring((not okF and F) or (not okK and K) or (not okC and C) or U))
    return
end

-- Each DCS hook file runs in its own environment, so globals set by one hook
-- are not seen by another (found in game 2026-12-08). The hooks share
-- `package`, so they meet in package.loaded.armatak_dl_shared.
local SHARED = package.loaded.armatak_dl_shared or {}
package.loaded.armatak_dl_shared = SHARED

local function netcall(fn, ...) return net[fn](...) end
local function try(fn, ...) local ok, a, b, c = pcall(fn, ...); if ok then return a, b, c end end

local ui                -- created on the first frame (dxgui needs the sim running)
local sent = {}         -- message id -> label, for replies
local tasks = {}        -- message id -> task (board)
local spis = {}         -- jet unit name -> latest SPI
local marks = {}        -- F10 mark idx -> mark (from the server's mark relay)
local nextSubscribe, nextBoard = 0, 0
local reasm = K.new_reassembler()
local chatIndex = 0
local keyboardLocked = false

do
    local ok, res = pcall(function() return K.install_chat_filter(require('mul_chat')) end)
    L(log.INFO, 'chat filter: ' .. tostring(ok) .. ' ' .. tostring(res))
end

-- ---------------------------------------------------------------- DCS reads
local function myInfo()
    local me = { id = try(netcall, 'get_my_player_id') }
    local unitId = try(function() return DCS.getPlayerUnit() end)
    if unitId then
        me.unit_type = try(function() return DCS.getUnitType(unitId) end)
        me.unit_name = try(function() return DCS.getUnitProperty(unitId, DCS.UNIT_NAME) end)
    end
    if me.id then
        me.side = try(netcall, 'get_player_info', me.id, 'side')
        me.name = try(netcall, 'get_player_info', me.id, 'name')
    end
    return me
end

local function players()
    local out = {}
    local list = try(netcall, 'get_player_list') or {}
    for _, id in ipairs(list) do
        local info = try(netcall, 'get_player_info', id)
        local slot = info and info.slot
        if slot and slot ~= '' and tostring(slot):match('^%d+$') then
            out[#out + 1] = {
                id = id, name = info.name, side = info.side,
                unit_type = try(function() return DCS.getUnitType(slot) end),
                unit_name = try(function() return DCS.getUnitProperty(slot, DCS.UNIT_NAME) end),
                callsign = try(function() return DCS.getUnitProperty(slot, DCS.UNIT_CALLSIGN) end),
            }
        end
    end
    return out
end

local function refreshRecipients()
    local me = myInfo()
    local list = C.recipients(players(), me)
    ui.set_recipients(list)
    return #list
end

-- Centre of the current view: in the F10 map that is the map centre.
local function mapCentre()
    local cam = Export.LoGetCameraPosition()
    if not cam or not cam.p then return nil, 'no camera position (export disabled by the server?)' end
    local Terrain = require('terrain')
    local x, z = cam.p.x, cam.p.z
    local lat, lon = Terrain.convertMetersToLatLon(x, z)
    local elev = Terrain.GetHeight(x, z)
    local mgrs = try(Terrain.GetMGRScoordinates, x, z)
    return lat, lon, elev, mgrs
end

local function mgrsToLL(s)
    local zone, band, sq, e, n = C.mgrs_parts(s)
    if not zone then return nil end
    local Terrain = require('terrain')
    local x, z = Terrain.convertMGRStoMeters(string.format('%d %s %s %05d %05d', zone, band, sq, e, n))
    if not x then return nil end
    return Terrain.convertMetersToLatLon(x, z)
end

local function groundElev(lat, lon)
    return try(function()
        local Terrain = require('terrain')
        local x, z = Terrain.convertLatLonToMeters(lat, lon)
        return Terrain.GetHeight(x, z)
    end)
end

-- ---------------------------------------------------------------- keyboard
-- While typing in the window, keep the keys away from the cockpit/vehicle.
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

-- ---------------------------------------------------------------- send
local function onReply(r)
    local label = sent[r.id] or r.dcs_unit
    local line = C.status_line(r, label)
    if line and ui then ui.status(line) end
    C.task_update(tasks, r, DCS.getRealTime())
    L(log.INFO, 'reply ' .. F.json_encode(r))
end

-- Payloads that are not answers to our messages: SPIs and F10 marks.
local function onNews(r, now)
    if r.type == 'spi' or r.type == 'spi_stop' then
        local had = spis[r.dcs_unit or '']
        C.spi_update(spis, r, now)
        if ui and not had and r.type == 'spi' then ui.status('SPI from ' .. tostring(r.dcs_unit)) end
    elseif r.type == 'dl_mark' then
        C.mark_update(marks, r, now)
    end
end

-- Ask every SADL jet on our side to send us its SPI (the gateway keeps us
-- subscribed for subscribe_ttl seconds).
local function subscribe(now)
    local list = C.recipients(players(), myInfo())
    for _, rc in ipairs(list) do
        if not rc.loopback then
            local msg = { type = 'dl_message', version = 1, id = 'SUB-' .. K.new_id(now), kind = 'subscribe',
                          from = 'JTAC', recipient = { dcs_unit = rc.unit_name } }
            pcall(function()
                for _, line in ipairs(K.chunks(F.json_encode(msg), K.new_id(now), rc.unit_name)) do
                    net.send_chat_to(line, rc.id)
                end
            end)
        end
    end
end

-- Own jet: read its SPI straight from the gateway in this client.
local function ownSpi(now)
    local gw = SHARED.gateway
    if not gw or not gw.spi or not gw.unit then return end
    local unit = gw.unit()
    if not unit then return end
    local snap = gw.spi()
    if snap and snap.transmitting then
        C.spi_update(spis, { type = 'spi', dcs_unit = unit, lat = snap.lat, lon = snap.lon, alt_m = snap.alt_m, source = snap.source }, now)
    elseif spis[unit] then
        spis[unit] = nil
    end
end

local function refreshBoard(now)
    if not ui then return end
    ui.set_board(C.board(tasks, spis, now))
    ui.set_picks(C.picks(spis, marks, now, cfg.spi_stale_s))
end

-- ---------------------------------------------------------------- TGP video tab
local tgpTabSeen = false
local function tgpStatus()
    local gw = SHARED.gateway
    if not gw or not gw.tgp_status then
        return { enabled = false, why = 'the DCS Data Gateway hook is not running in this DCS (install the gateway again)' }
    end
    local ok, st = pcall(gw.tgp_status)
    if not ok then return { enabled = false, why = 'gateway error: ' .. tostring(st) } end
    return st
end

local function refreshTgp()
    if ui and not ui.hidden and ui.tab == 'tgp' then ui.set_tgp(tgpStatus()) end
end

-- SAVE / CLEAR of the TGP tab's stream address. -> ok, text for the tab
local function tgpAddress(text, viewer)
    local gw = SHARED.gateway
    if not gw or not gw.tgp_address then return false, 'not saved: the DCS Data Gateway hook is not running in this DCS' end
    local ok, done, why = pcall(gw.tgp_address, text, viewer)
    if not ok then return false, 'not saved: gateway error' end
    if not done then return false, 'Not saved: ' .. tostring(why) .. '.' end
    L(log.INFO, 'TGP video: stream address set (pilot)')
    refreshTgp()
    return true, why and ('Saved: ' .. tostring(why) .. '.') or 'Saved. It is used from now on, and after a restart.'
end

local function tgpAddressClear()
    local gw = SHARED.gateway
    if not gw or not gw.tgp_address_clear then return false, 'the DCS Data Gateway hook is not running in this DCS' end
    local ok, done = pcall(gw.tgp_address_clear)
    refreshTgp()
    if ok and done then L(log.INFO, 'TGP video: stream address cleared (pilot)') end
    return ok and done or false, (ok and done) and 'Cleared.' or 'There was no saved address to clear.'
end

local function toggleTgp()
    local gw = SHARED.gateway
    local st = tgpStatus()
    if not gw or not gw.tgp_set or st.enabled == false then
        if ui then ui.status('TGP video: ' .. tostring(st.why)) end
        return
    end
    local on = not st.on
    gw.tgp_set(on)
    L(log.INFO, 'TGP video ' .. (on and 'on' or 'off') .. ' (pilot)')
    if ui then
        ui.status('TGP video ' .. (on and 'START' or 'STOP'))
        refreshTgp()
    end
end

local function toggleKlv()
    local gw = SHARED.gateway
    local st = tgpStatus()
    if not gw or not gw.tgp_klv or st.enabled == false then
        if ui then ui.status('TGP video: ' .. tostring(st.why or 'KLV needs the DCS Data Gateway installed again')) end
        return
    end
    local on = not (st.klv and st.klv.on)
    local ok, done, why = pcall(gw.tgp_klv, on)
    if not ok or not done then
        if ui then ui.status('TGP video: KLV marker not changed') end
        return
    end
    L(log.INFO, 'TGP video: KLV ' .. (on and 'on' or 'off') .. ' (pilot)')
    if ui then
        ui.status('TGP video: KLV marker ' .. (on and 'ON' or 'OFF') .. (why and ('; ' .. tostring(why)) or ''))
        refreshTgp()
    end
end

local function tgpDisplay()
    local gw = SHARED.gateway
    if not gw or not gw.tgp_display then
        if ui then ui.status('TGP video: the DISPLAY button needs the DCS Data Gateway installed again') end
        return
    end
    local ok, done, why = pcall(gw.tgp_display)
    if ui then
        if not ok or not done then ui.status('TGP video: display not changed' .. (why and (' (' .. tostring(why) .. ')') or '')) end
        refreshTgp()
    end
end

-- ---------------------------------------------------------------- manual tab
local MANUAL_MD, MANUAL_PDF = MODDIR .. 'docs\\user-manual.md', MODDIR .. 'docs\\user-manual.pdf'

local function readManual()
    local fh, err = io.open(MANUAL_MD, 'rb')
    if not fh then return nil, tostring(err) .. ' (install the gateway again)' end
    local md = fh:read('*a')
    fh:close()
    local ok, pages, chapters = pcall(function() return require('armatak_manual').parse(md) end)
    if not ok then L(log.ERROR, 'manual: ' .. tostring(pages)); return nil, tostring(pages) end
    return pages, chapters
end

-- Opens the PDF in the Windows default reader. -> text for the tab
local function openManualPdf()
    local fh = io.open(MANUAL_PDF, 'rb')
    if not fh then return 'PDF not found: install the gateway again' end
    fh:close()
    -- "start" returns at once, so the game does not wait for the reader
    local ok, err = pcall(os.execute, 'start "" "' .. MANUAL_PDF .. '"')
    if not ok then L(log.ERROR, 'manual PDF: ' .. tostring(err)); return 'Could not open the PDF' end
    return 'Opened in your PDF reader'
end

-- ---------------------------------------------------------------- help tab
-- Bug reports and updates are done by Gateway-Tools.ps1, outside DCS. Its
-- background run (once per DCS start, at most one look at GitHub per day)
-- leaves what this tab shows in status.json.
local TOOLS = MODDIR .. 'Gateway-Tools.ps1'
local STATUS = WD .. 'ArmaTAK-Gateway\\status.json'
local POWERSHELL = 'powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' .. TOOLS .. '"'
local helpStatus, helpUntil, helpNext

local function readHelpStatus()
    local fh = io.open(STATUS, 'rb')
    if not fh then return nil end
    local s = fh:read('*a')
    fh:close()
    local ok, t = pcall(F.json_decode, s)
    return ok and type(t) == 'table' and t or nil
end

-- One background run per DCS session. An old status file is not this run's.
local function startHelpCheck(now)
    if SHARED.help_checked then helpStatus = SHARED.help_status; return end
    local gw = SHARED.gateway
    if not gw or not gw.run_hidden then return end
    SHARED.help_checked = true
    pcall(os.remove, STATUS .. '.seen')
    pcall(os.rename, STATUS, STATUS .. '.seen')
    local ok, id, err = pcall(gw.run_hidden, POWERSHELL .. ' -Background')
    if not ok or not id then L(log.WARNING, 'update check not started: ' .. tostring(ok and err or id)); return end
    helpUntil, helpNext = now + 120, now + 5
end

local function pollHelp(now)
    if not helpUntil or now < helpNext then return end
    helpNext = now + 2
    local st = readHelpStatus()
    if not st then
        if now > helpUntil then helpUntil = nil end
        return
    end
    helpUntil, helpStatus, SHARED.help_status = nil, st, st
    ui.set_help(st)
    if st.crash == true then ui.status('DCS crashed in the gateway last time: see the HELP tab to report it') end
    if st.latest and st.latest ~= '' and st.signed == true then ui.status('Gateway ' .. st.latest .. ' is out: see the HELP tab') end
end

-- Opens the window outside DCS. Started through cmd's "start", so it lives on
-- when DCS closes: an update waits for that.
local function openTools(page)
    local fh = io.open(TOOLS, 'rb')
    if not fh then return 'Gateway-Tools.ps1 not found: install the gateway again' end
    fh:close()
    local ok, err = pcall(os.execute, 'start "" /min ' .. POWERSHELL .. ' -Page ' .. page)
    if not ok then L(log.ERROR, 'help window: ' .. tostring(err)); return 'Could not open the window' end
    return 'Opened in a window outside DCS (Alt+Tab)'
end

local function send(form)
    local rcpt = form.recipient
    if not rcpt then ui.status('No recipient: press REFRESH. Pilots need the DCS Data Gateway.'); return end
    -- position
    if form.kind == 'nine_line' or form.kind == 'mission' or form.kind == 'point' or form.kind == 'idm_point' then
        local lat, lon = C.parse_coords(form.coords, mgrsToLL)
        if not lat then ui.status('TARGET: ' .. tostring(lon)); return end
        form.lat, form.lon = lat, lon
        if not tonumber(form.elev_m) then
            form.elev_m = groundElev(lat, lon) or 0
            ui.set_position(nil, form.elev_m)
        end
        ui.set_position(nil, nil, F.ddm(lat, lon))
    end
    local id = 'CA-' .. K.new_id(DCS.getRealTime())
    local msg, err = C.build(form, id)
    if not msg then ui.status('Not sent: ' .. tostring(err)); return end
    sent[id] = C.summary(msg)
    if msg.kind ~= 'drop' then
        tasks[id] = { id = id, summary = sent[id]:gsub(' %->.*$', ''), unit = rcpt.unit_name, kind = msg.kind,
                      t = DCS.getRealTime(), status = 'SENT' }
    end
    if rcpt.loopback then
        local gw = SHARED.gateway
        if not gw then ui.status('Own jet: DCS Data Gateway hook not running'); return end
        gw.submit(msg, onReply)
        ui.status('SENT (own jet) ' .. sent[id])
    else
        local json = F.json_encode(msg)
        local lines = K.chunks(json, K.new_id(DCS.getRealTime()), msg.recipient.dcs_unit)
        local ok, e = pcall(function()
            for _, line in ipairs(lines) do net.send_chat_to(line, rcpt.id) end
        end)
        ui.status((ok and 'SENT ' or 'SEND FAILED ') .. sent[id] .. (ok and (' [' .. #lines .. ' chat line(s)]') or (': ' .. tostring(e))))
    end
    L(log.INFO, 'sent ' .. F.json_encode(msg))
end

-- ---------------------------------------------------------------- replies
local function onChatLine(name, message, now)
    if not K.is_envelope(message) then return end
    local payload = reasm.feed(name, message, now)
    if not payload then return end
    local ok, r = pcall(F.json_decode, payload)
    if not ok or type(r) ~= 'table' then return end
    if r.id and sent[r.id] and (r.type == 'cas_status' or r.type == 'cas_response' or r.type == 'dl_status') then
        onReply(r)
    elseif r.type == 'spi' or r.type == 'spi_stop' or r.type == 'dl_mark' then
        onNews(r, now)
    end
end

local function pollChat(now)
    local hist, idx = try(netcall, 'get_chat_history', chatIndex)
    if type(hist) ~= 'table' then return end
    if idx then chatIndex = idx end
    for _, h in ipairs(hist) do
        if type(h) == 'table' then onChatLine(h[3], h[4], now) end
    end
end

-- ---------------------------------------------------------------- first flight
-- "DCS Data Gateway is ready", once: WELCOME_NOTE says it has been shown.
local WELCOME_NOTE = WD .. 'Config\\ArmaTAK-SADL-welcome.txt'
local WELCOME_S = 15
local welcome            -- { next, note, until_t } while there is something to do

local function inAircraft()
    local id = try(function() return DCS.getPlayerUnit() end)
    if not id or id == '' then return false end
    local cat = try(function() return DCS.getUnitProperty(id, DCS.UNIT_GROUPCATEGORY) end)
    if cat == 'plane' or cat == 'helicopter' then return true end
    if cat and cat ~= '' then return false end
    local me = try(function() return Export.LoGetSelfData() end)
    return type(me) == 'table' and type(me.Type) == 'table' and me.Type.level1 == 1
end

local function armWelcome()
    welcome = nil
    if cfg.welcome == false or SHARED.welcomed then return end
    local fh = io.open(WELCOME_NOTE, 'rb')
    if fh then fh:close(); SHARED.welcomed = true; return end
    welcome = { next = 0 }
end

local function endWelcome()
    local w = welcome
    if w and w.note then
        welcome = nil
        pcall(w.note.hide)
    end
end

local function tickWelcome(now)
    local w = welcome
    if w.note then
        if now >= w.until_t then endWelcome() end
        return
    end
    if now < w.next then return end
    w.next = now + 1
    if not U.welcome_due({ enabled = cfg.welcome, shown = SHARED.welcomed, gateway = SHARED.gateway ~= nil,
                           in_aircraft = inAircraft(), window_open = not ui.hidden }) then return end
    SHARED.welcomed = true        -- once per DCS session, also if what follows fails
    w.note, w.until_t = U.welcome(cfg.hotkey), now + WELCOME_S
    SHARED.welcome = w.note
    pcall(function()
        local fh = assert(io.open(WELCOME_NOTE, 'w'))
        fh:write('The "DCS Data Gateway is ready" message has been shown. Delete this file to see it once more.\n')
        fh:close()
    end)
end

local function stepWelcome(now)
    if not welcome then return end
    local ok, err = pcall(tickWelcome, now)
    if not ok then
        L(log.ERROR, 'welcome message: ' .. tostring(err))
        endWelcome()
        welcome = nil
    end
end

-- ---------------------------------------------------------------- window
local function createUi()
    local me = myInfo()
    local handlers = {
        on_send = send,
        on_map_centre = function()
            local lat, lon, elev, mgrs = mapCentre()
            if not lat then ui.status(tostring(lon)); return end
            ui.set_position(F.ddm(lat, lon), elev, (mgrs and (mgrs .. '  ') or '') .. string.format('%.0f ft', (elev or 0) * 3.28084))
            ui.status('Target = view centre ' .. F.ddm(lat, lon))
        end,
        on_refresh = function()
            local n = refreshRecipients()
            ui.status(n .. ' SADL recipient(s)')
        end,
        on_hide = function() lockKeyboard(false); ui.hide() end,
        on_use_pick = function(p)
            if not p then ui.status('Nothing to pick: place an F10 mark, or wait for a jet to send its SPI'); return end
            ui.set_position(F.ddm(p.lat, p.lon), p.alt_m, p.label)
            ui.status('Target = ' .. p.label .. '  ' .. F.ddm(p.lat, p.lon))
        end,
        on_focus = function(focused) lockKeyboard(focused) end,
        on_tgp_toggle = toggleTgp,
        on_tgp_klv = toggleKlv,
        on_tgp_display = tgpDisplay,
        on_tgp_address = tgpAddress,
        on_tgp_address_clear = tgpAddressClear,
        on_manual = readManual,
        on_manual_pdf = openManualPdf,
        on_report_bug = function() return openTools('report') end,
        on_updates = function() return openTools('updates') end,
        on_tab = function(tab) if tab == 'tgp' and ui then ui.set_tgp(tgpStatus()) end end,
    }
    ui = U.create(handlers, { x = cfg.window_x, y = cfg.window_y, callsign = cfg.callsign or me.name or 'JTAC',
                              idm_idents = C.IDM_IDENTS })
    -- For the in-game self-test (tests\selftest_hook.lua) and other hooks.
    ARMATAK_DL_COMPOSER = {
        ui = function() return ui end,
        handlers = handlers,
        state = function() return tasks, spis, marks end,
        refresh = function() return refreshRecipients() end,
        tgp_toggle = toggleTgp,
    }
    SHARED.composer = ARMATAK_DL_COMPOSER
    ui.window:addHotKeyCallback(cfg.hotkey, function()
        if ui.hidden then
            endWelcome()
            refreshRecipients()
            -- A pilot in a jet that can stream gets the TGP tab the first time.
            if not tgpTabSeen then
                tgpTabSeen = true
                local st = tgpStatus()
                if st.enabled ~= false and st.supported then ui.set_tab('tgp') end
            end
            ui.show()
            refreshTgp()
        else lockKeyboard(false); ui.hide() end
    end)
    if cfg.tgp_hotkey and cfg.tgp_hotkey ~= '' then
        ui.window:addHotKeyCallback(cfg.tgp_hotkey, function() pcall(toggleTgp) end)
    end
    startHelpCheck(DCS.getRealTime())
    if helpStatus then ui.set_help(helpStatus) end
    L(log.INFO, 'composer window ready, hotkey ' .. cfg.hotkey)
end

local cb = {}
local nextPoll = 0

function cb.onSimulationStart()
    sent, tasks, spis, marks = {}, {}, {}, {}
    nextSubscribe, nextBoard = 0, 0
    chatIndex = select(2, try(netcall, 'get_chat_history', 0)) or 0
    pcall(armWelcome)
end

function cb.onSimulationFrame()
    if not ui then
        local ok, err = pcall(createUi)
        if not ok then L(log.ERROR, 'window failed: ' .. tostring(err)); cb.onSimulationFrame = function() end; return end
    end
    local now = DCS.getRealTime()
    if now < nextPoll then return end
    nextPoll = now + 0.25
    -- timed with the gateway's clock, for its 60 s "tick time" log line
    local gw = SHARED.gateway
    local t0 = gw and gw.now_us and gw.now_us()
    pcall(pollChat, now)
    pcall(ownSpi, now)
    pcall(pollHelp, now)
    stepWelcome(now)
    if now >= nextSubscribe then nextSubscribe = now + (cfg.subscribe_s or 120); pcall(subscribe, now) end
    if now >= nextBoard then nextBoard = now + 1; pcall(refreshBoard, now); pcall(refreshTgp) end
    if t0 then
        local t1 = gw.now_us()
        if t1 and gw.tick_note then gw.tick_note('composer', t1 - t0) end
    end
end

function cb.onChatMessage(message, from)
    if not K.is_envelope(message) then return end
    local name = try(netcall, 'get_player_info', from, 'name') or tostring(from)
    pcall(onChatLine, name, message, DCS.getRealTime())
end

function cb.onSimulationStop()
    lockKeyboard(false)
    endWelcome()
    if ui then pcall(ui.hide) end
end

DCS.setUserCallbacks(cb)
L(log.INFO, 'composer hook armed')
