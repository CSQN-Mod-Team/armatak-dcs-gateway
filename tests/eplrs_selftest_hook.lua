-- Unattended in-game test of the JTAC PPLI (EPLRS) injection. Does nothing
-- unless Saved Games\DCS\eplrs_test.enable exists (lines key=value:
-- miz=<full path>, unit=<unitId>, side=<2 blue>, secs=<seconds in mission>).
-- Install as Saved Games\DCS\Scripts\Hooks\zz_eplrs_selftest_hook.lua.
-- From the main menu it starts a local MP server with the mission, takes the
-- slot, takes screenshots, logs to Logs\eplrs_selftest.log and exits DCS.
-- Run tests\fake_jtac.py --near-ownship 8000 alongside it for the JTAC.
local lfs = require('lfs')
local WD = lfs.writedir()
local f = io.open(WD .. 'eplrs_test.enable', 'r')
if not f then return end
local cfg = {}
for line in f:lines() do
    local k, v = line:match('^%s*([%w_]+)%s*=%s*(.-)%s*$')
    if k then cfg[k] = v end
end
f:close()
local SECS = tonumber(cfg.secs or '150')
local logf = io.open(WD .. 'Logs\\eplrs_selftest.log', 'w')
local function L(fmt, ...)
    local ok, s = pcall(string.format, fmt, ...)
    if logf then logf:write(os.date('%H:%M:%S '), ok and s or fmt, '\n'); logf:flush() end
end

local cb, menuT0, started, t0, rt0, done = {}, nil, false, nil, 0, {}
local function startServer()
    local s = net.get_default_server_settings()
    s.name = 'eplrs test ' .. os.time()
    s.password = 'eplrs' .. math.random(100000, 999999)
    s.isPublic = false
    s.missionList = { cfg.miz }
    s.listStartIndex = 1
    s.listShuffle = false
    s.listLoop = false
    s.maxPlayers = 4
    local ok, res = pcall(net.start_server, s)
    L('start_server(%s) -> %s %s', cfg.miz, tostring(ok), tostring(res))
end

function cb.onMissionLoadEnd() L('mission loaded') end
function cb.onSimulationStart()
    t0 = DCS.getModelTime(); rt0 = DCS.getRealTime()
    local ok, r = pcall(net.force_player_slot, net.get_my_player_id(), tonumber(cfg.side or '2'), cfg.unit or '1')
    L('force_player_slot -> %s %s', tostring(ok), tostring(r))
    local okE, e = pcall(function() require('MultiplayerSelectRole').onEsc() end)
    L('MultiplayerSelectRole.onEsc -> %s %s', tostring(okE), tostring(e))
    if not okE then local okS, s = pcall(net.spawn_player); L('net.spawn_player -> %s %s', tostring(okS), tostring(s)) end
end
function cb.onSimulationFrame()
    if not t0 then
        local now = os.time(); menuT0 = menuT0 or now
        if not started and now - menuT0 > 20 then started = true; startServer() end
        return
    end
    local t = DCS.getModelTime() - t0
    if DCS.getRealTime() - rt0 > 600 then t = SECS + 1 end
    if t > 5 and not done.slot then done.slot = true; L('player unit=%s', tostring(DCS.getPlayerUnit())) end
    for _, s in ipairs({ 45, 90, 130 }) do
        if t > s and not done['shot' .. s] then done['shot' .. s] = true; DCS.makeScreenShot('eplrs_t' .. s); L('screenshot t%d', s) end
    end
    if t > SECS and not done.exit then
        done.exit = true
        L('done; exiting')
        if logf then logf:close(); logf = nil end
        DCS.exitProcess()
    end
end
DCS.setUserCallbacks(cb)
L('eplrs self-test armed: miz=%s unit=%s secs=%d', tostring(cfg.miz), tostring(cfg.unit), SECS)
