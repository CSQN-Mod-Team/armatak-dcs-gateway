-- Tests armatak_idm.lua against the Apache IDM formats captured on 2026-12-08,
-- plus the real armatak_sadl.dll's idm_* functions failing cleanly outside DCS.
-- usage: lua_host.exe tests\test_idm.lua <repo-dir>
local root = arg[1] or '.'
package.path = root .. '\\lua\\?.lua;' .. package.path
package.cpath = root .. '\\out\\?.dll;' .. package.cpath
local IDM = require('armatak_idm')
local F = require('armatak_sadl_format')

local passed, failed = 0, 0
local function check(name, cond, detail)
    if cond then passed = passed + 1
    else failed = failed + 1; print('FAIL ' .. name .. (detail and (': ' .. tostring(detail)) or '')) end
end
local function eq(name, got, want) check(name, got == want, 'got [' .. tostring(got) .. '] want [' .. tostring(want) .. ']') end
local function fields(s) local t = {} for x in (s .. ','):gmatch('(.-),') do t[#t + 1] = x end return t end

-- the exact target point that arrived and stored as T50 in Rob's Apache
eq('target point (stored in game)', IDM.target_point('2', '1', 49, 38.43, -118.08, 1500),
   'AFAPD,7,2,1,,,,,,,,,,,,,,,1,80,49,T50,38.4300000000,-118.0800000000,1500.0000000000,0')
-- the shape of Rob's own target point: AFAPD,7,1,2,<14 empty>,1,80,1,T02,...
local tp = fields(IDM.target_point('1', '2', 1, 38.4572316396, -118.0657940748, 1690.0867730929))
eq('field count like the capture', #tp, 26)
eq('slot 1 -> T02', tp[22], 'T02')
check('slot -1 refused (crashed DCS)', not pcall(IDM.target_point, '2', '1', -1, 0, 0, 0))
check('slot 50 refused', not pcall(IDM.target_point, '2', '1', 50, 0, 0, 0))

-- free text: title + four lines, like "PERFORM RECON" from Rob's Apache
local ft = IDM.free_text('2', '1', 'perform recon', { 'un-mask, and recon', 'send report' })
eq('free text', ft, 'AFAPD,0,2,1,,,,,,,,,,,,,,,PERFORM RECON,UN-MASK AND RECON,SEND REPORT,,')
eq('free text field count', #fields(ft), 23)
eq('long line cut', #fields(IDM.free_text('2', '1', 't', { string.rep('X', 99) }))[20], IDM.MAX_FIELD)

-- a 9-line from a cas_request becomes three texts
local req = { type = 'cas_request', id = 'n1', recipient = { dcs_unit = 'CHAOS 4-1' },
    nineline = { ip_name = 'HAMMER', heading_deg = 45, distance_nm = 5.2, lat = 38.43, lon = -118.08,
                 elevation_m = 1500, description = '2 BTR, in the open', mark = 'laser 1688',
                 friendly_text = 'S 800', egress = 'west' } }
local f = assert(F.from_cas_request(req, { own_tn = '' }))
local msgs = IDM.nine_line_texts('2', '1', f, 'T50', F.ddm)
eq('three texts', #msgs, 3)
local fkm = assert(F.from_cas_request({ type = 'cas_request', id = 'km', nineline = { lat = '38', lon = '-118', distance_m = '5000' } }, {}))
eq('line 3 in km', fields(IDM.nine_line_texts('2', '1', fkm, 'T50', F.ddm)[1])[22], '3 DIST 5.0 KM')
local m1, m3 = fields(msgs[1]), fields(msgs[3])
eq('title 1', m1[19], '9L 1/3 T50')
check('line 1 IP', m1[20]:find('^1 IP HAMMER') ~= nil, m1[20])
check('line 6 coords in text 2', fields(msgs[2])[21]:find('^6 N38') ~= nil, fields(msgs[2])[21])
check('line 9 egress in text 3', m3[20]:find('^9 EGRS') ~= nil, m3[20])
check('no commas leak', not msgs[2]:find('IN THE OPEN,', 1, true) or #fields(msgs[2]) == 23, msgs[2])
for i, m in ipairs(msgs) do eq('text ' .. i .. ' field count', #fields(m), 23) end

-- slots rotate T50, T49, ... T41, then wrap
local s = IDM.slots(40, 49)
eq('first slot', s:take(), 49)
eq('second slot', s:take(), 48)
for _ = 1, 8 do s:take() end
eq('wraps', s:take(), 49)

-- IDs from the mission: player's TN_IDM_LB and the wingman's
local mission = { coalition = { blue = { country = { { helicopter = { group = { { units = {
    { name = 'CHAOS 4-1', AddPropAircraft = { TN_IDM_LB = '1' } },
    { name = 'CHAOS 4-2', AddPropAircraft = { TN_IDM_LB = '2' } } } } } } } } } } }
local own, src = IDM.ids_from_mission(mission, 'CHAOS 4-1', '9', '8')
eq('own id from mission', own, '1')
eq('sender = wingman', src, '2')
own, src = IDM.ids_from_mission(nil, 'X', '1', '2')
eq('fallback own', own, '1')
eq('fallback sender', src, '2')

-- threat symbols from the 9-line description (codes from the AH-64D's DataTypes.lua)
eq('plain target', (IDM.threat_symbol('2 BTR in treeline')), 80)
eq('ZSU', (IDM.threat_symbol('ZSU-23-4 by the bridge')), 100)
eq('SA-8', (IDM.threat_symbol('SA-8 TELAR')), 89)
eq('SA-19 = SA-13/19', (IDM.threat_symbol('2S6? no, SA-19')), 99)  -- 2S6 is matched first
eq('SA-19 alone', (IDM.threat_symbol('sa19 launcher')), 94)
eq('stinger', (IDM.threat_symbol('Stinger team')), 123)
eq('AAA', (IDM.threat_symbol('AAA site')), 110)
eq('generic SAM', (IDM.threat_symbol('SAM site')), 114)
eq('SA-1', (IDM.threat_symbol('SA-1')), 82)
eq('SA-17', (IDM.threat_symbol('SA-17')), 98)
eq('target point with threat code', fields(IDM.target_point('2', '1', 49, 1, 2, 3, 100))[20], '100')
-- control measures (Rob's C57 checkpoint: 1,54,56,C57) and the game's own Point_ID table
eq('control measure', IDM.control_measure('2', '1', 56, 54, 1, 2, 3), 'AFAPD,5,2,1,,,,,,,,,,,,,,,1,54,56,C57,1.0000000000,2.0000000000,3.0000000000,0')
check('cm slot 49 refused', not pcall(IDM.control_measure, '2', '1', 49, 54, 0, 0, 0))
local ids = IDM.load_point_ids('D:\\DCS World\\Mods\\aircraft\\AH-64D\\Cockpit\\Scripts\\Computers\\DTU\\DataTypes.lua')
if ids then
    eq('game table EU', ids.EU, 46)
    eq('classify EU (enemy) -> tt', (IDM.classify('EU', ids)), 'tt')
    eq('classify ZU is a threat', (IDM.classify('ZU', ids)), 'tt')
    eq('classify FU is a CM', (IDM.classify('FU', ids)), 'cm')
    eq('enemy CM sent as TG', select(2, IDM.classify('EU', ids)), 80)
    eq('BP threat by default', select(2, IDM.classify('BP', ids)), 131)
    eq('BP as cm', select(2, IDM.classify('BP', ids, 'cm')), 59)
else print('skip: DataTypes.lua not found') end
eq('classify fallback FU', (IDM.classify('FU')), 'cm')
check('classify unknown', IDM.classify('QQ') == nil)

-- the real DLL outside DCS
-- numbers that are not numbers must not reach string.format('%d') / the Apache
local nan = 0 / 0
check('NaN slot refused (target)', not pcall(IDM.target_point, '2', '1', nan, 0, 0, 0))
check('NaN slot refused (control measure)', not pcall(IDM.control_measure, '2', '1', nan, 54, 0, 0, 0))
check('NaN lat refused', not pcall(IDM.target_point, '2', '1', 1, nan, 0, 0))
check('infinite lon refused', not pcall(IDM.target_point, '2', '1', 1, 0, math.huge, 0))
check('lat out of range refused', not pcall(IDM.control_measure, '2', '1', 60, 54, 91, 0, 0))
eq('NaN altitude becomes 0', fields(IDM.target_point('2', '1', 1, 1, 2, nan))[25], '0.0000000000')
-- a sender ID with a comma would shift every field after it
local inj = fields(IDM.target_point('9,7,AFAPD', '1', 1, 1, 2, 3))
eq('sender id keeps letters and digits only', inj[3], '97AFAPD')
eq('field count unchanged by the id', #inj, 26)
eq('long id cut', fields(IDM.free_text('123456789012', '1', 'x', {}))[3], '12345678')

local okN, N = pcall(require, 'armatak_sadl')
if okN then
    eq('idm_state empty', N.idm_state(), nil)
    local ok, err = N.idm_inject('AFAPD,0,2,1')
    check('idm_inject with no Apache', ok == nil and err:find('no AH%-64D') ~= nil, err)
    N.idm_reset()
else
    print('skip DLL checks: ' .. tostring(N))
end

print(string.format('test_idm: %d passed, %d failed', passed, failed))
if failed > 0 then os.exit(1) end
