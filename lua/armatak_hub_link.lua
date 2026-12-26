-- ArmaTAK SADL gateway: client link to the SADL hub (WAN transport).
--
-- In hub mode the pilot's client dials OUT to the hub over one TLS WebSocket
-- (the DLL's ws_* functions, WinHTTP), so the pilot opens no port and needs
-- no VPN. The server's hook sends each player a one-time pairing line with
-- net.send_chat_to (hidden from the chat window):
--
--   ~SH1|<hub url>|<certificate pin>|<code>|<unit>
--
-- The link connects to <hub url>, checks the hub's certificate against
-- <pin> (base64url SHA-256 of its DER, done in the DLL before anything is
-- sent), says hello with <code>, and then carries JSON both ways:
--
--   hub -> client  welcome, deliver {ref, msg = cas_request|dl_message},
--                  cot {ref, xml, context = {xml...}}, pong, bye, error
--   client -> hub  hello, ping, cas_status/cas_response/dl_status {ref,...},
--                  spi/spi_stop, cot_out {xml}
--
-- This file is the state machine only: no sockets, no DCS calls. The
-- transport is passed in, so it is tested offline (tests/test_hub_link.lua).
-- Plain Lua 5.1.
local M = {}

M.PAIR_PREFIX = '~SH1|'

function M.is_pair_line(s)
    return type(s) == 'string' and s:sub(1, #M.PAIR_PREFIX) == M.PAIR_PREFIX
end

-- { url, pin, code, unit } from a pairing line, or nil.
function M.parse_pair(line)
    if not M.is_pair_line(line) then return nil end
    local url, pin, code, unit = line:sub(#M.PAIR_PREFIX + 1):match('^([^|]+)|([^|]*)|([^|]+)|(.*)$')
    if not url or not (url:match('^wss://[^/%s]+') or url:match('^ws://[^/%s]+')) then return nil end
    if #code > 64 or #pin > 64 or #url > 200 then return nil end
    -- A pin can only be checked on a TLS connection. With ws:// it would be
    -- dropped without a word and the pairing code sent in the clear.
    if pin ~= '' and not url:match('^wss://') then return nil end
    return { url = url, pin = pin, code = code, unit = unit }
end

local Link = {}
Link.__index = Link

-- opts:
--   transport = { open(url, pin) -> ok, err;  send(text) -> ok, err;
--                 poll() -> { text... }, state ('connecting'|'open'|'closed'|'failed'), err;
--                 close() }
--   encode(tbl) -> json, decode(json) -> tbl
--   log(s), hello() -> table of extra hello fields (unit, mod, dll, dcs)
--   ping_s (15), timeout_s (45), backoff ({ 2, 5, 10, 30 }), refused_retry_s (60)
--   wall() -> epoch seconds (os.time): this PC's clock, compared with the hub's
function M.new(opts)
    local self = setmetatable({
        t = opts.transport, encode = opts.encode, decode = opts.decode,
        log = opts.log or function() end, hello = opts.hello or function() return {} end,
        ping_s = opts.ping_s or 15, timeout_s = opts.timeout_s or 45,
        wall = opts.wall or os.time, offsets = {},
        backoff = opts.backoff or { 2, 5, 10, 30 }, refused_retry_s = opts.refused_retry_s or 60,
        target = nil, state = 'idle', why = 'not paired', fails = 0, retry_at = 0,
        last_rx = 0, last_ping = 0, welcome = nil, linked_at = nil, ever_linked = false,
    }, Link)
    return self
end

function Link:set_state(s, why)
    if s ~= self.state or why ~= self.why then
        self.log('state ' .. self.state .. ' -> ' .. s .. (why and (' (' .. tostring(why) .. ')') or ''))
    end
    self.state, self.why = s, why
end

-- A new pairing (from the chat line or the config). Same target: no change.
function Link:pair(p, now)
    if type(p) ~= 'table' or not p.url or not p.code then return false end
    local t = self.target
    if t and t.url == p.url and t.code == p.code and t.pin == p.pin and self.state ~= 'refused' then return false end
    self:close('new pairing')
    self.target = { url = p.url, pin = p.pin or '', code = p.code, unit = p.unit }
    self.fails, self.retry_at = 0, now
    self:set_state('wait', 'paired for ' .. tostring(p.unit or '?') .. ' at ' .. p.url)
    return true
end

function Link:close(why)
    if self.state == 'connecting' or self.state == 'hello' or self.state == 'linked' then
        pcall(self.t.close)
    end
    self.welcome, self.linked_at = nil, nil
    if why then self.why = why end
end

-- Forget the pairing (mission stop, leaving the server).
function Link:reset(why)
    self:close(why)
    self.target = nil
    self:set_state('idle', why or 'not paired')
end

function Link:fail(why, now)
    self:close()
    self.fails = self.fails + 1
    local wait = self.backoff[math.min(self.fails, #self.backoff)]
    self.retry_at = now + wait
    self:set_state('wait', tostring(why) .. ', retry in ' .. wait .. ' s')
end

function Link:raw_send(tbl)
    local ok, json = pcall(self.encode, tbl)
    if not ok then return false, json end
    local okS, r, err = pcall(self.t.send, json)
    if not okS then return false, r end
    return r, err
end

-- Queue a message to the hub; only while linked. Returns true when sent.
function Link:send(tbl)
    if self.state ~= 'linked' then return false, 'not linked' end
    return self:raw_send(tbl)
end

function Link:linked() return self.state == 'linked' end

-- welcome and pong carry the hub's clock. A message read late (DCS stalled)
-- makes the hub look further behind than it is, so the largest of the last
-- few differences is the closest one.
function Link:clock_sample(time_ms)
    if type(time_ms) ~= 'number' then return end
    local o = self.offsets
    o[#o + 1] = time_ms / 1000 - self.wall()
    if #o > 8 then table.remove(o, 1) end
end

-- Seconds since the hub sent a message stamped hub_ms, or nil when the hub
-- does not say (an older hub).
function Link:age(hub_ms)
    if type(hub_ms) ~= 'number' or #self.offsets == 0 then return nil end
    return math.max(0, self.wall() + math.max(unpack(self.offsets)) - hub_ms / 1000)
end

-- One line for the log / cockpit: "hub linked as Hog 1-1", "hub: wait (...)".
function Link:status()
    if self.state == 'linked' then return 'hub linked as ' .. tostring(self.welcome and self.welcome.unit) end
    return 'hub ' .. self.state .. (self.why and (' (' .. tostring(self.why) .. ')') or '')
end

-- Drive the link; returns the hub's messages for the gateway (deliver, cot...).
function Link:tick(now)
    local out = {}
    if self.state == 'idle' then return out end
    if self.state == 'wait' or self.state == 'refused' then
        if not self.target or now < self.retry_at then return out end
        local ok, okO, err = pcall(self.t.open, self.target.url, self.target.pin)
        if not ok or not okO then self:fail('open failed: ' .. tostring(ok and err or okO), now); return out end
        self.opened_at = now
        self:set_state('connecting', self.target.url)
        return out
    end
    local okP, msgs, st, err = pcall(self.t.poll)
    if not okP then self:fail('poll: ' .. tostring(msgs), now); return out end
    for _, text in ipairs(msgs or {}) do
        self.last_rx = now
        local okD, m = pcall(self.decode, text)
        if okD and type(m) == 'table' then
            local typ = m.type
            if typ == 'welcome' and self.state == 'hello' then
                self.welcome, self.linked_at, self.fails = m, now, 0
                self.offsets = {}
                self:clock_sample(m.time_ms)
                self.ever_linked = true
                self:set_state('linked', 'as ' .. tostring(m.unit or self.target.unit) .. ', hub ' .. tostring(m.hub))
                out[#out + 1] = m
            elseif typ == 'pong' then
                self:clock_sample(m.time_ms)
            elseif typ == 'error' then
                self:close()
                self.retry_at = now + self.refused_retry_s
                self:set_state('refused', m.reason or 'refused')
                return out
            elseif typ == 'bye' then
                self:fail('hub closed the link: ' .. tostring(m.reason), now)
                return out
            elseif self.state == 'linked' then
                out[#out + 1] = m
            end
        end
    end
    if st == 'failed' or st == 'closed' then
        self:fail('connection ' .. st .. (err and (': ' .. tostring(err)) or ''), now)
        return out
    end
    if self.state == 'connecting' then
        if st == 'open' then
            local hello = self.hello() or {}
            hello.type, hello.version, hello.code = 'hello', 1, self.target.code
            local ok, e = self:raw_send(hello)
            if not ok then self:fail('hello: ' .. tostring(e), now); return out end
            self.last_rx = now
            self:set_state('hello', nil)
        elseif now - (self.opened_at or now) > self.timeout_s then
            self:fail('connect timeout', now)
        end
    elseif self.state == 'hello' then
        if now - self.last_rx > self.timeout_s then self:fail('no welcome', now) end
    elseif self.state == 'linked' then
        if now - self.last_rx > self.timeout_s then self:fail('hub silent for ' .. self.timeout_s .. ' s', now); return out end
        if now - self.last_ping >= self.ping_s then
            self.last_ping = now
            self:raw_send({ type = 'ping', t = now })
        end
    end
    return out
end

return M
