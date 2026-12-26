-- ArmaTAK SADL gateway: the DCS server's side of the SADL hub.
--
-- Runs in the server's GameGUI hook (armatak_hub_server_hook.lua). Keeps a
-- link to the hub, authenticated with the admin token: TCP on this machine
-- (newline-delimited JSON), or, with cfg.url, out to a hub on another machine
-- over the pilots' TLS WebSocket (armatak_hub_link). It:
--   * reports the roster (player id, UCID, name, side, slot, unit, callsign,
--     group, group id, type) on every join / slot change / leave and every
--     `roster_s` seconds;
--   * hands each player the hub's pairing line with net.send_chat_to (the
--     client hook hides it); the host's own line goes in-process;
--   * shows tasking for jets without the mod as an F10 mark plus group text
--     (trigger.action.markToGroup / outTextForGroup in the mission).
--
-- Everything outside Lua (LuaSocket, net, DCS) is passed in, so this file is
-- tested offline (tests/test_hub_server.lua). Plain Lua 5.1.
local M = {}
local HL = require('armatak_hub_link')

local Server = {}
Server.__index = Server

-- Plain TCP carries the admin token readably, so only to this machine or a LAN.
local function plain_ok(host)
    if host == 'localhost' then return true end
    local a, b = tostring(host):match('^(%d+)%.(%d+)%.%d+%.%d+$')
    a, b = tonumber(a), tonumber(b)
    return a == 127 or a == 10 or (a == 192 and b == 168) or (a == 172 and b ~= nil and b >= 16 and b <= 31)
end

-- opts: socket (LuaSocket), net, DCS, encode, decode, log, local_pair(line),
--       transport = the DLL's WebSocket (see armatak_hub_link), for cfg.url
--       cfg = { host, port, url, pin, admin_token, roster_s, retry_s, server_name }
function M.new(opts)
    local c = opts.cfg or {}
    local self = setmetatable({
        socket = opts.socket, net = opts.net, DCS = opts.DCS, encode = opts.encode, decode = opts.decode,
        log = opts.log or function() end, local_pair = opts.local_pair,
        host = c.host or '127.0.0.1', port = c.port or 17302, token = c.admin_token or '',
        roster_s = c.roster_s or 10, retry_s = c.retry_s or 5, name = c.server_name or 'dcs',
        tcp = nil, partial = '', outbuf = '', up = false, welcomed = false,
        connecting = nil, connect_deadline = 0,     -- a connect that has not been answered yet
        next_try = 0, next_roster = 0, dirty = true, marks = 0, last_roster = nil,
    }, Server)
    if c.url and c.url ~= '' then
        if not tostring(c.url):match('^wss://[^/%s]+') then
            self.off = 'url must start with wss:// (it carries the admin token)'
        elseif not opts.transport then
            self.off = 'url needs bin\\armatak_sadl.dll, which did not load'
        else
            self.link = HL.new{ transport = opts.transport, encode = opts.encode, decode = opts.decode,
                                log = function(s) self.log('hub: ' .. s) end,
                                hello = function() return { role = 'server', server = self.name } end }
            self.link:pair({ url = c.url, pin = c.pin, code = self.token, unit = 'the DCS server' }, 0)
        end
    elseif not plain_ok(self.host) then
        self.off = 'host ' .. tostring(self.host) .. ' is not this machine or a LAN address: set url and pin instead'
    end
    if self.off then self.log('hub link off: ' .. self.off) end
    return self
end

