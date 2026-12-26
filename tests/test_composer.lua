-- Unit tests for the composer's pure modules: armatak_dl_compose (coordinates,
-- recipients, message building), armatak_dl_link (chat envelopes) and the
-- dl_message -> SADL text mapping in armatak_sadl_format.
-- usage: lua_host.exe tests\test_composer.lua <repo-dir>
local root = arg[1] or '.'
package.path = root .. '\\lua\\?.lua;' .. package.path
local F = require('armatak_sadl_format')
local K = require('armatak_dl_link')
local C = require('armatak_dl_compose')

local passed, failed = 0, 0
local function check(name, cond, detail)
    if cond then passed = passed + 1
    else failed = failed + 1; print('FAIL ' .. name .. (detail ~= nil and (': ' .. tostring(detail)) or '')) end
end
local function near(a, b, eps) return a and b and math.abs(a - b) < (eps or 1e-6) end

-- ---------------------------------------------------------------- coordinates
local lat, lon = C.parse_coords('N42 10.000 E042 30.000')
check('ddm', near(lat, 42 + 10 / 60) and near(lon, 42.5), tostring(lat) .. ' ' .. tostring(lon))
lat, lon = C.parse_coords('42.1667, 42.5')
check('decimal comma', near(lat, 42.1667) and near(lon, 42.5))
lat, lon = C.parse_coords('-33.9 151.2')
check('decimal negative', near(lat, -33.9) and near(lon, 151.2))
lat, lon = C.parse_coords('S33 54 00 W151 12 00')
check('dms south/west', near(lat, -33.9) and near(lon, -151.2), tostring(lat) .. ' ' .. tostring(lon))
lat, lon = C.parse_coords('N42.5 E41.25')
check('hemisphere decimal', near(lat, 42.5) and near(lon, 41.25))
lat, lon = C.parse_coords('N42\194\176 10.5\' E042\194\176 30.25\'')
check('degree marks', near(lat, 42.175) and near(lon, 42 + 30.25 / 60), tostring(lat))
lat, lon = C.parse_coords('n42 10 e042 30')
check('lower case', near(lat, 42 + 10 / 60))
check('bad minutes', C.parse_coords('N42 61.0 E042 30.0') == nil)
check('out of range', C.parse_coords('95 10') == nil)
check('garbage', C.parse_coords('hello') == nil)
check('empty', C.parse_coords('') == nil)
local _, err = C.parse_coords('37T GG 12345 67890')
check('mgrs without map', err == 'MGRS needs the DCS map', err)
local got
lat, lon = C.parse_coords('37T GG 12345 67890', function(s) got = s; return 41.5, 44.75 end)
check('mgrs via callback', near(lat, 41.5) and near(lon, 44.75) and got ~= nil)
local z, b, sq, e, n = C.mgrs_parts('37T GG 1234 6789')
check('mgrs parts 4+4', z == 37 and b == 'T' and sq == 'GG' and e == 12340 and n == 67890, tostring(e) .. ' ' .. tostring(n))
z, b, sq, e, n = C.mgrs_parts('37tgg1234567890')
check('mgrs parts compact', z == 37 and sq == 'GG' and e == 12345 and n == 67890)
check('mgrs odd digits', C.mgrs_parts('37TGG123') == nil)

