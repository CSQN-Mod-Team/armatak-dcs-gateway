-- CoT output (own-jet PPLI + SPI): XML built by armatak_cot_out, read back
-- with the input side's parser, and sent over real multicast loopback with
-- armatak_sadl.send_to to a listen() socket.
-- usage: lua_host.exe tests\test_cot_out.lua <repo-dir>
local root = arg[1] or '.'
package.cpath = root .. '\\out\\?.dll;' .. package.cpath
package.path = root .. '\\lua\\?.lua;' .. package.path
local N = require('armatak_sadl')
local CO = require('armatak_cot_out')
local LI = require('armatak_link_in')
local GEOID = require('armatak_geoid')

local passed, failed = 0, 0
local function check(name, cond, detail)
    if cond then passed = passed + 1
    else failed = failed + 1; print('FAIL ' .. name .. (detail ~= nil and (': ' .. tostring(detail)) or '')) end
end
local function sleep(ms) local t = os.clock() + ms / 1000; while os.clock() < t do end end

check('iso', CO.iso(0) == '1970-01-01T00:00:00.000Z' and CO.iso(1796707566.25) == '2026-12-08T05:26:06.250Z', CO.iso(1796707566.25))
check('uid', CO.uid('Player') == 'DCS-Player' and CO.uid('Hog 1-1 <x>') == 'DCS-Hog_1-1__x_', CO.uid('Hog 1-1 <x>'))

local pos = { unit = 'Hog 1-1', callsign = 'HOG11 & Co', lat = 41.62902, lon = 45.0273, alt_m = 6000,
              heading_deg = 306, course_deg = 305.5, speed_mps = 150.2, time = 1796707566 }
local xml = CO.ppli(pos, 1796707566, { stale_s = 10, type = (CO.airframe('A-10C_2')) })
local e = LI.event(xml)
check('ppli parses', e and e.uid == 'DCS-Hog_1-1' and e.type == 'a-f-A-M-F-A' and e.how == 'm-g', e and e.uid)
check('ppli position', e and math.abs(e.lat - 41.62902) < 1e-7 and math.abs(e.lon - 45.0273) < 1e-7 and math.abs(e.hae - 6000 - GEOID.undulation(41.62902, 45.0273)) < 0.1)
check('ppli callsign escaped', e and e.callsign == 'HOG11 & Co' and xml:find('HOG11 &amp; Co', 1, true) ~= nil)
check('ppli track', LI.attr(xml, 'track', 'course') == '305.5' and LI.attr(xml, 'track', 'speed') == '150.2')
check('ppli times', LI.attr(xml, 'event', 'time') == '2026-12-08T05:26:06.000Z' and LI.attr(xml, 'event', 'stale') == '2026-12-08T05:26:16.000Z')
check('ppli not a 9-line', LI.parse_nineline(e) == nil)
do
    local o = { from_uid = 'DCS-Hog_1-1', to_uid = 'ANDROID-1', text = 'WILCO' }
    local a, b = CO.geochat(o, 1796707566), CO.geochat(o, 1796707567)
    check('each chat reply has its own id', a:find('messageId="DCS-Hog_1-1-1796707566000"', 1, true) and b:find('-1796707567000"', 1, true))
end
check('ppli needs a position', CO.ppli({ unit = 'x' }, 0) == nil)

local sx = CO.spi(pos, { lat = 41.6666667, lon = 45.0, alt_m = 515 }, 1796707566)
local se = LI.event(sx)
check('spi parses', se and se.type == 'b-m-p-s-p-i' and se.uid == 'DCS-Hog_1-1.SPI' and math.abs(se.lat - 41.6666667) < 1e-7)
check('spi linked to jet', LI.attr(sx, 'link', 'uid') == 'DCS-Hog_1-1' and se.callsign == 'HOG11 & Co SPI')
check('no spi', CO.spi(pos, nil, 0) == nil)

-- the input side takes our own PPLI as a CoT point (no request)
local tr = LI.new()
check('own ppli is no 9-line request', tr:cot(xml, 'self', 1, 'Player') == nil and tr.points['DCS-Hog_1-1'] ~= nil)

-- real sockets: multicast with send_to, received by listen(). Loopback only:
-- a listener on every interface makes Windows Firewall ask about lua_host.exe.
N.open_log(root .. '\\out\\test_cot_out.log')
local heard, info = N.listen('cot', '127.0.0.1', 17394, '239.2.3.98', '127.0.0.1')
check('listen', heard, info)
check('listens on this PC only', heard and info:find('^127%.0%.0%.1:') ~= nil, info)
local n, err = N.send_to('239.2.3.98', 17394, xml, '127.0.0.1', 1)
check('send_to multicast', n and n >= 1, err)
local u = N.send_to('127.0.0.1', 17394, 'unicast')
check('send_to unicast', u == 1)
local got
for _ = 1, 40 do
    for _, d in ipairs(N.poll()) do if d.via == 'cot' and d.data == xml then got = d end end
    if got then break end
    sleep(50)
end
check('multicast ppli received', got ~= nil, 'multicast loopback may be off on this host')
local bad, berr = N.send_to('nope', 1, 'x')
check('send_to bad address', bad == nil and berr ~= nil)
N.unlisten()

print(string.format('test_cot_out: %d passed, %d failed', passed, failed))
if failed > 0 then error('test_cot_out failed') end
