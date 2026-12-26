-- In-game self-test for the composer / JTAC client and the gateway.
-- Install as Saved Games\DCS\Scripts\Hooks\zz_armatak_selftest_hook.lua and
-- create Saved Games\DCS\armatak_selftest.enable (its first line may name a
-- mission .miz in Saved Games\DCS\Missions; default sadl_test_airstart.miz,
-- player in an A-10C II). Then start DCS. The hook:
--   1. starts that mission from the main menu,
--   2. ~25 s into the mission opens the composer and sends, to the own jet:
--      TEXT, a TGT/MSN with a J12.0 LAB override and a 9-LINE (target = view centre),
--   3. takes screenshots, writes Logs\armatak_selftest.log, and
--   4. exits DCS (delete the .enable file to stop it running again).
-- Nothing runs without the .enable file.
local lfs = require('lfs')
local WD = lfs.writedir()
local flag = io.open(WD .. 'armatak_selftest.enable', 'r')
if not flag then return end
local mizName = (flag:read('*l') or ''):match('^%s*(.-)%s*$')
flag:close()
if mizName == '' then mizName = 'sadl_test_airstart.miz' end

local logf = io.open(WD .. 'Logs\\armatak_selftest.log', 'w')
local function L(fmt, ...)
    local ok, s = pcall(string.format, fmt, ...)
    if logf then logf:write(os.date('%H:%M:%S '), ok and s or fmt, '\n'); logf:flush() end
end
local results = {}
local function check(name, cond, detail)
    results[#results + 1] = { name = name, ok = cond and true or false }
    L('%s %s%s', cond and 'PASS' or 'FAIL', name, detail ~= nil and (': ' .. tostring(detail)) or '')
end

-- 1. start the mission from the main menu. DCS calls onSimulationFrame in the
-- menu too (before any onSimulationStart), so that drives the start; the
-- UpdateManager hook did not fire in the menu on 2026-12-08.
local started = false
local menuT0 = nil
local function startMission()
    if started then return end
    local now = os.time()
    menuT0 = menuT0 or now
    if now - menuT0 < 15 then return end   -- let the main menu settle
    started = true
    local path = WD .. 'Missions\\' .. mizName
    L('starting %s', path)
    -- Hooks cannot require the mission editor modules (DcsWeb is missing in
    -- their environment), so this usually fails: then load the mission by hand.
    local ok, err = pcall(function()
        local MissionModule = require('me_mission')
        MissionModule.play({ file = path, command = '--training' }, 'training', '', true, nil, true)
    end)
    L('start mission -> %s %s', tostring(ok), tostring(err))
end

-- 2-4. in the mission
local cb = {}
local t0, step = nil, 0
local function lines(ui) return table.concat(ui.lines or {}, ' || ') end

function cb.onSimulationStart() t0 = DCS.getRealTime(); step = 0; L('simulation start, unit %s', tostring(DCS.getPlayerUnit())) end

function cb.onSimulationFrame()
    if not t0 then pcall(startMission); return end
    local t = DCS.getRealTime() - t0
    local SH = package.loaded.armatak_dl_shared or {}
    local C = SH.composer
    local ok, err = pcall(function()
        if step == 0 and t > 25 then
            step = 1
            check('gateway API present', SH.gateway ~= nil)
            check('composer API present', C ~= nil)
            if not C then step = 4; return end
            local ui = C.ui()
            check('composer window built', ui ~= nil and ui.window ~= nil)
            local n = C.refresh()
            ui.show()
            check('own jet listed first', n >= 1 and ui.recipients[1] and ui.recipients[1].loopback == true,
                ui.recipients[1] and ui.recipients[1].label)
            ui.set_kind('text')
            ui.edits.text:setText('SELFTEST TEXT/LINE TWO')
            C.handlers.on_send(ui.form())
        elseif step == 1 and t > 30 then
            step = 2
            local ui = C.ui()
            check('text delivered', lines(ui):find('TEXT "SELFTEST TEXT" %-> .-: DELIVERED') ~= nil, lines(ui))
            C.handlers.on_map_centre()
            check('map centre filled target', ui.edits.coords:getText() ~= '', ui.edits.coords:getText() .. ' / ' .. lines(ui))
            ui.set_kind('mission')
            ui.edits.text:setText('SELFTEST MSN')
            ui.edits.j12:setText('8=69')
            C.handlers.on_send(ui.form())
            DCS.makeScreenShot('armatak_selftest_1')
        elseif step == 2 and t > 36 then
            step = 3
            local ui = C.ui()
            check('mission delivered', lines(ui):find('MSN ASSIGN %-> .-: DELIVERED') ~= nil, lines(ui))
            ui.set_kind('nine_line')
            ui.edits.ip:setText('HAMMER'); ui.edits.heading:setText('69'); ui.edits.distance:setText('5')
            ui.edits.description:setText('SELFTEST 2 BTR'); ui.edits.laser:setText('1688')
            ui.edits.friendly:setText('S 800'); ui.edits.egress:setText('WEST 270')
            C.handlers.on_send(ui.form())
        elseif step == 3 and t > 42 then
            step = 4
            local ui = C.ui()
            check('9-line delivered', lines(ui):find('9%-LINE SELFTEST 2 BTR %-> .-: DELIVERED') ~= nil, lines(ui))
            check('board shows tasks', (ui.edits.board:getText() or ''):find('SELFTEST 2 BTR', 1, true) ~= nil, ui.edits.board:getText())
            DCS.makeScreenShot('armatak_selftest_2')
        elseif step == 4 and t > 48 then
            step = 5
            local okN, fails = 0, 0
            for _, r in ipairs(results) do if r.ok then okN = okN + 1 else fails = fails + 1 end end
            L('RESULT %d passed, %d failed', okN, fails)
            if logf then logf:close(); logf = nil end
            DCS.exitProcess()
        end
    end)
    if not ok then L('ERROR step %d: %s', step, tostring(err)); step = 4 end
end

DCS.setUserCallbacks(cb)
L('selftest hook armed, mission %s', mizName)
