-- armatak_jtac_marks.lua  (mission scripting environment, runs on the server)
--
-- Relays F10 map marks to the JTAC client (armatak_dl_composer_hook) of every
-- player on the mark's coalition, so a JTAC picks a target by double-clicking
-- the F10 map. Each add / change / remove goes out as {"type":"dl_mark",...}
-- JSON in the composer's hidden chat lines (~DL1|...), via the mission
-- environment's `net` singleton.
--
-- Load it with a mission trigger (ONCE / TIME MORE 1 -> DO SCRIPT FILE), or
-- let the gateway hook on the server load it (needs net.dostring_in, see
-- README). Safe to load twice.
if ARMATAK_JTAC_MARKS then return end
ARMATAK_JTAC_MARKS = { sent = 0, errors = 0 }

local PREFIX, MAX_CHUNK = '~DL1|', 180
local counter = 0

local function esc(s)
    return '"' .. tostring(s):gsub('[%c"\\]', function(c)
        if c == '"' then return '\\"' elseif c == '\\' then return '\\\\' end
        return string.format('\\u%04x', c:byte())
    end) .. '"'
end

local function json(t)
    local parts = {}
    for k, v in pairs(t) do
        local val
        if type(v) == 'number' then val = string.format('%.7g', v)
            if v ~= v or v == math.huge or v == -math.huge then val = '0' end
        elseif type(v) == 'boolean' then val = tostring(v)
        else val = esc(v) end
        parts[#parts + 1] = esc(k) .. ':' .. val
    end
    table.sort(parts)
    return '{' .. table.concat(parts, ',') .. '}'
end

local function chunks(payload)
    counter = (counter + 1) % 46656
    local digits = '0123456789abcdefghijklmnopqrstuvwxyz'
    local id, n = 'm', counter
    for _ = 1, 3 do local d = n % 36; id = id .. digits:sub(d + 1, d + 1); n = math.floor(n / 36) end
    local out = {}
    local total = math.max(1, math.ceil(#payload / MAX_CHUNK))
    for i = 1, total do
        out[i] = string.format('%s%s|%d/%d|*|%s', PREFIX, id, i, total,
            payload:sub((i - 1) * MAX_CHUNK + 1, i * MAX_CHUNK))
    end
    return out
end

local function sendToCoalition(coalitionId, payload)
    local lines = chunks(payload)
    for _, pid in ipairs(net.get_player_list() or {}) do
        local side = net.get_player_info(pid, 'side')
        if coalitionId == nil or coalitionId < 0 or side == coalitionId then
            for _, line in ipairs(lines) do net.send_chat_to(line, pid) end
            ARMATAK_JTAC_MARKS.sent = ARMATAK_JTAC_MARKS.sent + 1
        end
    end
end

local E = world.event
local handler = {}
function handler:onEvent(e)
    if e.id ~= E.S_EVENT_MARK_ADDED and e.id ~= E.S_EVENT_MARK_CHANGE and e.id ~= E.S_EVENT_MARK_REMOVED then return end
    local ok, err = pcall(function()
        local m = { type = 'dl_mark', idx = e.idx, text = e.text or '', coalition = e.coalition or -1,
                    removed = (e.id == E.S_EVENT_MARK_REMOVED) }
        if e.pos then
            local lat, lon = coord.LOtoLL(e.pos)
            m.lat, m.lon = lat, lon
            m.alt_m = land.getHeight({ x = e.pos.x, y = e.pos.z })
        end
        sendToCoalition(e.coalition, json(m))
    end)
    if not ok then
        ARMATAK_JTAC_MARKS.errors = ARMATAK_JTAC_MARKS.errors + 1
        env.info('DCS Data Gateway JTAC marks: ' .. tostring(err))
    end
end
world.addEventHandler(handler)
env.info('DCS Data Gateway JTAC marks relay loaded')
