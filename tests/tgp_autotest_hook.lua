-- Unattended TGP stream test (no one at the keyboard). Tested 2026-12-22 on the
-- one-click launcher: DCS -> hidden screen -> MediaMTX lease -> TABTAK "Watch video".
--
-- Use:
--   1. Copy this file to Saved Games\DCS\Scripts\Hooks\zz_tgp_autotest_hook.lua.
--   2. Create Saved Games\DCS\tgp_autotest.enable. Optional key=value lines:
--        miz=<full path>   default Saved Games\DCS\Missions\sadl_test_airstart.miz
--        unit=<unitId>     default 1 (the A-10C II slot of that mission)
--        side=<1|2>        default 2 (blue)
--        tgp=1             A-10C II: set the pod to A-G (right MFCD OSB 2) at ag_at
--        ag_at=<seconds>   default 90: the air-start pod ignores mode presses until it
--                          has warmed up (CCD shows XXXXX), about 75-90 s after spawn.
--                          OSB 3 is STBY and OSB 1 opens the CNTL page: press OSB 2 once.
--   3. Set tgp_video.autostart = true in Saved Games\DCS\Config\ArmaTAK-SADL.lua.
--   4. Start DCS with the "DCS - TGP stream" desktop shortcut.
-- From the main menu the hook starts a private local multiplayer server with the
-- mission, takes slot `unit`, unpauses, opens the ArmaTAK window on the TGP VIDEO
-- tab and writes Logs\tgp_autotest.log (stream status every 15 s). It does not
-- exit DCS: close it when done (the launcher then puts the display settings back).
-- The air-start jet has no pilot and crashes about 5 min in.
-- To hide DCS's multiplayer "Do you know..." popup for the run, set
-- ["hideNewFlowPopupMenuAnnouncement"] = true in Saved Games\DCS\MissionEditor\settings.lua
-- beforehand (hooks run in their own Lua state and cannot change it).
-- Afterwards remove the hook and tgp_autotest.enable, and set autostart back.
local lfs = require('lfs')
local WD = lfs.writedir()
local f = io.open(WD .. 'tgp_autotest.enable', 'r')
if not f then return end
local cfg = {}
for line in f:lines() do local k, v = line:match('^%s*([%w_]+)%s*=%s*(.-)%s*$'); if k then cfg[k] = v end end
f:close()
cfg.miz = cfg.miz or (WD .. 'Missions\\sadl_test_airstart.miz')
cfg.unit = cfg.unit or '1'
local logf = io.open(WD .. 'Logs\\tgp_autotest.log', 'w')
local function L(fmt, ...)
    local ok, s = pcall(string.format, fmt, ...)
    if logf then logf:write(os.date('%H:%M:%S '), ok and s or fmt, '\n'); logf:flush() end
end
L('armed: miz=%s unit=%s tgp=%s', tostring(cfg.miz), tostring(cfg.unit), tostring(cfg.tgp))

-- runs in the cockpit (export) Lua state
local function cockpit(code)
    local ok, r = pcall(net.dostring_in, 'export', code)
    L('export: %s -> %s %s', code, tostring(ok), tostring(r))
end

local cb, menuT0, started, t0, done = {}, nil, false, nil, {}
local function startServer()
    local s = net.get_default_server_settings()
    s.name = 'tgp test ' .. os.time()
    s.password = 'tgp' .. math.random(100000, 999999)
    s.isPublic = false
    s.missionList = { cfg.miz }
    s.listStartIndex = 1
    s.listShuffle = false
    s.listLoop = false
    s.maxPlayers = 2
    local ok, res = pcall(net.start_server, s)
    L('start_server -> %s %s', tostring(ok), tostring(res))
end
function cb.onMissionLoadEnd() L('mission loaded') end
function cb.onSimulationStart()
    t0 = DCS.getRealTime()
    local ok, r = pcall(net.force_player_slot, net.get_my_player_id(), tonumber(cfg.side or '2'), cfg.unit)
    L('force_player_slot(%s) -> %s %s', tostring(cfg.unit), tostring(ok), tostring(r))
    local okS, s = pcall(net.spawn_player); L('net.spawn_player -> %s %s', tostring(okS), tostring(s))
end
local function at(key, cond, fn) if cond and not done[key] then done[key] = true; local ok, e = pcall(fn); if not ok then L('%s failed: %s', key, tostring(e)) end end end
function cb.onSimulationFrame()
    if not t0 then
        -- DCS calls onSimulationFrame in the main menu too: start from there
        local now = os.time(); menuT0 = menuT0 or now
        if not started and now - menuT0 > 20 then started = true; startServer() end
        return
    end
    local t = DCS.getRealTime() - t0
    if t > 8 and DCS.getPause() and (done.unpause or 0) < 5 and DCS.getRealTime() - (done.unpauseAt or 0) > 5 then
        done.unpause = (done.unpause or 0) + 1; done.unpauseAt = DCS.getRealTime()
        pcall(net.spawn_player)
        local ok, e = pcall(DCS.setPause, false)
        L('unpause try %d -> %s %s, paused now %s', done.unpause, tostring(ok), tostring(e), tostring(DCS.getPause()))
    end
    at('unit', t > 12, function() L('player unit=%s', tostring(DCS.getPlayerUnit())) end)
    if cfg.tgp == '1' then
        -- A-10C II: right MFCD = device 3, OSB n = command 3000 + n, button arg 325 + n
        local s = tonumber(cfg.ag_at or '90')
        local A = 'GetDevice(0):get_argument_value(327)'
        at('ag_down', t > s, function() L('TGP A-G (right MFCD OSB 2)'); cockpit('GetDevice(3):performClickableAction(3002, 1); return ' .. A) end)
        at('ag_up', t > s + 0.4, function() cockpit('GetDevice(3):performClickableAction(3002, 0); return ' .. A) end)
    end
    at('ui', t > 25, function()
        local SH = package.loaded.armatak_dl_shared or {}
        local C = SH.composer
        local ui = C and C.ui()
        if ui then ui.show(); ui.set_tab('tgp') end
        L('ArmaTAK window on tab %s', tostring(ui and ui.tab))
    end)
    if t > 30 and (done.st or 0) < t - 15 then
        done.st = t
        local ok, e = pcall(function()
            local gw = (package.loaded.armatak_dl_shared or {}).gateway
            local st = gw and gw.tgp_status and gw.tgp_status()
            L('tgp status t=%d: streaming=%s seconds=%s dead=%s', t, tostring(st and st.streaming), tostring(st and st.seconds), tostring(st and st.dead))
        end)
        if not ok then L('status err %s', tostring(e)) end
    end
end
DCS.setUserCallbacks(cb)
