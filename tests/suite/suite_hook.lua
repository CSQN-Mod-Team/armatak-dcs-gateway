-- In-game half of the gateway test suite (tests\suite\Run-Suite.ps1 drives it;
-- see tests\suite\README.md). Does nothing unless Saved Games\DCS\armatak_suite.enable
-- exists. Lines of that file, key=value:
--   miz=<full path>    mission to host (tests\suite\armatak_suite.miz)
--   unit=<unitId>      slot to take
--   side=<1|2>         default 2 (blue)
--   settle=<seconds>   mission time before the first send (default 45: a Link 16
--                      jet is found by its first own PPLI)
--   max=<seconds>      real time after which the hook exits DCS (default 600)
-- From the main menu it hosts a private local multiplayer server with the mission,
-- takes the slot, then drives the composer window against the player's own jet.
-- Everything goes to Logs\armatak_suite.log, one line each:
--   CHECK <id> PASS|FAIL|INFO <detail>
--   PHASE <name>          (the runner waits for these)
-- After its own steps it logs "PHASE external" and obeys commands the runner
-- appends to Saved Games\DCS\armatak_suite.cmd, one per line:
--   shot <name>           screenshot
--   click <device> <command> <value>   cockpit performClickableAction (export state)
--   apause | pos          toggle Active Pause; log the jet's lat, lon and height
--   tgp on|off|status     TGP video stream: start, stop, log its status
--   addr show|focus|read|save <rtsp address>|clear   the TGP VIDEO tab's stream address box
--   track <tn> | inject <raw text>   A-10C SADL probes (see --probe)
--   lines                 dump the composer status lines
--   exit                  close DCS
local lfs = require('lfs')
local WD = lfs.writedir()
local f = io.open(WD .. 'armatak_suite.enable', 'r')
if not f then return end
local cfg = {}
for line in f:lines() do local k, v = line:match('^%s*([%w_]+)%s*=%s*(.-)%s*$'); if k then cfg[k] = v end end
f:close()
local SETTLE = tonumber(cfg.settle or '45')
local MAXS = tonumber(cfg.max or '600')
local logf = io.open(WD .. 'Logs\\armatak_suite.log', 'w')
local function L(fmt, ...)
    local ok, s = pcall(string.format, fmt, ...)
    if logf then logf:write(os.date('%H:%M:%S '), ok and s or fmt, '\n'); logf:flush() end
end
local function check(id, state, detail)
    if state == true then state = 'PASS' elseif state == false or state == nil then state = 'FAIL' end
    L('CHECK %s %s %s', id, state, tostring(detail == nil and '' or detail):gsub('[\r\n]+', ' | '))
end
L('armed: miz=%s unit=%s', tostring(cfg.miz), tostring(cfg.unit))

local function SH() return package.loaded.armatak_dl_shared or {} end
local function C() return SH().composer end
local function lines(ui) return table.concat((ui and ui.lines) or {}, ' || ') end
-- the newest status line that names `what` and its verdict
local function verdict(ui, what)
    for _, l in ipairs((ui and ui.lines) or {}) do
        if l:find(what, 1, true) and (l:find('DELIVERED', 1, true) or l:find('REJECTED', 1, true)) then
            return l:find('DELIVERED', 1, true) ~= nil, l
        end
    end
    return nil, 'no status line for ' .. what .. ' in: ' .. lines(ui)
end
local function fill9(ui, desc)
    C().handlers.on_map_centre()
    ui.set_kind('nine_line')
    ui.edits.ip:setText('HAMMER'); ui.edits.heading:setText('045'); ui.edits.distance:setText('4')
    ui.edits.description:setText(desc); ui.edits.laser:setText('1688')
    ui.edits.friendly:setText('S 800'); ui.edits.egress:setText('WEST 270')
end