-- ---------------------------------------------------------------- recipients
local players = {
    { id = 2, name = 'Bob', side = 2, unit_type = 'A-10C_2', unit_name = 'Hog 1-2', callsign = 'Hawg12' },
    { id = 3, name = 'Red', side = 1, unit_type = 'A-10C_2', unit_name = 'Red Hog' },
    { id = 4, name = 'Viper', side = 2, unit_type = 'F-16C_50', unit_name = 'Viper 1-1' },
    { id = 5, name = 'Amy', side = 2, unit_type = 'A-10C_2', unit_name = 'Hog 1-1' },
}
local r = C.recipients(players, { id = 1, side = 2, unit_type = 'forward_observer' })
check('three blue datalink jets (2 hogs + viper)', #r == 3, #r)
check('sorted by unit', r[1].unit_name == 'Hog 1-1' and r[2].unit_name == 'Hog 1-2' and r[3].unit_name == 'Viper 1-1')
check('label uses callsign and link', r[2].label == 'Hawg12 (Bob) SADL', r[2].label)
check('viper goes by Link 16', r[3].link == 'L16', r[3].link)
r = C.recipients(players, { id = 5, side = 2, unit_type = 'A-10C_2', unit_name = 'Hog 1-1' })
check('own jet first, loopback', r[1].loopback == true and r[1].unit_name == 'Hog 1-1' and #r == 3, #r)
r = C.recipients(players, { id = 1, side = 0 })
check('spectator sees all datalink jets', #r == 4, #r)
r = C.recipients({ { id = 7, name = 'Pat', side = 2, unit_type = 'AH-64D_BLK_II', unit_name = 'CHAOS 4-1' } }, { id = 1, side = 2 })
check('apache listed with IDM', #r == 1 and r[1].link == 'IDM', r[1] and r[1].label)
-- APACHE PT tab
local ap = C.build({ kind = 'idm_point', unit = 'CHAOS 4-1', from = 'JTAC', lat = 38.43, lon = -118.08, elev_m = 1400, ident = 'BP:cm' }, 'x1')
check('idm_point built', ap and ap.kind == 'idm_point' and ap.ident == 'BP' and ap.as == 'cm' and ap.alt_m == 1400, ap and ap.ident)
local ap2 = C.build({ kind = 'idm_point', unit = 'CHAOS 4-1', lat = 38.43, lon = -118.08, ident = 'ZU' }, 'x2')
check('idm_point threat', ap2 and ap2.ident == 'ZU' and ap2.as == nil)
check('idm_point needs a position', C.build({ kind = 'idm_point', unit = 'CHAOS 4-1', ident = 'FU' }, 'x3') == nil)
for _, id in ipairs(C.IDM_IDENTS) do
    local base = id:match('^(%w+)')
    check('ident list has no enemy CM ' .. id, not ({ EU = 1, AE = 1, ED = 1, EI = 1, EM = 1, EB = 1, EC = 1 })[base])
end

-- ---------------------------------------------------------------- build
local form = { kind = 'nine_line', unit = 'Hog 1-1', from = 'Warrior 2-1', lat = 42.1667, lon = 42.5, elev_m = 120,
    ip = 'Hammer', heading = '135', distance_nm = '7.2', description = '2 BTR in treeline', mark = 'LASER',
    laser = '1688', friendly = 'W 800', egress = 'Home 270' }
local msg, e1 = C.build(form, 'CA-1')
check('nine_line builds', msg ~= nil, e1)
check('nine_line fields', msg and msg.nineline.mark_type == '2' and msg.nineline.egress_heading == 270
    and msg.nineline.egress_name == 'Home' and math.abs(msg.nineline.distance - 7.2 * 1852) < 1e-6)
local json = F.json_encode(msg)
local back = F.json_decode(json)
local m1 = F.from_dl_message(back, { own_tn = '0101' })
check('nine_line -> J28.2 + J12.0', m1 and #m1.msgs == 2 and m1.msgs[1]:sub(1, 6) == 'J28.2,' and m1.msgs[2]:sub(1, 6) == 'J12.0,')
check('nine_line wants answer', m1 and m1.wants_answer == true)
check('nine_line text', m1 and m1.msgs[1]:find('5: DESC:2 BTR IN TREELINE//6: N42 10.002 E042 30.000//7: MARK:LASER 1688//8: FRND:W 800//9: EGRS:HOME 270//', 1, true) ~= nil, m1 and m1.msgs[1])
check('sender TN from callsign', m1 and m1.sender_tn == F.track_number('Warrior 2-1', '0101'))
local _, e2 = C.build({ kind = 'nine_line', unit = 'Hog 1-1', lat = 1, lon = 1 }, 'x')
check('nine_line needs line 5', e2 == 'line 5: describe the target', e2)
local _, e3 = C.build({ kind = 'mission', unit = 'Hog 1-1' }, 'x')
check('position required', e3 == 'set a target position', e3)
local _, e4 = C.build({ kind = 'text', unit = '', text = 'hi' }, 'x')
check('recipient required', e4 == 'pick a recipient', e4)

msg = C.build({ kind = 'text', unit = 'Hog 1-1', from = 'Warrior', text = 'cleared hot / push, now\nline3' }, 'CA-2')
check('text lines', msg and #msg.lines == 3 and msg.lines[2] == 'push, now')
local m2 = F.from_dl_message(F.json_decode(F.json_encode(msg)), { own_tn = '0101' })
check('text -> J28.2', m2 and m2.msgs[1] == 'J28.2,' .. m2.sender_tn .. ',0101,CLEARED HOT//PUSH NOW//LINE3//', m2 and m2.msgs[1])
check('text no answer', m2 and not m2.wants_answer)
check('empty text rejected', C.build({ kind = 'text', unit = 'Hog 1-1', text = '  / ' }, 'x') == nil)

msg = C.build({ kind = 'mission', unit = 'Hog 1-1', from = 'W', lat = 42.08333, lon = 42.66667, elev_m = 100, text = 'SA-8 ACTIVE' }, 'CA-3')
local m3 = F.from_dl_message(F.json_decode(F.json_encode(msg)), { own_tn = '0101' })
check('mission -> J28.2 + J12.0', m3 and #m3.msgs == 2 and m3.msgs[2]:match('^J12%.0,%d+,0101,41,0,,42%.08333,42%.66667,5,0,,325,325,0,7,') ~= nil, m3 and m3.msgs[2])
check('mission wants answer', m3 and m3.wants_answer == true)
msg = C.build({ kind = 'mission', unit = 'Hog 1-1', lat = 42, lon = 42 }, 'CA-3b')
local m3b = F.from_dl_message(F.json_decode(F.json_encode(msg)), { own_tn = '0101' })
check('mission without text -> J12.0 only', m3b and #m3b.msgs == 1)

msg = C.build({ kind = 'point', unit = 'Hog 1-1', lat = 42.1, lon = 42.2, elev_m = 0, point_id = 'T1', label = 'ZSU', format = 'J3.5' }, 'CA-4')
local m4 = F.from_dl_message(F.json_decode(F.json_encode(msg)), { own_tn = '0101', j35 = { i2 = 6 } })
check('point -> J28.2 label + J3.5', m4 and #m4.msgs == 2 and m4.msgs[2]:match('^J3%.5,%d+,%d+,0,0,42%.10000,42%.20000,0,0,6,0,0,0,,$') ~= nil, m4 and m4.msgs[2])
check('point record', m4 and m4.point.id == 'T1' and m4.point.tn == F.point_tn('T1', '0101'))
msg = C.build({ kind = 'point', unit = 'Hog 1-1', lat = 42.1, lon = 42.2, elev_m = 300, point_id = 'T2', format = 'J12.6' }, 'CA-5')
local m5 = F.from_dl_message(F.json_decode(F.json_encode(msg)), { own_tn = '0101' })
check('point -> J12.6', m5 and #m5.msgs == 1 and m5.msgs[1]:match('^J12%.6,%d+,0,0,0,42%.10000,42%.20000,,1000,0,,$') ~= nil, m5 and m5.msgs[1])
msg = C.build({ kind = 'drop', unit = 'Hog 1-1', point_id = '' }, 'CA-6')
local m6 = F.from_dl_message(F.json_decode(F.json_encode(msg)), {})
check('drop all', m6 and m6.drop == '*')
check('unknown kind', F.from_dl_message({ type = 'dl_message', kind = 'x' }) == nil)
check('commas cleaned from text', F.text_message('00001', '0101', { 'a,b//c' }) == 'J28.2,00001,0101,A B/C//')
check('point TN never own', F.point_tn('X', F.point_tn('X')) ~= F.point_tn('X'))

-- ---------------------------------------------------------------- link
local payload = string.rep('0123456789', 50) .. '|pipes|'
local parts = K.chunks(payload, 'ab1', 'Hog 1-1', 180)
check('chunk count', #parts == 3, #parts)
check('chunk header', parts[1]:match('^~DL1|ab1|1/3|Hog 1%-1|') ~= nil, parts[1]:sub(1, 30))
local ra = K.new_reassembler()
check('partial', ra.feed('Bob', parts[3], 0) == nil and ra.feed('Bob', parts[1], 0) == nil)
check('dup partial', ra.feed('Bob', parts[1], 0) == nil)
local whole, to, id = ra.feed('Bob', parts[2], 1)
check('reassembled', whole == payload and to == 'Hog 1-1' and id == 'ab1')
check('repeat after done ignored', ra.feed('Bob', parts[1], 2) == nil and ra.feed('Bob', parts[2], 2) == nil and ra.feed('Bob', parts[3], 2) == nil)
check('other sender separate', ra.feed('Amy', K.chunks('{}', 'ab1', nil)[1], 2) == '{}')
check('broadcast to = nil', select(2, ra.feed('Amy', K.chunks('{}', 'zz9', nil)[1], 2)) == nil)
local rb = K.new_reassembler()
rb.feed('Bob', parts[1], 0)
check('expiry', rb.count() == 1)
rb.feed('Bob', 'hello', 100)
check('expired dropped', rb.count() == 0)
check('not envelope', K.parse('hello') == nil and K.parse('~DL1|x|0/1|*|a') == nil and K.parse('~DL1|x|2/1|*|a') == nil)
check('ids differ', K.new_id(5) ~= K.new_id(5))
check('id charset', K.new_id(12345):match('^[%w]+$') ~= nil)

local shown = {}
local chat = { onChatMessage = function(m) shown[#shown + 1] = m end }
check('filter installs', K.install_chat_filter(chat) == true and K.install_chat_filter(chat) == true)
chat.onChatMessage('hello'); chat.onChatMessage(parts[1]); chat.onChatMessage('bye')
check('filter hides envelopes only', #shown == 2 and shown[1] == 'hello' and shown[2] == 'bye')
check('filter rejects bad module', K.install_chat_filter(nil) == false)

-- status lines
check('status wilco', C.status_line({ type = 'cas_response', response = 'WILCO', seconds = 3.2 }, 'X') == 'X: WILCO (3.2s)')
check('status rejected', C.status_line({ type = 'dl_status', status = 'rejected', reason = 'no SADL' }, 'X') == 'X: REJECTED - no SADL')
check('status delivered note', C.status_line({ type = 'dl_status', status = 'delivered', note = '2 point(s) dropped' }, 'X') == 'X: DELIVERED - 2 point(s) dropped')

-- ---------------------------------------------------------------- JTAC client
local ov = F.parse_overrides('8=69 14=3 17=ada_site, 2=9 25=1 9=')
check('overrides parsed', ov and ov[8] == '69' and ov[14] == '3' and ov[17] == 'ADA SITE' and ov[9] == '' and ov[2] == nil and ov[25] == nil)
check('no overrides', F.parse_overrides('') == nil and F.parse_overrides('hello') == nil)
local ma = F.mission_assignment_text({ sender_tn = '00077', lat = 42, lon = 42.5, elevation_ft = 444 }, '0101', ov)
check('override columns', ma == 'J12.0,00077,0101,41,0,,42.00000,42.50000,69,,,425,425,0,3,,,ADA SITE,,0,0,,,,', ma)
check('default J12.0 unchanged', F.mission_assignment_text({ sender_tn = '00077', lat = 42, lon = 42.5, elevation_ft = 444 }, '0101')
    == 'J12.0,00077,0101,41,0,,42.00000,42.50000,5,0,,425,425,0,7,,,,,0,0,,,,')
local mm = C.build({ kind = 'mission', unit = 'Hog 1-1', lat = 42, lon = 42, j12 = '8=69' }, 'L1')
check('j12 carried', mm and mm.j12 == '8=69')
local r12 = F.from_dl_message(mm, { own_tn = '0101', allow_j12_overrides = false })
check('overrides can be refused', r12 and r12.msgs[1]:find(',5,0,,', 1, true) ~= nil and r12.overrides == nil)
local lp = F.from_dl_message({ type = 'dl_message', kind = 'point', point_id = '080c4ed5-4fbf-44e2-b1c5-d2f91ecb7de1', lat = 41.5, lon = 45, label = 'PUMPHOUSE' }, { own_tn = '0101' })
check('long point id left out of the text', lp.msgs[1]:find('POINT: PUMPHOUSE', 1, true) ~= nil, lp.msgs[1])
check('subscribe kind', F.from_dl_message({ type = 'dl_message', kind = 'subscribe' }).subscribe == true)

local tasks, spis, marks = {}, {}, {}
tasks.a = { id = 'a', summary = '9-LINE BTR', unit = 'Hog 1-1', t = 1, status = 'SENT' }
C.task_update(tasks, { type = 'dl_status', id = 'a', status = 'delivered' }, 2)
check('task delivered', tasks.a.status == 'DELIVERED')
C.task_update(tasks, { type = 'cas_response', id = 'a', response = 'WILCO', seconds = 6.4 }, 3)
check('task wilco', tasks.a.answer == 'WILCO')
check('unknown task ignored', C.task_update(tasks, { type = 'dl_status', id = 'zz' }, 3) == nil)
C.spi_update(spis, { type = 'spi', dcs_unit = 'Hog 1-1', lat = 42.075, lon = 42.68, alt_m = 300, source = 'TGP' }, 10)
C.spi_update(spis, { type = 'spi', dcs_unit = 'Hog 1-2', lat = 'x', lon = 1 }, 10)
check('spi stored', spis['Hog 1-1'] and spis['Hog 1-2'] == nil)
C.mark_update(marks, { type = 'dl_mark', idx = 3, text = 'TGT', lat = 42.1, lon = 42.2, alt_m = 50 }, 12)
C.mark_update(marks, { type = 'dl_mark', idx = 4, text = 'old', lat = 42.3, lon = 42.4 }, 5)
local picks = C.picks(spis, marks, 20, 60)
check('picks order', #picks == 3 and picks[1].kind == 'spi' and picks[2].label == 'MARK TGT' and picks[3].label == 'MARK old')
check('stale SPI left out', #C.picks(spis, marks, 100, 60) == 2)
local board = C.board(tasks, spis, 20)
check('board text', board:find('Hog 1-1  9-LINE BTR', 1, true) ~= nil and board:find('WILCO 6s', 1, true) ~= nil
    and board:find('TGP   N42 04.500 E042 40.800   984 ft  10s ago', 1, true) ~= nil, board)
C.spi_update(spis, { type = 'spi_stop', dcs_unit = 'Hog 1-1' }, 30)
C.mark_update(marks, { idx = 3, removed = true }, 31)
check('stop and remove', spis['Hog 1-1'] == nil and marks[3] == nil)

print(string.format('%d passed, %d failed', passed, failed))
if failed > 0 then error('tests failed') end
