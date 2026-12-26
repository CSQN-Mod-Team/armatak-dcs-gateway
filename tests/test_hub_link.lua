-- Tests lua\armatak_hub_link.lua (client link to the SADL hub) with a fake
-- transport: pairing lines, hello/welcome, ping, timeouts, refusals, backoff.
-- usage: lua_host.exe tests\test_hub_link.lua <repo-dir>
local root = arg[1] or '.'
package.path = root .. '\\lua\\?.lua;' .. package.path
local HL = require('armatak_hub_link')
local F = require('armatak_sadl_format')

local passed, failed = 0, 0
local function check(name, cond, detail)
    if cond then passed = passed + 1
    else failed = failed + 1; print('FAIL ' .. name .. (detail and (': ' .. tostring(detail)) or '')) end
end

-- ------------------------------------------------------------ pairing lines
local p = HL.parse_pair('~SH1|wss://hub.example:17300/sadl|AbC-_09|code123|Hog 1-1')
check('pair parsed', p and p.url == 'wss://hub.example:17300/sadl' and p.pin == 'AbC-_09' and p.code == 'code123' and p.unit == 'Hog 1-1')
check('pair unit with pipe-free spaces', p and p.unit == 'Hog 1-1')
check('pair plain ws', HL.parse_pair('~SH1|ws://10.0.0.5:17300/|' .. '|c|U') ~= nil)
check('pair rejects a pin without TLS', HL.parse_pair('~SH1|ws://10.0.0.5:17300/|PIN|c|U') == nil)
check('pair rejects other schemes', HL.parse_pair('~SH1|http://x/|p|c|U') == nil)
check('pair rejects other prefix', HL.parse_pair('~DL1|wss://x/|p|c|U') == nil)
check('pair rejects missing code', HL.parse_pair('~SH1|wss://x/|p||U') == nil)
check('pair rejects long code', HL.parse_pair('~SH1|wss://x/|p|' .. string.rep('c', 65) .. '|U') == nil)

