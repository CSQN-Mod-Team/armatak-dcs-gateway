-- armatak_dl_link.lua
-- Carries composer messages between DCS clients over DCS's own multiplayer
-- chat, so a Combined Arms player's message reaches the pilot's client (where
-- the DCS Data Gateway DLL runs) on any server, with no extra ports or IPs.
--
-- A message is JSON, split into chat lines:
--   ~DL1|<msgid>|<seq>/<total>|<to unit or *>|<chunk>
-- The receiver reassembles the chunks. Both hooks hide these lines from the
-- chat window (install_chat_filter), so players do not see them.
-- Pure Lua 5.1 apart from install_chat_filter; unit-tested offline.
local M = {}

M.PREFIX = '~DL1|'
M.MAX_CHUNK = 180       -- payload characters per chat line
M.EXPIRE = 30           -- seconds to wait for the rest of a message

function M.is_envelope(text)
    return type(text) == 'string' and text:sub(1, #M.PREFIX) == M.PREFIX
end

-- Short id from a counter and the clock: letters and digits only.
local counter = 0
function M.new_id(now)
    counter = (counter + 1) % 1296
    local t = math.floor((now or os.time()) * 10) % 46656
    local digits = '0123456789abcdefghijklmnopqrstuvwxyz'
    local function b36(n, w)
        local s = ''
        for _ = 1, w do local d = n % 36; s = digits:sub(d + 1, d + 1) .. s; n = math.floor(n / 36) end
        return s
    end
    return b36(t, 3) .. b36(counter, 2)
end

-- Split a payload into envelope lines.
function M.chunks(payload, msgid, to_unit, maxlen)
    maxlen = maxlen or M.MAX_CHUNK
    local to = (to_unit and to_unit ~= '') and to_unit:gsub('|', '/') or '*'
    local parts = {}
    local n = math.max(1, math.ceil(#payload / maxlen))
    for i = 1, n do
        parts[i] = string.format('%s%s|%d/%d|%s|%s', M.PREFIX, msgid, i, n, to,
            payload:sub((i - 1) * maxlen + 1, i * maxlen))
    end
    return parts
end

-- Parse one envelope line -> msgid, seq, total, to, chunk (or nil).
function M.parse(text)
    if not M.is_envelope(text) then return nil end
    local body = text:sub(#M.PREFIX + 1)
    local id, seq, total, to, chunk = body:match('^([%w]+)|(%d+)/(%d+)|([^|]*)|(.*)$')
    if not id then return nil end
    seq, total = tonumber(seq), tonumber(total)
    if seq < 1 or total < 1 or seq > total or total > 64 then return nil end
    return id, seq, total, to, chunk
end

-- Reassembler: feed(from, text, now) -> payload, to, msgid when a message is
-- complete; nil otherwise. Partial messages expire after M.EXPIRE seconds.
function M.new_reassembler()
    local pending, done = {}, {}
    local r = {}
    -- The same line can arrive twice (chat callback and chat history poll):
    -- completed messages are remembered for 2 * M.EXPIRE and not repeated.
    function r.feed(from, text, now)
        now = now or 0
        for k, p in pairs(pending) do
            if now - p.t > M.EXPIRE then pending[k] = nil end
        end
        for k, t in pairs(done) do
            if now - t > 2 * M.EXPIRE then done[k] = nil end
        end
        local id, seq, total, to, chunk = M.parse(text)
        if not id then return nil end
        local key = tostring(from) .. ':' .. id
        if done[key] then return nil end
        local p = pending[key]
        if not p or p.total ~= total then
            p = { total = total, got = 0, parts = {}, t = now, to = to }
            pending[key] = p
        end
        if not p.parts[seq] then p.parts[seq] = chunk; p.got = p.got + 1 end
        if p.got < p.total then return nil end
        pending[key] = nil
        done[key] = now
        return table.concat(p.parts), (p.to ~= '*' and p.to or nil), id
    end
    function r.count()
        local n = 0
        for _ in pairs(pending) do n = n + 1 end
        return n
    end
    return r
end

-- Hide envelope lines from DCS's chat window. `chat` is the mul_chat module
-- (require('mul_chat') in the GameGUI state). Safe to call more than once.
function M.install_chat_filter(chat)
    if type(chat) ~= 'table' or type(chat.onChatMessage) ~= 'function' then return false end
    if chat.__armatak_dl_filtered then return true end
    local orig = chat.onChatMessage
    chat.onChatMessage = function(message, ...)
        -- ~DL1| composer envelopes and ~SH1| hub pairing lines (armatak_hub_link)
        if M.is_envelope(message) or (type(message) == 'string' and message:sub(1, 5) == '~SH1|') then return end
        return orig(message, ...)
    end
    chat.__armatak_dl_filtered = true
    return true
end

return M