-- ------------------------------------------------------------ roster
-- The players in a unit's first seat. A multicrew second seat ("12_2") shares
-- the unit and is left out, so a unit has one entry.
function M.roster(net, DCS)
    local out = {}
    local okL, list = pcall(net.get_player_list)
    if not okL or type(list) ~= 'table' then return out end
    for _, id in ipairs(list) do
        local okI, info = pcall(net.get_player_info, id)
        if okI and type(info) == 'table' then
            local slot = tostring(info.slot or '')
            local base = slot:match('^(%d+)$')
            local e = { id = id, ucid = info.ucid or '', name = info.name or '', side = tonumber(info.side) or 0,
                        slot = slot, unit = '' }
            if base then
                local function prop(p)
                    local ok, v = pcall(DCS.getUnitProperty, base, p)
                    if ok and v ~= nil and v ~= '' then return v end
                    return nil
                end
                e.unit = prop(DCS.UNIT_NAME) or ''
                e.callsign = prop(DCS.UNIT_CALLSIGN)
                e.group = prop(DCS.UNIT_GROUPNAME)
                e.group_id = tonumber(prop(DCS.UNIT_GROUP_MISSION_ID) or '')
                local okT, ty = pcall(DCS.getUnitType, base)
                e.unit_type = okT and ty or nil
            end
            out[#out + 1] = e
        end
    end
    return out
end

-- ------------------------------------------------------------ F10 fallback
-- Mission-environment Lua that shows `lines` to the unit's group and puts an
-- F10 mark at lat/lon (when given) for that group only.
function M.fallback_code(f, mark_id)
    local text = table.concat(f.lines or {}, '\n')
    local mark = ''
    if tonumber(f.lat) and tonumber(f.lon) then
        mark = string.format([[
local p = coord.LLtoLO(%.7f, %.7f, 0)
p.y = land.getHeight({ x = p.x, y = p.z })
trigger.action.markToGroup(%d, %q, p, gid, true)]], f.lat, f.lon, mark_id, (f.lines and f.lines[1] or 'TASKING'))
    end
    return string.format([[
local u = Unit.getByName(%q)
if not u or not u:getGroup() then return end
local gid = u:getGroup():getID()
trigger.action.outTextForGroup(gid, %q, 60)
trigger.action.outSoundForGroup(gid, 'radio click.ogg')%s
]], tostring(f.unit), text, mark)
end

-- ------------------------------------------------------------ link
function Server:send(tbl)
    if self.link then return self.link:send(tbl) and true or false end
    if not self.up then return false end
    local ok, json = pcall(self.encode, tbl)
    if not ok then return false end
    self.outbuf = self.outbuf .. json .. '\n'
    return self:flush()
end

function Server:flush()
    while self.up and #self.outbuf > 0 do
        local n, err, last = self.tcp:send(self.outbuf)
        n = n or last or 0
        if n > 0 then self.outbuf = self.outbuf:sub(n + 1) end
        if err == 'timeout' then return true end
        if err then self:drop('send: ' .. tostring(err)); return false end
    end
    return true
end

function Server:drop(why)
    if self.connecting then pcall(function() self.connecting:close() end) end
    if self.tcp then pcall(function() self.tcp:close() end) end
    if self.up then self.log('hub link down: ' .. tostring(why)) end
    self.tcp, self.up, self.welcomed, self.partial, self.outbuf, self.connecting = nil, false, false, '', '', nil
end

-- How long a connect may stay unanswered. On this machine or a LAN it takes
-- milliseconds; a hub that is not there says nothing, or (Windows) refuses in
-- a way LuaSocket's select does not show.
local CONNECT_S = 3

-- Start a connection. This runs in the DCS server's simulation thread, so it
-- never waits (a connect with a timeout held the game for that long on every
-- try while the hub was down): tick() looks at it again with connect_poll().
function Server:connect(now)
    -- One try per retry_s, whatever becomes of this one: a connect that fails
    -- or throws, and a hub that takes the connection and then closes it (a
    -- wrong admin token), which would otherwise be dialled again on every tick.
    self.next_try = now + self.retry_s
    local tcp = self.socket.tcp()
    tcp:settimeout(0)
    local ok, err = tcp:connect(self.host, self.port)
    if ok then return self:connected(tcp) end
    if err ~= 'timeout' then return self:connect_failed(tcp, err, now) end
    self.connecting, self.connect_deadline = tcp, now + CONNECT_S
    return false
end

function Server:connect_poll(now)
    local tcp = self.connecting
    local ok, state = pcall(function()
        local _, writable = self.socket.select(nil, { tcp }, 0)
        if not (writable and writable[1]) then return 'waiting' end
        -- Writable is a finished connect, or one that failed (Linux shows a
        -- refusal this way): only a connected socket has a peer.
        return tcp:getpeername() and 'up' or 'refused'
    end)
    -- a socket call that throws ends this try; it must not leave the link "connecting" for good
    if not ok then return self:connect_failed(tcp, 'connect: ' .. tostring(state), now) end
    if state == 'up' then return self:connected(tcp) end
    if state == 'refused' then return self:connect_failed(tcp, 'connection refused', now) end
    if now >= self.connect_deadline then return self:connect_failed(tcp, 'no answer in ' .. CONNECT_S .. ' s', now) end
    return false
end

function Server:connect_failed(tcp, err, now)
    pcall(function() tcp:close() end)
    self.connecting, self.next_try = nil, now + self.retry_s
    if self.last_err ~= err then self.log('hub not reachable at ' .. self.host .. ':' .. self.port .. ': ' .. tostring(err)) end
    self.last_err = err
    return false
end

function Server:connected(tcp)
    self.connecting = nil
    self.tcp, self.up, self.last_err = tcp, true, nil
    self.log('hub link up ' .. self.host .. ':' .. self.port)
    self:send({ type = 'hello', version = 1, token = self.token, server = self.name })
    self.dirty = true
    return true
end

function Server:roster_changed() self.dirty = true end

function Server:handle(m, now)
    if m.type == 'welcome' then
        self.welcomed = true
        self.log('hub welcome (hub ' .. tostring(m.hub) .. ')')
        self.dirty = true
    elseif m.type == 'pair' then
        local id = tonumber(m.player_id)
        if not id or type(m.line) ~= 'string' then return end
        local okM, me = pcall(self.net.get_my_player_id)
        if okM and me == id and self.local_pair then
            pcall(self.local_pair, m.line)
            self.log('pairing for ' .. tostring(m.unit) .. ' (this PC)')
        else
            local ok, err = pcall(self.net.send_chat_to, m.line, id)
            self.log('pairing for ' .. tostring(m.unit) .. ' -> player ' .. id .. (ok and '' or (' FAILED ' .. tostring(err))))
        end
    elseif m.type == 'fallback' then
        self.marks = self.marks + 1
        local code = M.fallback_code(m, 7300000 + self.marks)
        local ok, err = pcall(self.net.dostring_in, 'mission', 'a_do_script(' .. string.format('%q', code) .. ')')
        self.log('fallback ' .. tostring(m.ref) .. ' for ' .. tostring(m.unit) .. ': ' .. (ok and 'sent' or ('FAILED ' .. tostring(err))))
        self:send({ type = 'fallback_result', ref = m.ref, ok = ok, err = (not ok) and tostring(err) or nil })
    end
end

function Server:send_roster(now)
    if not self.dirty and now < self.next_roster then return end
    self.dirty, self.next_roster = false, now + self.roster_s
    self:send({ type = 'roster', players = M.roster(self.net, self.DCS) })
end

function Server:tick(now)
    if self.off then return end
    if self.link then
        for _, m in ipairs(self.link:tick(now)) do self:handle(m, now) end
        if self.link:linked() then self:send_roster(now) end
        return
    end
    if not self.up then
        if self.connecting then self:connect_poll(now)
        elseif now >= self.next_try then self:connect(now) end
        if not self.up then return end
    end
    -- Read every complete line.
    for _ = 1, 100 do
        local line, err, part = self.tcp:receive('*l', self.partial)
        if line then
            self.partial = ''
            local ok, m = pcall(self.decode, line)
            if ok and type(m) == 'table' then self:handle(m, now) end
        else
            self.partial = part or ''
            if err ~= 'timeout' then self:drop('receive: ' .. tostring(err)); return end
            break
        end
    end
    if not self.flush(self) then return end
    self:send_roster(now)
end

function Server:close()
    if self.link then self.link:reset('closed') end
    self:drop('closed')
end

return M
