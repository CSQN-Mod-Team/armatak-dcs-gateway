-- JTAC PPLI (EPLRS): K05.01 text, which CoT events count, the tracker's
-- timing, the proxy spawner, the TAK protocol fields (real DLL) and the hook
-- (mocked DCS) injecting K05.01 from ATAK self-SA.
-- usage: lua_host.exe tests\test_eplrs.lua <repo-dir>
local root = arg[1] or '.'
package.path = root .. '\\lua\\?.lua;' .. package.path
package.cpath = root .. '\\out\\?.dll;' .. package.cpath
local EP = require('armatak_eplrs')
local EPX = require('armatak_eplrs_proxy')

local passed, failed = 0, 0
local function check(name, cond, detail)
    if cond then passed = passed + 1
    else failed = failed + 1; print('FAIL ' .. name .. (detail and (': ' .. tostring(detail)) or '')) end
end

-- ---------------------------------------------------------------- K05.01
-- Same layout as wRadio's packGroundPPLI (recon/pack_tracks_harness.cpp):
-- K05.01,SA,34,36.25000,1111.00000,2222,3333,11
local k = EP.k0501('0671', 41.6597165, 44.9741196, 500, 271.6, 2.5, 0)
check('k0501 layout', k == 'K05.01,0671,1640,41.65972,44.97412,272,5,0', k)
check('k0501 course wraps', EP.k0501('7001', 1, 2, 0, 359.7, 0, 0) == 'K05.01,7001,0,1.00000,2.00000,0,0,0')
check('k0501 southern/western', EP.k0501('7001', -33.5, -70.25, 10, 90, 0, 6) == 'K05.01,7001,33,-33.50000,-70.25000,90,0,6')
check('k0501 nil course/speed', EP.k0501('7001', 1, 2, nil, nil, nil) == 'K05.01,7001,0,1.00000,2.00000,0,0,0')
check('k0501 matches packer column count', select(2, k:gsub(',', '')) == 7)

local tn = EP.tn_for('ANDROID-0123456789abcdef', 7000)
check('tn 4 digits in base range', tn:match('^7%d%d%d$') ~= nil, tn)
check('tn stable', EP.tn_for('ANDROID-0123456789abcdef', 7000) == tn)
check('tn differs per uid', EP.tn_for('ANDROID-other', 7000) ~= tn)

-- ---------------------------------------------------------------- which events
local SA = '<event version="2.0" uid="ANDROID-0123456789abcdef" type="a-f-G-U-C" how="m-g">' ..
    '<point lat="41.6597165" lon="44.9741196" hae="500" ce="9" le="9"/><detail>' ..
    '<takv os="34" version="5.2" device="TAB" platform="ATAK-CIV"/><contact callsign="GEKKO" endpoint="*:-1:stcp"/>' ..
    '<__group role="Forward Observer" name="Cyan"/><track course="271.6" speed="2.5"/></detail></event>'
local r = EP.read(SA)
check('read callsign/role', r.callsign == 'GEKKO' and r.role == 'Forward Observer', r.role)
check('read client', r.client == true)
check('read track', r.course == 271.6 and r.speed == 2.5)

local tr = EP.new({})
local marker = '<event uid="m1" type="a-f-G-U-C" how="h-g-i-g-o"><point lat="1" lon="2" hae="0"/><detail><contact callsign="FRIENDLY 1"/></detail></event>'
local hostile = SA:gsub('a%-f%-G%-U%-C', 'a-h-G'):gsub('ANDROID%-0123456789abcdef', 'h1')
local air = SA:gsub('a%-f%-G%-U%-C', 'a-f-A'):gsub('ANDROID%-0123456789abcdef', 'a1')
local own = '<event uid="DCS-Hog_1-1" type="a-f-G"><point lat="1" lon="2" hae="0"/><detail><__group role="x"/></detail></event>'
check('marker is not a client', tr:reject(EP.read(marker)) == 'not a TAK client')
check('hostile rejected', tr:reject(EP.read(hostile)) == 'not friendly ground')
check('air rejected', tr:reject(EP.read(air)) == 'not friendly ground')
check('own output rejected', tr:reject(EP.read(own)) == 'own output')
check('self-SA taken', tr:reject(r) == nil)
check('friendly_ground takes markers', EP.new({ source = 'friendly_ground' }):reject(EP.read(marker)) == nil)
check('role filter', EP.new({ roles = { 'JTAC' } }):reject(r) == 'role Forward Observer')
check('role filter match', EP.new({ roles = { 'Forward Observer' } }):reject(r) == nil)
check('callsign filter', EP.new({ callsigns = { 'VIPER' } }):reject(r) == 'callsign GEKKO')
local noTrack = '<event uid="w1" type="a-f-G-U-C-I" how="h-e"><point lat="3" lon="4" hae="9999999.0"/><detail><contact callsign="W"/><__group role="Team Member" name="Cyan"/></detail></event>'
local rw = EP.read(noTrack)
check('unknown hae is 0', rw.hae == 0 and rw.course == nil and rw.client)

