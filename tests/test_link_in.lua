-- Datalink INPUT (CoT) against the ATAK plugin captures of 2026-12-08: the
-- DLL's takproto_decode and listeners, armatak_link_in's translation into
-- cas_request and its add-on hold() queue, then the gateway's own
-- from_cas_request / nine_line_text on the result.
-- usage: lua_host.exe tests\test_link_in.lua <repo-dir>
local root = arg[1] or '.'
package.cpath = root .. '\\out\\?.dll;' .. package.cpath
package.path = root .. '\\lua\\?.lua;' .. package.path
local N = require('armatak_sadl')
local LI = require('armatak_link_in')
local F = require('armatak_sadl_format')

local passed, failed = 0, 0
local function check(name, cond, detail)
    if cond then passed = passed + 1
    else failed = failed + 1; print('FAIL ' .. name .. (detail ~= nil and (': ' .. tostring(detail)) or '')) end
end
local function near(a, b, tol) return type(a) == 'number' and math.abs(a - b) <= tol end
local function unhex(h) return (h:gsub('%x%x', function(x) return string.char(tonumber(x, 16)) end)) end
local function sleep(ms) local t = os.clock() + ms / 1000; while os.clock() < t do end end

-- fixtures ------------------------------------------------------------------
local FX = {}
for line in io.lines(root .. '\\tests\\fixtures\\cot-hex.txt') do
    local k, v = line:match('^(%S+)%s+(%x+)')
    if k then FX[k] = unhex(v) end
end
check('fixtures loaded', FX['cot-nineline'] and FX['cot-ip-HAMMER'])
local nilv, err
-- TAK protocol decoder ------------------------------------------------------
local ip = N.takproto_decode(FX['cot-ip-HAMMER'])
check('IP event', ip and ip.type == 'b-m-p-c-ip' and ip.callsign == 'HAMMER' and near(ip.lat, 41.7082962, 1e-6)
    and near(ip.lon, 44.9035637, 1e-6), ip and ip.type)
local nl = N.takproto_decode(FX['cot-nineline'])
check('9-line event', nl and nl.type == 'a-h-G' and nl.uid == '45a96beb-b536-4daa-9d50-7b2cc2b111b9'
    and nl.callsign == 'TGT.8.053358' and near(nl.hae, 515.11, 0.01) and nl.detail:find('<nineline ', 1, true) ~= nil)
check('stale/start ms', nl and nl.stale_ms > nl.start_ms)
nilv, err = N.takproto_decode('<event/>')
check('not takproto', nilv == nil and err ~= nil)
nilv, err = N.takproto_decode('\191\1\191\18\200\1abc')   -- truncated length
check('truncated protobuf', nilv == nil and err ~= nil, err)

-- XML parsing (plain XML CoT) -----------------------------------------------
local e = LI.event('<?xml version="1.0"?><event version="2.0" uid="u1" type="a-f-G" how="m-g"><point lat="41.5" lon="45.25" hae="12.5" ce="1" le="1"/><detail><contact callsign="A &amp; B"/></detail></event>')
check('plain XML event', e and e.uid == 'u1' and e.lat == 41.5 and e.lon == 45.25 and e.callsign == 'A & B', e and e.callsign)
check('nineLineMunitions is not nineline', LI.attr('<nineLineMunitions x="1"/><nineline y="2"/>', 'nineline', 'y') == '2')