-- ------------------------------------------------------------ fake transport
local T = { opened = {}, sent = {}, inbox = {}, state = 'closed', closes = 0, openOk = true }
local transport = {
    open = function(url, pin)
        T.opened[#T.opened + 1] = { url = url, pin = pin }
        if not T.openOk then return nil, 'bad url' end
        T.state = 'connecting'; return true
    end,
    send = function(s) T.sent[#T.sent + 1] = F.json_decode(s); return true end,
    poll = function() local q = T.inbox; T.inbox = {}; return q, T.state, T.err end,
    close = function() T.closes = T.closes + 1; T.state = 'closed' end,
}
local function hubSays(tbl) T.inbox[#T.inbox + 1] = F.json_encode(tbl) end
local logs = {}
local link = HL.new{ transport = transport, encode = F.json_encode, decode = F.json_decode,
    log = function(s) logs[#logs + 1] = s end,
    hello = function() return { unit = 'Hog 1-1', mod = 'test' } end,
    ping_s = 15, timeout_s = 45, backoff = { 2, 5 } }

local now = 100
check('idle without pairing', #link:tick(now) == 0 and link.state == 'idle' and #T.opened == 0)
check('send refused while idle', link:send({ type = 'x' }) == false)

check('pair accepted', link:pair(p, now) == true)
check('same pair ignored', link:pair(p, now) == false)
link:tick(now)
check('opened with pin', T.opened[1] and T.opened[1].url == p.url and T.opened[1].pin == 'AbC-_09')
check('connecting', link.state == 'connecting')
link:tick(now + 0.2)
check('no hello before open', #T.sent == 0)
T.state = 'open'
link:tick(now + 0.4)
check('hello sent', T.sent[1] and T.sent[1].type == 'hello' and T.sent[1].code == 'code123' and T.sent[1].unit == 'Hog 1-1')
check('waiting welcome', link.state == 'hello')
hubSays({ type = 'deliver', ref = 'H0', msg = {} })   -- before welcome: dropped
hubSays({ type = 'welcome', unit = 'Hog 1-1', hub = '0.1.0', side = 2 })
local out = link:tick(now + 0.6)
check('linked', link:linked(), link:status())
check('welcome returned', out[1] and out[1].type == 'welcome' and #out == 1)
check('status line', link:status() == 'hub linked as Hog 1-1', link:status())

hubSays({ type = 'deliver', ref = 'H1', msg = { type = 'cas_request', id = 'R1' } })
hubSays({ type = 'pong' })
out = link:tick(now + 1)
check('deliver passed up, pong eaten', #out == 1 and out[1].ref == 'H1')
check('send while linked', link:send({ type = 'cas_status', ref = 'H1', status = 'delivered' }) == true)
check('sent reply', T.sent[#T.sent].type == 'cas_status')

-- ping cadence
local n0 = #T.sent
link:tick(now + 16)
check('ping after ping_s', #T.sent == n0 + 1 and T.sent[#T.sent].type == 'ping')
link:tick(now + 17)
check('no second ping yet', #T.sent == n0 + 1)

-- silence timeout -> backoff -> reconnect
link:tick(now + 47)
check('timeout drops link', link.state == 'wait' and T.closes >= 1, link:status())
local opens = #T.opened
link:tick(now + 48)
check('backoff 2 s honoured', #T.opened == opens)
link:tick(now + 49.1)
check('reconnect after backoff', #T.opened == opens + 1 and link.state == 'connecting')

-- transport failure counts up the backoff
T.state, T.err = 'failed', 'WinHttpSendRequest 12175'
link:tick(now + 50)
check('failure -> wait', link.state == 'wait' and link.why:find('12175') ~= nil, link.why)
check('second backoff is 5 s', math.abs(link.retry_at - (now + 55)) < 0.01, link.retry_at)

-- refused code waits, then a re-sent pairing line retries at once
link:tick(now + 55.1); T.state = 'open'; link:tick(now + 55.2)
hubSays({ type = 'error', reason = 'unknown or expired pairing code' })
link:tick(now + 55.3)
check('refused', link.state == 'refused', link:status())
opens = #T.opened
link:tick(now + 60)
check('refused waits', #T.opened == opens)
check('same pairing after refusal retried', link:pair(p, now + 61) == true)
link:tick(now + 61)
check('reopened', #T.opened == opens + 1)

-- hub bye (slot change) -> backoff
T.state = 'open'; link:tick(now + 61.1)
hubSays({ type = 'welcome', unit = 'Hog 1-1' }); link:tick(now + 61.2)
hubSays({ type = 'bye', reason = 'pilot changed slot' })
link:tick(now + 61.3)
check('bye -> wait', link.state == 'wait' and link.why:find('changed slot') ~= nil, link.why)

-- new pairing replaces the old one
local p2 = HL.parse_pair('~SH1|wss://hub.example:17300/sadl|AbC-_09|code456|Hog 1-2')
check('new pairing accepted', link:pair(p2, now + 62))
link:tick(now + 62)
T.state = 'open'; link:tick(now + 62.1)
check('hello with new code', T.sent[#T.sent].code == 'code456')

-- open failure
link:reset('mission stop')
check('reset -> idle', link.state == 'idle' and link.target == nil)
T.openOk = false
link:pair(p, now + 70); link:tick(now + 70)
check('open failure -> wait', link.state == 'wait' and link.why:find('bad url') ~= nil, link.why)
T.openOk = true

-- connect timeout
link:tick(now + 72.1)
check('connecting again', link.state == 'connecting')
T.state = 'connecting'
link:tick(now + 72.1 + 46)
check('connect timeout', link.state == 'wait' and link.why:find('connect timeout') ~= nil, link.why)

print(passed .. ' passed, ' .. failed .. ' failed')
if failed > 0 then os.exit(1) end