-- ---------------------------------------------------------------- tracker timing
local logs = {}
tr = EP.new({ interval = 5, stale_s = 30, log = function(s) logs[#logs + 1] = s end })
check('cot taken', tr:cot(SA, 100) ~= nil)
check('marker not taken', tr:cot(marker, 100) == nil)
local due = tr:due(100)
-- 500 m HAE is 484 m (1589 ft) above sea level here
check('due at once', #due == 1 and due[1].text == 'K05.01,' .. tn .. ',1589,41.65972,44.97412,272,5,0', due[1] and due[1].text)
check('not again before interval', #tr:due(103) == 0)
tr:cot(SA:gsub('41%.6597165', '41.6600000'), 104)
due = tr:due(105)
check('again after interval, new position', #due == 1 and due[1].text:find(',41.66000,', 1, true) ~= nil, due[1] and due[1].text)
check('logged TN', logs[1] and logs[1]:find('GEKKO', 1, true) and logs[1]:find(tn, 1, true))
check('kept while fresh', #tr:expire(130) == 0)
local gone = tr:expire(135)
check('stale dropped', #gone == 1 and #tr:list() == 0)
local fixed = EP.new({ tns = { GEKKO = '0777' } })
fixed:cot(SA, 0)
check('fixed TN', fixed:due(0)[1].text:find('^K05%.01,0777,') ~= nil)
local cap = EP.new({ max_clients = 1, source = 'friendly_ground' })
cap:cot(SA, 0); cap:cot(marker, 0)
check('client cap', #cap:list() == 1)

-- ---------------------------------------------------------------- TAK protocol (real DLL)
local N = require('armatak_sadl')
local function varint(n)
    local t = {}
    repeat
        local b = n % 128; n = math.floor(n / 128)
        t[#t + 1] = string.char(n > 0 and b + 128 or b)
    until n == 0
    return table.concat(t)
end
local function double(x)  -- IEEE 754, little endian
    local sign = 0
    if x < 0 then sign = 1; x = -x end
    local m, e = math.frexp(x)
    if x == 0 then m, e = 0, 0 else m = (m * 2 - 1) * 2 ^ 52; e = e + 1022 end
    local b = {}
    for i = 1, 6 do b[i] = m % 256; m = math.floor(m / 256) end
    b[7] = (e % 16) * 16 + m
    b[8] = sign * 128 + math.floor(e / 16)
    local s = ''
    for i = 1, 8 do s = s .. string.char(b[i]) end
    return s
end
local function fld(f, wt, body)
    if wt == 2 then return varint(f * 8 + 2) .. varint(#body) .. body end
    if wt == 1 then return varint(f * 8 + 1) .. body end
end
local detail = fld(1, 2, '<__group role="Forward Observer" name="Cyan"/>') ..
    fld(2, 2, fld(1, 2, '*:-1:stcp') .. fld(2, 2, 'GEKKO')) ..
    fld(3, 2, fld(1, 2, 'Cyan') .. fld(2, 2, 'Forward Observer')) ..
    fld(6, 2, fld(1, 2, 'TAB')) ..
    fld(7, 2, fld(1, 1, double(2.5)) .. fld(2, 1, double(271.6)))
local ev = fld(1, 2, 'a-f-G-U-C') .. fld(5, 2, 'ANDROID-0123456789abcdef') .. fld(9, 2, 'm-g') ..
    fld(10, 1, double(41.6597165)) .. fld(11, 1, double(44.9741196)) .. fld(12, 1, double(500)) ..
    fld(15, 2, detail)
local t, err = N.takproto_decode('\191\1\191' .. fld(2, 2, ev))
check('takproto decodes', t ~= nil, err)
check('takproto group/takv/track', t and t.group_role == 'Forward Observer' and t.group_name == 'Cyan' and t.takv == true
    and math.abs(t.speed - 2.5) < 1e-9 and math.abs(t.course - 271.6) < 1e-9,
    t and (tostring(t.group_role) .. ' ' .. tostring(t.takv) .. ' ' .. tostring(t.speed) .. ' ' .. tostring(t.course)))
local rt = t and EP.read(t)
check('takproto read', rt and rt.client and rt.callsign == 'GEKKO' and rt.role == 'Forward Observer' and rt.course and math.abs(rt.course - 271.6) < 1e-9)
local tt = EP.new({})
tt:cot(t, 0)
check('takproto K05.01', tt:due(0)[1].text == 'K05.01,' .. tn .. ',1589,41.65972,44.97412,272,5,0')
check('native track needs SADL', select(2, N.track('0101')) == 'no SADL')
check('native tap events empty', type(N.tap_events()) == 'table' and #N.tap_events() == 0)

-- ---------------------------------------------------------------- proxy
local code = EPX.spawn_code('ARMATAK EPLRS GEKKO 7123', 41.6597165, 44.9741196, 90, 91, EPX.config({}))
local f, perr = loadstring(code)
check('proxy code compiles', f ~= nil, perr)
-- run it against a fake mission environment
local added, cmds, destroyed = nil, {}, 0
local env = {
    coord = { LLtoLO = function(la, lo) return { x = la * 1000, y = 0, z = lo * 1000 } end },
    country = { id = { USA = 2 } },
    Group = { Category = { GROUND = 2 }, getByName = function(n)
        return { getController = function() return {
            setCommand = function(_, c) cmds[#cmds + 1] = c.id end,
            setOption = function(_, id, v) cmds[#cmds + 1] = 'opt' .. id .. '=' .. v end } end,
            destroy = function() destroyed = destroyed + 1 end }
    end },
    coalition = { addGroup = function(c, cat, gd) added = { c = c, cat = cat, gd = gd } end },
    AI = { Option = { Ground = { id = { ROE = 0 }, val = { ROE = { WEAPON_HOLD = 4 } } } } },
    pcall = pcall, math = math,
}
setfenv(f, env); f()
local u = added and added.gd.units[1]
check('proxy group added', added and added.c == 2 and added.cat == 2 and added.gd.name == 'ARMATAK EPLRS GEKKO 7123')
check('proxy unit', u and u.type == 'Hummer' and math.abs(u.x - 41659.7165) < 1e-6 and math.abs(u.y - 44974.1196) < 1e-6
    and math.abs(u.heading - math.pi / 2) < 1e-3)
local wt = added and added.gd.route.points[1].task.params.tasks[1]
check('proxy EPLRS action', wt and wt.id == 'WrappedAction' and wt.params.action.id == 'EPLRS'
    and wt.params.action.params.groupId == 91 and wt.params.action.params.value == true)
check('proxy commands', table.concat(cmds, ',') == 'EPLRS,SetInvisible,SetImmortal,opt0=4', table.concat(cmds, ','))
local rf = loadstring(EPX.remove_code('ARMATAK EPLRS GEKKO 7123')); setfenv(rf, env); rf()
check('proxy remove code', destroyed == 1)

local runs, plogs = {}, {}
local px = EPX.new({ move_m = 50, min_respawn_s = 10 }, function(c) runs[#runs + 1] = c; return true end,
    function(s) plogs[#plogs + 1] = s end)
local c1 = { uid = 'u1', tn = '7123', callsign = 'GEKKO', lat = 41.0, lon = 45.0, course = 0 }
px:update({ c1 }, 0)
check('proxy spawned', #runs == 1 and runs[1]:find('ARMATAK EPLRS GEKKO 7123', 1, true) and runs[1]:find('groupId = 90', 1, true), runs[1])
c1.lat = 41.0002   -- ~22 m
px:update({ c1 }, 20)
check('small move: no respawn', #runs == 1)
c1.lat = 41.001    -- ~110 m
px:update({ c1 }, 25)
check('moved: respawned', #runs == 2)
c1.lat = 41.002
px:update({ c1 }, 30)
check('respawn rate limited', #runs == 2)
px:update({ c1 }, 36)
check('respawn after limit', #runs == 3)
local c2 = { uid = 'u2', tn = '7200', callsign = 'B', lat = 42, lon = 45 }
px:update({ c1, c2 }, 37)
check('second proxy own group id', runs[4] and runs[4]:find('groupId = 91', 1, true), runs[4])
px:remove(c1)
check('proxy removed', runs[5] and runs[5]:find(':destroy()', 1, true) and px.used[90] == nil)

-- ---------------------------------------------------------------- hook (mocked DCS)
local clock, callbacks = 0, nil
DCS = {
    getRealTime = function() return clock end,
    getPlayerUnit = function() return '16777472' end,
    getUnitProperty = function() return 'Hog 1-1' end,
    UNIT_NAME = 3, UNIT_CALLSIGN = 4,
    setUserCallbacks = function(tb) callbacks = tb end,
    isServer = function() return true end,
    getCurrentMission = function() return { mission = { theatre = 'Caucasus' } } end,
}
local dostrings = {}
net = { dostring_in = function(state, s) dostrings[#dostrings + 1] = { state, s }; return '' end,
        get_my_player_id = function() return 1 end, get_player_info = function() return 'player' end,
        get_chat_history = function() return {} end, send_chat_to = function() end }
package.loaded['lfs'] = { writedir = function() return root .. '\\tests\\fake_writedir\\' end }
package.preload['lfs'] = function() return package.loaded['lfs'] end
package.loaded['log'] = { INFO = 1, ERROR = 2, write = function() end }
local native = { queue = {}, injected = {}, logs = {}, tracks = {} }
package.loaded['armatak_sadl'] = {
    open_log = function() return true end,
    log = function(s) native.logs[#native.logs + 1] = s end,
    version = function() return 'mock' end,
    start = function() return true end,
    poll = function() local q = native.queue; native.queue = {}; return q end,
    send = function() return true end,
    find_sadl = function() return true end,
    state = function() return { joined = true, own_tn = '0101' } end,
    inject = function(raw) native.injected[#native.injected + 1] = raw; return true end,
    hook_wilco = function() return true end,
    wilco_events = function() return {} end,
    listen = function() return true, 'mock' end, unlisten = function() end,
    send_to = function() return 1 end,
    takproto_decode = N.takproto_decode,
    send_from = function() return true end,
    release = function() end,
    spi = function() return nil, 'mock' end,
    track = function(tn2) native.tracks[#native.tracks + 1] = tn2; return { store = true, id = 3, tad = true } end,
    hook_tap = function() native.tapped = true; return true end,
    tap_events = function() local e = native.tap or {}; native.tap = {}; return e end,
}
package.loaded['mul_chat'] = { onChatMessage = function() end }
dofile(root .. '\\lua\\armatak_sadl_hook.lua')
local function frame(dt) clock = clock + (dt or 0.25); callbacks.onSimulationFrame() end
local function logHas(p) for _, l in ipairs(native.logs) do if l:find(p, 1, true) then return l end end end
local function k05() local n = 0; for _, s in ipairs(native.injected) do if s:find('^K05%.01,') then n = n + 1 end end; return n end

callbacks.onSimulationStart()
check('hook: EPLRS mode logged', logHas('EPLRS: mode inject, source atak') ~= nil, table.concat(native.logs, ' | '))
native.queue = { { from = '192.168.1.156:6969', via = 'cot', data = SA },
                 { from = '192.168.1.156:6969', via = 'cot', data = marker } }
frame(0.3)
check('hook: K05.01 injected from self-SA', k05() == 1 and native.injected[#native.injected] == 'K05.01,' .. tn .. ',1589,41.65972,44.97412,272,5,0',
    native.injected[#native.injected])
check('hook: first injection logged', logHas('EPLRS GEKKO: K05.01,') ~= nil)
frame(0.3); frame(0.3); frame(0.3); frame(0.3)
check('hook: track checked once', #native.tracks == 1 and native.tracks[1] == tn and logHas('in SADL store true, id 3, on TAD true') ~= nil,
    table.concat(native.logs, ' | '))
check('hook: interval respected', k05() == 1)
frame(5)
check('hook: re-injected after interval', k05() == 2)
check('hook: no proxy in inject mode', #dostrings == 0 or not dostrings[#dostrings][2]:find('EPLRS', 1, true))
frame(200)
frame(10)
check('hook: stale JTAC not injected', k05() == 2, k05())
check('hook: tap off by default', native.tapped == nil)

-- proxy mode on the server, with the tap on
callbacks.onSimulationStop()
native.logs, dostrings = {}, {}
local hookCfg = io.open(root .. '\\tests\\fake_writedir\\Config\\ArmaTAK-SADL.lua', 'r')
check('hook test has no config file', hookCfg == nil)
if hookCfg then hookCfg:close() end
-- the hook keeps cfg private: reload it with a config file for proxy mode
local cfgDir = root .. '\\tests\\fake_writedir\\Config'
os.execute('mkdir "' .. cfgDir .. '" 2>nul')
local fh = io.open(cfgDir .. '\\ArmaTAK-SADL.lua', 'w')
fh:write("eplrs = { mode = 'proxy' }\nsadl_tap = true\n"); fh:close()
dofile(root .. '\\lua\\armatak_sadl_hook.lua')
os.remove(cfgDir .. '\\ArmaTAK-SADL.lua')
os.execute('rmdir "' .. cfgDir .. '" 2>nul')
callbacks.onSimulationStart()
local before = k05()
native.tap = { 'K05.01,0671,1640,41.65972,44.97412,90,0,0' }
native.queue = { { from = '192.168.1.156:6969', via = 'cot', data = SA } }
frame(0.3)
local spawned = nil
for _, d in ipairs(dostrings) do if d[1] == 'mission' and d[2]:find('ARMATAK EPLRS GEKKO', 1, true) then spawned = d end end
check('proxy: spawned through dostring_in(mission)', spawned ~= nil and spawned[2]:find('^a_do_script%(') ~= nil, #dostrings)
check('proxy: no injection', k05() == before)
check('tap: hooked and logged', native.tapped and logHas('SADL in: K05.01,0671,') ~= nil, table.concat(native.logs, ' | '))

print(string.format('test_eplrs: %d passed, %d failed', passed, failed))
os.exit(failed == 0 and 0 or 1)