-- Translator: CoT 9-line ------------------------------------------------------
local logs = {}
local tr = LI.new({ log = function(s) logs[#logs + 1] = s end, magvar = LI.THEATRE_MAGVAR.Caucasus })
check('IP alone is no request', tr:cot(ip, 'tablet', 10, 'Player') == nil)
-- the tablet's own SA (friendly for line 8) as captured at 00:37:35, as plain XML
tr:cot('<event uid="ANDROID-0123456789abcdef" type="a-f-G-U-C"><point lat="41.6597165" lon="44.9741196" hae="500"/><detail><contact callsign="GEKKO"/></detail></event>', 'tablet', 10, 'Player')
local req = tr:cot(nl, 'tablet', 11, 'Player')
check('CoT request', req and req.type == 'cas_request' and req.origin == 'cot' and req.recipient.dcs_unit == 'Player')
local n9 = req and req.nineline or {}
check('CoT fields', n9.ip_name == 'HAMMER' and n9.description == 'Artillery' and n9.munition == 'AGM-65'
    and n9.mark_type == '12' and n9.egress_name == 'Back to IP' and n9.method_of_attack == 'BOT', n9.mark_type)
check('CoT distance NM -> m', near(tonumber(n9.distance), 5.0029 * 1852, 1), n9.distance)
check('CoT IP position', req and req.positions and req.positions.ip and req.positions.ip.lat:find('^41%.70829') ~= nil)
-- the plugin's form showed line 8 "SW 2289M" (magnetic; 250 deg true is W)
local fdist = n9.friendly_text and tonumber(n9.friendly_text:match('^SW (%d+)M$'))
check('friendly text SW ~2289M', fdist and math.abs(fdist - 2289) <= 15, n9.friendly_text)
check('friendly true bearing would be W', LI.friendly_text(41.6666605, 45.0, 41.6597165, 44.9741196):match('^W ') ~= nil)
check('CoT repeat suppressed', tr:cot(nl, 'tablet', 12, 'Player') == nil)
check('CoT repeat after repeat_s', tr:cot(nl, 'tablet', 50, 'Player') ~= nil)

-- the gateway formats it like an ArmaTAK 9-line
local f = F.from_cas_request(req, { own_tn = '0101' })
check('from_cas_request', f and f.ip == 'HAMMER' and f.heading == 113 and near(f.distance_nm, 5.0, 0.01)
    and f.mark == 'IR' and f.egress_heading == 293, f and (f.heading .. ' ' .. f.distance_nm))
local txt = f and F.nine_line_text(f, '0101') or ''
check('9-line text', txt:find('1: IP:HAMMER//2: HDG:113//3: DIST:5.0//', 1, true) and txt:find('6: N41 40.000 E045 00.000', 1, true)
    and txt:find('5: DESC:ARTILLERY AGM-65', 1, true), txt)

-- Add-on hold queue (Translator:hold / tick) -------------------------------
local function fake(id, now) return LI.envelope(id, 'addon', now, 'fake', nil, { uid = id }) end
local th = LI.new({ hold_s = 2, match_m = 150 })
check('hold accepted', th:hold(fake('A', 1), 42.0, 42.0, 1, 'fakein') == true)
local o, nm = th:tick(2)
check('held until hold_s', #o == 0)
o, nm = th:tick(3.1)
check('released with input name', #o == 1 and o[1].id == 'A' and nm[1] == 'fakein', nm[1])
check('released blocks lower priority', th:hold(fake('B', 4), 42.0, 42.0, 0, 'low') == false)
check('equal priority, other target id, allowed', th:hold(fake('C', 4), 42.0, 42.0, 1, 'fakein') == true)
local th2 = LI.new({ hold_s = 2 })
th2:hold(fake('J', 1), 41.6666605, 45.0, 1, 'low')
check('higher priority replaces held lower', th2:hold(fake('K', 1.2), 41.6666605, 45.0, 2, 'high') == true
    and #th2.held == 1 and th2.held[1].req.id == 'K')
check('lower priority after higher held is duplicate', th2:hold(fake('J2', 1.3), 41.6666605, 45.0, 1, 'low') == false)
th2:cot(nl, 'tablet', 1.5, 'Player')
check('CoT 9-line replaces held add-on request', #th2.held == 0 and #th2:tick(5) == 0)
check('add-on request after CoT is duplicate', th2:hold(fake('K2', 6), 41.6666605, 45.0, 2, 'high') == false)
check('hold needs a position', LI.new():hold(fake('X', 1), nil, 45.0) == false)

-- Listeners (loopback) ------------------------------------------------------
check('open log', N.open_log(root .. '\\out\\test_link_in.log'))
local ok, info = N.listen('udp1', '127.0.0.1', 17391)
check('listen unicast', ok, info)
-- loopback only: a listener on every interface makes Windows Firewall ask
local okm, infom = N.listen('cot', '127.0.0.1', 17392, '239.2.3.99', '127.0.0.1')
check('listen multicast', okm, infom)
check('multicast listens on this PC only', okm and infom:find('^127%.0%.0%.1:') ~= nil, infom)
check('listen twice ok', (N.listen('udp1', '127.0.0.1', 17391)))
N.send('127.0.0.1', 17391, 'hello')
N.send_to('239.2.3.99', 17392, FX['cot-ip-HAMMER'], '127.0.0.1')
local got = {}
for _ = 1, 40 do
    for _, d in ipairs(N.poll()) do got[d.via] = d end
    if got.udp1 and got.cot then break end
    sleep(50)
end
check('unicast via tag', got.udp1 and got.udp1.data == 'hello')
check('multicast received (loopback)', got.cot and got.cot.data == FX['cot-ip-HAMMER'], 'multicast loopback may be off on this host')
N.unlisten()
check('rebind after unlisten', (N.listen('udp1', '127.0.0.1', 17391)))
N.unlisten('udp1')
-- send_from: the datagram leaves from the named listener's port (add-on
-- outputs whose peer only accepts its own port)
check('listen src', (N.listen('jsrc', '127.0.0.1', 17395)))
check('listen rx', (N.listen('jrx', '127.0.0.1', 17396)))
check('send_from', (N.send_from('jsrc', '127.0.0.1', 17396, 'from-5000')))
local rx
for _ = 1, 40 do
    for _, d in ipairs(N.poll()) do if d.via == 'jrx' and d.data == 'from-5000' then rx = d end end
    if rx then break end
    sleep(50)
end
check('source port is the listener port', rx and rx.from == '127.0.0.1:17395', rx and rx.from)
local nf, nferr = N.send_from('nobody', '127.0.0.1', 17396, 'x')
check('send_from without listener', nf == nil and nferr == 'no listener', nferr)
N.unlisten()
local bad_ok, bad_err = N.listen('x', '127.0.0.1', 17393, 'not-an-ip', '127.0.0.1')
check('bad group rejected', bad_ok == nil and bad_err ~= nil, bad_err)

-- addressing (<marti><dest>)
local ev0 = LI.event('<event uid="t" type="a-h-G"><point lat="1" lon="2" hae="0"/><detail><nineline line_1="X"/></detail></event>')
check('no dest = all', LI.addressed_to(ev0, 'DCS-Hog_1-1', 'Hog 1-1') == 'all')
local ev1 = LI.event('<event uid="t" type="a-h-G"><point lat="1" lon="2" hae="0"/><detail><marti><dest callsign="ZU1"/><dest uid="DCS-Hog_1-1"/></marti></detail></event>')
check('dest uid = me', LI.addressed_to(ev1, 'DCS-Hog_1-1', 'Hawg 1-1') == 'me')
check('dest other', LI.addressed_to(ev1, 'DCS-Hog_1-2', 'Hog 1-2') == 'other')
local ev2 = LI.event('<event uid="t" type="a-h-G"><point lat="1" lon="2" hae="0"/><detail><marti><dest callsign="hog11"/></marti></detail></event>')
check('dest callsign ignores case/space/dash', LI.addressed_to(ev2, nil, 'Hog 1-1') == 'me')

print(string.format('test_link_in: %d passed, %d failed', passed, failed))
if failed > 0 then error('test_link_in failed') end
