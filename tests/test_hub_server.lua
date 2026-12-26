-- The DCS server's side of the hub (armatak_hub_server) with the hub on
-- another machine: login and traffic over the TLS link, and no admin token in
-- the clear. The TCP link on the same machine runs in hub/test_integration.py.
-- usage: lua_host.exe tests\test_hub_server.lua <repo-dir>
local root = arg[1] or '.'
package.path = root .. '\\lua\\?.lua;' .. package.path
local F = require('armatak_sadl_format')
local HS = require('armatak_hub_server')

local passed, failed = 0, 0
local function check(name, cond, detail)
    if cond then passed = passed + 1
    else failed = failed + 1; print('FAIL ' .. name .. (detail ~= nil and (': ' .. tostring(detail)) or '')) end
end

local ws = { opened = {}, sent = {}, inbox = {}, state = 'closed', closes = 0 }
local transport = {
    open = function(url, pin) ws.opened[#ws.opened + 1] = { url = url, pin = pin }; ws.state = 'connecting'; return true end,
    send = function(s) ws.sent[#ws.sent + 1] = F.json_decode(s); return true end,
    poll = function() local q = ws.inbox; ws.inbox = {}; return q, ws.state end,
    close = function() ws.closes = ws.closes + 1; ws.state = 'closed' end,
}
local tcps = 0
local socket = { tcp = function() tcps = tcps + 1; return { settimeout = function() end, close = function() end, connect = function() return nil, 'refused' end } end }
local chats, logs = {}, {}
local net = {
    get_player_list = function() return { 1, 2 } end,
    get_player_info = function(id) return ({ { id = 1, name = 'server', slot = '' }, { id = 2, name = 'Rob', side = 2, slot = '101', ucid = 'u2' } })[id] end,
    get_my_player_id = function() return 1 end,
    send_chat_to = function(line, id) chats[#chats + 1] = { line, id } end,
}
local DCS = { UNIT_NAME = 1, getUnitProperty = function(_, p) return p == 1 and 'Hog 1-1' or nil end, getUnitType = function() return 'A-10C_2' end }
local function new(cfg, t)
    return HS.new{ socket = socket, transport = t, net = net, DCS = DCS, encode = F.json_encode, decode = F.json_decode,
                   log = function(s) logs[#logs + 1] = s end, cfg = cfg }
end
local function hubSays(t) ws.inbox[#ws.inbox + 1] = F.json_encode(t) end
local function last(typ) for i = #ws.sent, 1, -1 do if ws.sent[i].type == typ then return ws.sent[i] end end end
local function logged(s) for _, l in ipairs(logs) do if l:find(s, 1, true) then return true end end return false end

local URL, PIN = 'wss://hub.example:17300/sadl', 'PINPINPIN'
local srv = new({ url = URL, pin = PIN, admin_token = 'secret-token-123456', server_name = 'far' }, transport)
srv:tick(0)
check('dials the hub', #ws.opened == 1 and ws.opened[1].url == URL and ws.opened[1].pin == PIN)
check('no TCP link', tcps == 0, tcps)
ws.state = 'open'; srv:tick(0.2)
local hello = last('hello')
check('logs in as the server', hello and hello.role == 'server' and hello.code == 'secret-token-123456' and hello.server == 'far', hello and hello.role)
check('no roster before the welcome', last('roster') == nil)
hubSays({ type = 'welcome', version = 1, hub = 'x' }); srv:tick(0.4)
local r = last('roster')
check('roster after the welcome', r and #r.players == 2 and r.players[2].unit == 'Hog 1-1')
hubSays({ type = 'pair', player_id = 2, unit = 'Hog 1-1', line = '~SH1|x' }); srv:tick(0.6)
check('pairing line to the pilot', chats[1] and chats[1][1] == '~SH1|x' and chats[1][2] == 2)
srv:tick(16)
check('keeps the link alive', last('ping') ~= nil)
-- link lost: dials again, and sends the roster again
ws.sent, ws.state = {}, 'failed'; srv:tick(17)
srv:tick(20); check('dials again', #ws.opened == 2, #ws.opened)
ws.state = 'open'; srv:tick(20.2); hubSays({ type = 'welcome', hub = 'x' }); srv:tick(20.4)
check('roster again', last('roster') ~= nil)
srv:send({ type = 'roster', players = {} }); srv:close()
check('closed', ws.closes >= 1)
check('token not logged', not logged('secret-token'))

-- never the token in the clear across a network that is not ours
for _, url in ipairs({ 'ws://hub.example:17300/sadl', 'http://hub.example', 'hub.example' }) do
    local n = #ws.opened
    local s = new({ url = url, admin_token = 'secret-token-123456' }, transport); s:tick(0); s:tick(10)
    check('refuses ' .. url, #ws.opened == n and tcps == 0)
end
for host, ok in pairs({ ['127.0.0.1'] = true, ['localhost'] = true, ['192.168.1.20'] = true, ['10.1.2.3'] = true,
                        ['172.20.0.1'] = true, ['203.0.113.7'] = false, ['172.32.0.1'] = false, ['hub.example'] = false }) do
    tcps = 0
    local s = new({ host = host, admin_token = 'secret-token-123456' }); s:tick(0)
    check('plain TCP to ' .. host, (tcps == 1) == ok, tcps)
end
logs = {}
new({ url = URL, admin_token = 'secret-token-123456' }, nil):tick(0)
check('says why without the DLL', logged('armatak_sadl.dll'))

-- ---- the plain link (a hub on this machine or the LAN) -----------------------
-- The connect runs in the DCS server's simulation thread, so it must never
-- wait: it is asked for with no timeout and looked at again on later ticks.
-- A LuaSocket stand-in that behaves like settimeout(0): connect answers
-- 'timeout' and the connection is made, or not, afterwards.
local function fake_socket(connects_at_once)
    local S = { made = {} }
    function S.tcp()
        local t = { state = 'new', sent = '', closed = false }
        function t:settimeout(v) self.timeout = v end
        function t:connect(host, port)
            self.host, self.port, self.connect_timeout = host, port, self.timeout
            if connects_at_once then self.state = 'connected'; return 1 end
            self.state = 'pending'
            return nil, 'timeout'
        end
        function t:getpeername() if self.state == 'connected' then return '127.0.0.1', 17302 end return nil, 'getpeername failed' end
        function t:send(str) if self.state ~= 'connected' then return nil, 'closed' end self.sent = self.sent .. str; return #str end
        function t:receive() if self.state ~= 'connected' then return nil, 'closed', '' end return nil, 'timeout', '' end
        function t:close() self.closed = true; self.state = 'closed' end
        S.made[#S.made + 1] = t
        return t
    end
    -- writable: connected, or (as Linux reports a refusal) failed
    function S.select(_, w, timeout)
        S.select_timeout = timeout
        local out = {}
        for _, t in ipairs(w or {}) do
            if t.state == 'connected' or t.state == 'failed' then out[#out + 1] = t; out[t] = #out end
        end
        return {}, out, (#out == 0) and 'timeout' or nil
    end
    return S
end
local function plain(fs)
    logs = {}
    return HS.new{ socket = fs, net = net, DCS = DCS, encode = F.json_encode, decode = F.json_decode,
                   log = function(str) logs[#logs + 1] = str end,
                   cfg = { host = '127.0.0.1', port = 17302, admin_token = 'secret-token-123456', retry_s = 5, server_name = 'near' } }
end
local function count_logged(str) local n = 0; for _, l in ipairs(logs) do if l:find(str, 1, true) then n = n + 1 end end return n end

local fs = fake_socket()
local p = plain(fs)
p:tick(0)
local t1 = fs.made[1]
check('plain link: connect asked for with no wait', #fs.made == 1 and t1.connect_timeout == 0 and t1.host == '127.0.0.1' and t1.port == 17302,
    t1 and t1.connect_timeout)
p:tick(0.2); p:tick(0.4)
check('plain link: one socket while it connects, looked at without waiting', #fs.made == 1 and fs.select_timeout == 0 and not t1.closed, fs.select_timeout)
check('plain link: nothing sent before it is connected', t1.sent == '')
t1.state = 'connected'; p:tick(0.6)
local first = t1.sent:match('^([^\n]+)\n')
local h1 = first and F.json_decode(first)
check('plain link: hello once connected', h1 and h1.type == 'hello' and h1.token == 'secret-token-123456' and h1.server == 'near', first)
check('plain link: says it is up', count_logged('hub link up 127.0.0.1:17302') == 1)

fs = fake_socket(true)
p = plain(fs); p:tick(0)
check('plain link: a connect that is done at once', fs.made[1].sent:find('"type":"hello"', 1, true) ~= nil, fs.made[1].sent)

-- a hub that never answers (or, on Windows, one that refuses: LuaSocket's
-- select does not show that): given up after 3 s, then again after retry_s
fs = fake_socket()
p = plain(fs); p:tick(0)
for i = 1, 14 do p:tick(i * 0.2) end
check('silent hub: still waiting at 2.8 s', #fs.made == 1 and not fs.made[1].closed)
p:tick(3.0)
check('silent hub: given up at 3 s, socket closed', fs.made[1].closed and count_logged('hub not reachable at 127.0.0.1:17302') == 1, logs[#logs])
p:tick(7.9); check('silent hub: waits retry_s', #fs.made == 1, #fs.made)
p:tick(8.0); check('silent hub: tries again', #fs.made == 2 and fs.made[2].connect_timeout == 0, #fs.made)
p:tick(11.0); p:tick(16.0); p:tick(18.0)        -- the second try ends at 11, the third starts at 16
check('silent hub: said once, not on every try', #fs.made == 3 and count_logged('hub not reachable') == 1, count_logged('hub not reachable'))
fs.made[3].state = 'connected'; p:tick(18.2)
check('silent hub: links when the hub comes up', count_logged('hub link up') == 1 and fs.made[3].sent ~= '')

-- a refusal that select does show (Linux): the socket is writable but has no peer
fs = fake_socket()
p = plain(fs); p:tick(0)
fs.made[1].state = 'failed'; p:tick(0.2)
check('refused: noticed at once, not taken for a link', fs.made[1].closed and fs.made[1].sent == '' and count_logged('hub not reachable') == 1
    and count_logged('hub link up') == 0)
p:tick(5.1); check('refused: waits retry_s', #fs.made == 1, #fs.made)
p:tick(5.3); check('refused: tries again', #fs.made == 2, #fs.made)

-- a hub that takes the connection and closes it (the real hub does this to a
-- wrong admin token): the next try waits retry_s, it does not come on the next tick
fs = fake_socket()
p = plain(fs); p:tick(0)
fs.made[1].state = 'connected'; p:tick(0.2)
check('closed by the hub: it was up', count_logged('hub link up') == 1)
fs.made[1].state = 'closed'; p:tick(0.4)
check('closed by the hub: link down, socket closed', count_logged('hub link down') == 1 and fs.made[1].closed, logs[#logs])
for i = 3, 24 do p:tick(i * 0.2) end
check('closed by the hub: waits retry_s', #fs.made == 1, #fs.made)
p:tick(5.0)
check('closed by the hub: tries again after retry_s', #fs.made == 2, #fs.made)
fs.made[2].state = 'connected'; p:tick(5.2); fs.made[2].state = 'closed'; p:tick(5.4)
for i = 28, 49 do p:tick(i * 0.2) end
check('closed by the hub again: still one try per retry_s', #fs.made == 2, #fs.made)
p:tick(10.0)
check('closed by the hub again: third try at 10 s', #fs.made == 3, #fs.made)

-- a link that had been up for a while and is lost is dialled again at once
fs = fake_socket()
p = plain(fs); p:tick(0)
fs.made[1].state = 'connected'; p:tick(0.2); p:tick(60)
fs.made[1].state = 'closed'; p:tick(60.2)
p:tick(60.4)
check('lost after a minute: dialled again on the next tick', #fs.made == 2 and count_logged('hub link down') == 1, #fs.made)

-- a socket library that cannot make a socket fails that tick; the next try
-- still waits retry_s (it was an error on every tick)
local asked = 0
p = plain({ tcp = function() asked = asked + 1; return nil, 'no sockets left' end, select = function() return {}, {} end })
local threw = 0
for i = 0, 24 do if not pcall(p.tick, p, i * 0.2) then threw = threw + 1 end end
check('no socket to be had: asked once in retry_s', asked == 1 and threw == 1, asked .. ' asked, ' .. threw .. ' errors')
pcall(p.tick, p, 5.0)
check('no socket to be had: asked again after retry_s', asked == 2, asked)

-- a select that fails ends that try: the link is not left "connecting" for good
fs = fake_socket()
fs.select = function() error('bad socket handed to select') end
p = plain(fs); p:tick(0)
local okTick = pcall(p.tick, p, 0.2)
check('select fails: that try is given up and its socket closed', okTick and fs.made[1].closed and count_logged('hub not reachable') == 1, logs[#logs])
p:tick(5.1); check('select fails: waits retry_s', #fs.made == 1, #fs.made)
p:tick(5.3); check('select fails: tries again', #fs.made == 2, #fs.made)

fs = fake_socket()
p = plain(fs); p:tick(0); p:close()
check('closing while it connects closes the socket', fs.made[1].closed)

print(string.format('test_hub_server: %d passed, %d failed', passed, failed))
if failed > 0 then error('test_hub_server failed') end