-- steps: { seconds after the previous step, function(ui, type) }
local STEPS = {}
local function step(after, fn) STEPS[#STEPS + 1] = { after, fn } end
local function build(ty)
    local a10, apache = ty == 'A-10C_2', ty == 'AH-64D_BLK_II'
    step(0, function(ui)
        check('gateway_api', SH().gateway ~= nil)
        check('composer_window', ui ~= nil and ui.window ~= nil)
        local n = C().refresh(); ui.show()
        local r = ui.recipients[1]
        check('own_jet_listed', n >= 1 and r ~= nil and r.loopback == true,
            string.format('%s link=%s', tostring(r and r.label), tostring(r and r.link)))
    end)
    step(4, function(ui)
        fill9(ui, 'SUITE 2 BTR')
        check('map_centre_target', ui.edits.coords:getText() ~= '', ui.edits.coords:getText())
        C().handlers.on_send(ui.form())
    end)
    step(10, function(ui)
        check('composer_9line', verdict(ui, '9-LINE SUITE 2 BTR'))
        pcall(DCS.makeScreenShot, 'suite_' .. ty .. '_9line')
        ui.set_kind('text'); ui.edits.text:setText('SUITE TEXT/LINE TWO')
        C().handlers.on_send(ui.form())
    end)
    step(8, function(ui)
        local ok, l = verdict(ui, 'TEXT "SUITE TEXT"')
        -- free text is a SADL / IDM feature; the Link 16 jets refuse it by design
        if a10 or apache then check('composer_text', ok, l)
        else check('composer_text_refused', ok == false and 'PASS' or 'FAIL', l) end
        C().handlers.on_map_centre()
        ui.set_kind('point'); ui.edits.text:setText('P1'); ui.edits.point_id:setText('P1')
        C().handlers.on_send(ui.form())
    end)
    step(8, function(ui)
        check('composer_point', verdict(ui, 'POINT P1'))
        pcall(DCS.makeScreenShot, 'suite_' .. ty .. '_point')
    end)
    if a10 then
        step(2, function(ui)
            C().handlers.on_map_centre()
            ui.set_kind('mission'); ui.edits.text:setText('SUITE MSN'); ui.edits.j12:setText('8=69')
            C().handlers.on_send(ui.form())
        end)
        step(8, function(ui)
            check('composer_mission', verdict(ui, 'MSN ASSIGN'))
            check('task_board', (ui.edits.board:getText() or ''):find('SUITE 2 BTR', 1, true) ~= nil, ui.edits.board:getText())
        end)
    end
    if apache then
        for _, ident in ipairs({ 'FU', 'CP', 'ZU', 'BP:cm' }) do
            step(6, function(ui)
                ui.set_kind('idm_point')
                for _ = 1, #(ui.idents or {}) do
                    if ui.idents[ui.identIdx] == ident then break end
                    ui.cycle_ident(1)
                end
                C().handlers.on_map_centre()
                ui.pendingIdent = ui.idents[ui.identIdx]
                C().handlers.on_send(ui.form())
            end)
            step(6, function(ui)
                local picked = ui.pendingIdent == ident
                local ok, l = verdict(ui, 'DELIVERED')
                check('apache_point_' .. ident:gsub('%W', '_'), picked and ok, (picked and '' or 'ident not offered; ') .. tostring((ui.lines or {})[1]))
            end)
        end
        step(2, function() pcall(DCS.makeScreenShot, 'suite_' .. ty .. '_points') end)
    end
    step(2, function(ui)
        local st = SH().gateway and SH().gateway.tgp_status and SH().gateway.tgp_status()
        check('tgp_status', 'INFO', st and string.format('enabled=%s supported=%s streaming=%s why=%s', tostring(st.enabled),
            tostring(st.supported), tostring(st.streaming), tostring(st.why)) or 'no tgp_status')
        for i, l in ipairs(ui.lines or {}) do L('LINE %d %s', i, tostring(l)) end
        L('PHASE external')
    end)
end

-- commands from the runner
local cmdPos, cmdAt, cmdWhy, cmdSeen = 0, 0, nil, false
local function commands()
    -- twice a second: the runner cannot append while this has the file open
    local now = DCS.getRealTime()
    if now - cmdAt < 0.5 then return end
    cmdAt = now
    local fh, why = io.open(WD .. 'armatak_suite.cmd', 'r')
    if not fh then
        if tostring(why) ~= cmdWhy then cmdWhy = tostring(why); L('CMD file not open: %s', cmdWhy) end
        return
    end
    if not cmdSeen then cmdSeen = true; L('CMD file opened') end
    -- DCS's file objects have no seek: count the lines already done instead
    local n = 0
    for line in fh:lines() do
      n = n + 1
      if n > cmdPos then
        cmdPos = n
        local w = {}
        for x in line:gmatch('%S+') do w[#w + 1] = x end
        if w[1] == 'shot' then pcall(DCS.makeScreenShot, 'suite_' .. tostring(w[2])); L('CMD shot %s', tostring(w[2]))
        elseif w[1] == 'click' then
            local code = string.format('GetDevice(%d):performClickableAction(%d, %s); return "ok"', tonumber(w[2]), tonumber(w[3]), tostring(tonumber(w[4])))
            local ok, r = pcall(net.dostring_in, 'export', code)
            L('CMD click %s %s %s -> %s %s', tostring(w[2]), tostring(w[3]), tostring(w[4]), tostring(ok), tostring(r))
        elseif w[1] == 'apause' then
            -- Active Pause (iCommandActivePauseOnOff): the jet holds still while the cockpit keeps running
            local ok, r = pcall(net.dostring_in, 'export', 'LoSetCommand(816); return "ok"')
            L('CMD apause -> %s %s', tostring(ok), tostring(r))
        elseif w[1] == 'pos' then
            local ok, r = pcall(net.dostring_in, 'export', 'local d = LoGetSelfData(); local p = d and d.LatLongAlt; return p and string.format("%.6f %.6f %.1f", p.Lat, p.Long, p.Alt) or "none"')
            L('POS %s %s', tostring(ok), tostring(r))
        elseif w[1] == 'tgp' then
            local gw = SH().gateway
            if w[2] == 'on' or w[2] == 'off' then
                local ok, a, b = pcall(gw.tgp_set, w[2] == 'on')
                L('CMD tgp %s -> %s %s %s', w[2], tostring(ok), tostring(a), tostring(b))
            else
                local ok, st = pcall(gw.tgp_status)
                st = ok and type(st) == 'table' and st or { why = tostring(st) }
                local ui = C() and C().ui()
                local shown = ui and ui.tgpState and ui.tgpState.getText and ui.tgpState:getText() or nil
                L('TGP enabled=%s supported=%s streaming=%s seconds=%s dead=%s retrying=%s shown=[%s] why=%s', tostring(st.enabled), tostring(st.supported),
                    tostring(st.streaming), tostring(st.seconds), tostring(st.dead), tostring(st.retrying), tostring(shown), tostring(st.why))
            end
        elseif w[1] == 'addr' then
            -- the TGP VIDEO tab's own stream address: look, SAVE ADDRESS, CLEAR, paste
            local comp = C()
            local ui = comp and comp.ui()
            local gw = SH().gateway or {}
            local function addr()
                local ok, st = pcall(gw.tgp_status or function() end)
                local a = ok and type(st) == 'table' and st.address or nil
                return type(a) == 'table' and ('from=' .. tostring(a.from)) or tostring(a)
            end
            if not ui then L('ADDR %s FAIL no composer window', tostring(w[2]))
            elseif w[2] == 'show' then
                ui.show(); ui.set_tab('tgp')
                L('ADDR show box=%s viewer=%s save=%s clear=%s address=%s', tostring(ui.tgpAddr ~= nil), tostring(ui.tgpViewer ~= nil),
                    tostring(ui.tgpSave ~= nil), tostring(ui.tgpClear ~= nil), addr())
            elseif w[2] == 'focus' then
                ui.tgpAddr:setText('')
                local ok, e = pcall(function() ui.tgpAddr:setFocused(true) end)
                L('ADDR focus %s %s', tostring(ok), tostring(e))
            elseif w[2] == 'read' then
                L('ADDR read [%s]', tostring(ui.tgpAddr:getText()))
            elseif w[2] == 'save' then
                -- what the SAVE ADDRESS button does
                ui.tgpAddr:setText(tostring(w[3]))
                local ok, note = comp.handlers.on_tgp_address(ui.tgpAddr:getText() or '', '')
                ui.tgpAddrNote:setText(note or '')
                if ok then ui.tgpAddr:setText('') end
                L('ADDR save %s note=[%s] address=%s', tostring(ok), tostring(note), addr())
            elseif w[2] == 'clear' then
                local ok, note = comp.handlers.on_tgp_address_clear()
                ui.tgpAddrNote:setText(note or '')
                L('ADDR clear %s note=[%s] address=%s', tostring(ok), tostring(note), addr())
            end
        elseif w[1] == 'track' or w[1] == 'inject' then
            -- A-10C SADL probes: is this TN a track / a TAD symbol, and inject one raw datalink text
            local okN, N = pcall(require, 'armatak_sadl')
            if not okN or type(N) ~= 'table' then L('PROBE %s FAIL no armatak_sadl', w[1])
            elseif w[1] == 'track' then
                local t, why = N.track(tostring(w[2]))
                L('PROBE track %s %s', tostring(w[2]), t and string.format('store=%s id=%s tad=%s by=%s %s', tostring(t.store), tostring(t.id), tostring(t.tad), tostring(t.by), tostring(t.detail)) or ('failed: ' .. tostring(why)))
            else
                local ok, e = N.inject(tostring(w[2]))
                L('PROBE inject %s %s %s', tostring(w[2]), tostring(ok), tostring(e))
            end
        elseif w[1] == 'lines' then
            local ui = C() and C().ui()
            for i, l in ipairs((ui and ui.lines) or {}) do L('LINE %d %s', i, tostring(l)) end
            L('CMD lines done')
        elseif w[1] == 'exit' then
            L('PHASE exit'); if logf then logf:close(); logf = nil end
            fh:close()
            DCS.exitProcess()
            return
        end
      end
    end
    fh:close()
end

local cmdErr
local function poll()
    local ok, e = pcall(commands)
    if not ok and tostring(e) ~= cmdErr then cmdErr = tostring(e); L('CMD error %s', cmdErr) end
end

local cb, menuT0, started, rt0, t0, idx, nextAt, done, ty = {}, nil, false, nil, nil, 0, 0, {}, nil
local function startServer()
    local s = net.get_default_server_settings()
    s.name = 'armatak suite ' .. os.time()
    s.password = 'suite' .. math.random(100000, 999999)
    s.isPublic = false
    s.missionList = { cfg.miz }
    s.listStartIndex = 1
    s.listShuffle = false
    s.listLoop = false
    s.maxPlayers = 2
    local ok, res = pcall(net.start_server, s)
    L('start_server -> %s %s', tostring(ok), tostring(res))
end
function cb.onMissionLoadEnd() L('PHASE mission_loaded') end
function cb.onSimulationStart()
    rt0 = DCS.getRealTime()
    local ok, r = pcall(net.force_player_slot, net.get_my_player_id(), tonumber(cfg.side or '2'), cfg.unit or '1')
    L('force_player_slot(%s) -> %s %s', tostring(cfg.unit), tostring(ok), tostring(r))
    local okS, s = pcall(net.spawn_player); L('net.spawn_player -> %s %s', tostring(okS), tostring(s))
end
function cb.onSimulationFrame()
    if not rt0 then
        -- DCS calls onSimulationFrame in the main menu too: start from there
        local now = os.time(); menuT0 = menuT0 or now
        if not started and now - menuT0 > 20 then started = true; startServer() end
        if started and now - menuT0 > MAXS then L('PHASE timeout (mission never started)'); if logf then logf:close(); logf = nil end; DCS.exitProcess() end
        return
    end
    local rt = DCS.getRealTime() - rt0
    if rt > MAXS and not done.exit then done.exit = true; L('PHASE timeout'); if logf then logf:close(); logf = nil end; DCS.exitProcess(); return end
    if rt > 8 and DCS.getPause() and (done.unpause or 0) < 6 and rt - (done.unpauseAt or 0) > 5 then
        done.unpause = (done.unpause or 0) + 1; done.unpauseAt = rt
        pcall(net.spawn_player)
        local ok, e = pcall(DCS.setPause, false)
        L('unpause try %d -> %s %s', done.unpause, tostring(ok), tostring(e))
    end
    local mt = DCS.getModelTime()
    if mt <= 0 then return end
    if not t0 then
        local unit = DCS.getPlayerUnit()
        if not unit or unit == '' then
            if rt > 120 and not done.nounit then done.nounit = true; check('spawned', false, 'no player unit 120 s after the mission started'); L('PHASE external') end
            if done.nounit then poll() end
            return
        end
        t0 = mt; ty = DCS.getPlayerUnitType and DCS.getPlayerUnitType() or '?'
        check('spawned', true, string.format('unit %s type %s', tostring(unit), tostring(ty)))
        L('PHASE in_cockpit %s', tostring(ty))
        build(ty)
        nextAt = mt + SETTLE
        return
    end
    if cfg.autopilot == '1' and ty == 'A-10C_2' and mt > t0 + 1 and (done.ap or 0) < 6 and mt > (done.apAt or 0) + ((done.ap or 0) == 5 and 30 or 1) then
        -- nobody flies the jet: LASTE autopilot, ALT/HDG, so a long run does not end in the ground
        done.ap = (done.ap or 0) + 1; done.apAt = mt
        -- first the throttles (with no stick or throttle held the jet sinks), then, once it has speed, ALT/HDG hold
        local code = ({ 'LoSetCommand(2004, -0.8)', 'LoSetCommand(2004, -0.8)', 'GetDevice(38):performClickableAction(3001, 0)', 'GetDevice(38):performClickableAction(3002, 1)', 'GetDevice(38):performClickableAction(3002, 0)', 'LoSetCommand(2004, -0.8)' })[done.ap]
        code = code .. '; local d = LoGetSelfData(); local p = d and d.LatLongAlt; local e = LoGetEngineInfo and LoGetEngineInfo(); return string.format("alt %.0f ias %.0f vs %.1f rpm %s", p and p.Alt or -1, (LoGetIndicatedAirSpeed() or 0), (LoGetVerticalVelocity() or 0), tostring(e and e.RPM and e.RPM.left))'
        local ok, r = pcall(net.dostring_in, 'export', code)
        L('AUTOPILOT step %d -> %s %s', done.ap, tostring(ok), tostring(r))
    end
    if idx >= #STEPS then poll(); return end
    if mt < nextAt then return end
    local comp = C()
    if not comp then check('composer_api', false, 'package.loaded.armatak_dl_shared.composer missing'); idx = #STEPS; L('PHASE external'); return end
    idx = idx + 1
    local ok, e = pcall(STEPS[idx][2], comp.ui())
    if not ok then check('step_' .. idx, false, e) end
    nextAt = mt + (STEPS[idx + 1] and STEPS[idx + 1][1] or 0)
end
DCS.setUserCallbacks(cb)
