-- ArmaTAK SADL gateway: datalink INPUT (CoT).
--
-- Turns ATAK-MIL CoT 9-lines from the network into the gateway's own
-- `cas_request` (the same JSON ArmaTAK sends), so the hook injects it exactly
-- like an ArmaTAK 9-line. TAK protocol v1 protobuf (decoded by the DLL's
-- takproto_decode) or plain XML. IP / egress / friendly points are taken from
-- the other CoT events seen (by UID).
--
-- Add-on inputs (e.g. the private J/K-series add-on) build their own
-- cas_requests and hand them to Translator:hold(), which holds each for
-- `hold_s` seconds and drops it when a CoT 9-line (or a held request with a
-- higher priority) for a target within `match_m` arrives. This file knows
-- nothing about those formats. Plain Lua 5.1, tested offline.
local M = {}

local M_PER_NM = 1852.0

---------------------------------------------------------------- xml helpers
local function pesc(s) return (s:gsub('[%^%$%(%)%%%.%[%]%*%+%-%?]', '%%%0')) end

local function unescape(s)
    return (s:gsub('&quot;', '"'):gsub('&apos;', "'"):gsub('&lt;', '<'):gsub('&gt;', '>'):gsub('&amp;', '&'))
end

-- Opening tags named `tag` (exact name), as their attribute text.
local function tags(xml, tag)
    local out, pos = {}, 1
    local pat = '<' .. pesc(tag) .. '([%s/>])'
    while true do
        local s, e = xml:find(pat, pos)
        if not s then break end
        local close = xml:find('>', e, true) or #xml
        out[#out + 1] = xml:sub(e, close)
        pos = close + 1
    end
    return out
end

local function get(attrs, name)
    local v = attrs:match('%s' .. pesc(name) .. '="([^"]*)"')
    return v and unescape(v) or nil
end

function M.attr(xml, tag, name)
    for _, a in ipairs(tags(xml, tag)) do
        local v = get(' ' .. a, name)
        if v then return v end
    end
    return nil
end

function M.all_attr(xml, tag, name)
    local out = {}
    for _, a in ipairs(tags(xml, tag)) do
        local v = get(' ' .. a, name)
        if v then out[#out + 1] = v end
    end
    return out
end

function M.section(xml, name)
    local a = xml:find('<' .. name, 1, true)
    local b = xml:find('</' .. name .. '>', 1, true)
    if a and b and b > a then return xml:sub(a, b - 1) end
    return ''
end

-- A CoT event as a table: { uid, type, how, lat, lon, hae, callsign, detail }.
-- `ev` is either the DLL's takproto_decode table or a plain XML string.
-- A finite number, or nil: "nan" and "inf" in a CoT point (text or protobuf
-- double) must not reach string.format('%d') or a mission script.
local function fnum(v)
    v = tonumber(v)
    if not v or v ~= v or v == math.huge or v == -math.huge then return nil end
    return v
end
M.fnum = fnum
local function point(lat, lon, hae)
    lat, lon = fnum(lat), fnum(lon)
    if lat and lon and (lat < -90 or lat > 90 or lon < -180 or lon > 180) then lat, lon = nil, nil end
    if not (lat and lon) then lat, lon = nil, nil end
    return lat, lon, fnum(hae) or 0
end

function M.event(ev)
    if type(ev) == 'table' then
        local cs = ev.callsign
        if (not cs or cs == '') and ev.detail then cs = M.attr(ev.detail, 'contact', 'callsign') end
        local lat, lon, hae = point(ev.lat, ev.lon, ev.hae)
        return { uid = ev.uid or '', type = ev.type or '', how = ev.how or '',
                 lat = lat, lon = lon, hae = hae, callsign = cs or '',
                 detail = ev.detail or '' }
    end
    if type(ev) ~= 'string' or not ev:find('<event', 1, true) then return nil end
    local lat, lon, hae = point(M.attr(ev, 'point', 'lat'), M.attr(ev, 'point', 'lon'), M.attr(ev, 'point', 'hae'))
    return { uid = M.attr(ev, 'event', 'uid') or '', type = M.attr(ev, 'event', 'type') or '',
             how = M.attr(ev, 'event', 'how') or '',
             lat = lat, lon = lon, hae = hae,
             callsign = M.attr(ev, 'contact', 'callsign') or '', detail = M.section(ev, 'detail') }
end

local function valid_laser_code(c)
    return #c == 4 and c:match('^1[1-7][1-8][1-8]$') ~= nil
end

-- ATAK-MIL <nineline> attributes, mirroring ArmaTAK src/ninelines.rs
-- (and the add-on's reference cot.py). nil when the event carries no 9-line.
function M.parse_nineline(e)
    if not e or not e.detail:find('<nineline[%s/>]') then return nil end
    local x = e.detail
    local function g(n) return M.attr(x, 'nineline', n) or '' end
    local code = g('line_7_code')
    local attack = M.section(x, 'nineLineMunitions')
    local weapons = M.all_attr(attack, 'weapon', 'name')
    local remarks = {}
    for _, t in ipairs(M.all_attr(x, 'ninelinestatMap', 'threat0')) do
        local p = {}
        for part in (t .. ','):gmatch('([^,]*),') do p[#p + 1] = part end
        if #p >= 3 then remarks[#remarks + 1] = 'Threat ' .. p[3]:match('^%s*(.-)%s*$') .. ' (' .. p[2]:match('^%s*(.-)%s*$') .. ')' end
    end
    if #weapons > 0 then remarks[#remarks + 1] = 'Munitions ' .. table.concat(weapons, ', ') end
    local tw = M.all_attr(M.section(x, 'targetMunitions'), 'weapon', 'name')
    if #tw > 0 then remarks[#remarks + 1] = 'Target weapons ' .. table.concat(tw, ', ') end
    if g('line_dci') ~= '' then remarks[#remarks + 1] = 'DCI ' .. g('line_dci') end
    local cats = M.all_attr(attack, 'category', 'name')
    return {
        uid = e.uid, callsign = e.callsign,
        lat = e.lat, lon = e.lon, hae = e.hae,
        type_of_control = g('cas_toc'), method_of_attack = g('cas_moc'),
        ip_name = g('line_1'), ip_uid = g('line_1_uid'),
        heading = g('line_2'), distance = g('line_3'),
        description = g('line_5_description'),
        mark_type = g('line_7'), laser_code = valid_laser_code(code) and code or '',
        friendly_uid = g('closestUID'),
        egress_name = g('line_9'), egress_uid = g('line_9_uid'),
        egress_heading = g('line_9_heading'), egress_distance = g('line_9_distance'),
        egress_pull = g('line_9_pull'),
        remarks = table.concat(remarks, '; '),
        sender = M.attr(x, 'creator', 'callsign') or '',
        sender_uid = M.attr(x, 'creator', 'uid') or M.attr(x, 'link', 'uid') or '',
        munition_category = cats[1] or '',
        munition = weapons[1] and weapons[1]:gsub('%[.*$', ''):match('^%s*(.-)%s*$') or '',
    }
end

-- Who a CoT event is addressed to: its <marti><dest uid= callsign=/> entries
-- (ATAK and TAK Server routing). An empty list = sent to everyone.
function M.dests(e)
    local out = {}
    local marti = e and M.section(e.detail or '', 'marti') or ''
    if marti == '' then return out end
    for _, a in ipairs(tags(marti, 'dest')) do
        local d = { uid = get(' ' .. a, 'uid'), callsign = get(' ' .. a, 'callsign') }
        if (d.uid and d.uid ~= '') or (d.callsign and d.callsign ~= '') then out[#out + 1] = d end
    end
    return out
end

-- 'me' when a dest names own_uid or own_callsign (callsign case and spaces
-- ignored), 'other' when it names someone else, 'all' when it names no one.
function M.addressed_to(e, own_uid, own_callsign)
    local ds = M.dests(e)
    if #ds == 0 then return 'all' end
    local function norm(s) return (tostring(s or ''):upper():gsub('[%s%-]', '')) end
    local cs = norm(own_callsign)
    for _, d in ipairs(ds) do
        if (own_uid and d.uid == own_uid) or (cs ~= '' and norm(d.callsign) == cs) then return 'me' end
    end
    return 'other'
end

---------------------------------------------------------------- geometry
local RAD = math.pi / 180

function M.dist_m(a_lat, a_lon, b_lat, b_lon)
    local x = (b_lon - a_lon) * RAD * math.cos((a_lat + b_lat) * RAD / 2)
    local y = (b_lat - a_lat) * RAD
    return 6371000 * math.sqrt(x * x + y * y)
end

function M.bearing(a_lat, a_lon, b_lat, b_lon)
    local x = (b_lon - a_lon) * math.cos((a_lat + b_lat) * RAD / 2)
    local y = b_lat - a_lat
    return (math.atan2(x, y) / RAD) % 360
end

-- Approximate magnetic variation (degrees east, 2020s) per DCS theatre, used
-- for line 8 only when the mission date is unknown (else armatak_wmm.lua).
M.THEATRE_MAGVAR = {
    Caucasus = 6.5, Syria = 5.5, PersianGulf = 2.5, Nevada = 11.5, MarianaIslands = -0.5,
    Normandy = 0.5, TheChannel = 0.5, SinaiMap = 4.5, Kola = 15.0, Afghanistan = 3.5, Iraq = 5.0,
    Falklands = -2.0, GermanyCW = 3.0,
}

local DIR8 = { 'N', 'NE', 'E', 'SE', 'S', 'SW', 'W', 'NW' }
-- "SW 2289M": where the friendlies are from the target, by magnetic bearing,
-- as the plugin shows it.
function M.friendly_text(t_lat, t_lon, f_lat, f_lon, magvar)
    local d = M.dist_m(t_lat, t_lon, f_lat, f_lon)
    local b = (M.bearing(t_lat, t_lon, f_lat, f_lon) - (magvar or 0)) % 360
    return string.format('%s %dM', DIR8[math.floor((b + 22.5) / 45) % 8 + 1], math.floor(d + 0.5))
end

---------------------------------------------------------------- translator
local Translator = {}
Translator.__index = Translator

-- opts: match_m / match_s (a held add-on request is a duplicate of a CoT
-- 9-line target), hold_s (how long a held request waits for the CoT),
-- repeat_s (same request not re-sent), mark_names (CoT line_7 code -> text),
-- magvar (degrees east, or function(lat, lon) -> degrees, for line 8's
-- direction), log(fn).
function M.new(opts)
    opts = opts or {}
    local t = setmetatable({
        match_m = opts.match_m or 150,
        match_s = opts.match_s or 600, hold_s = opts.hold_s or 2, repeat_s = opts.repeat_s or 30,
        magvar = opts.magvar or 0,
        mark_names = opts.mark_names or {},   -- L3: codes pass through; armatak_sadl_format.MARK_TYPES names them
        log = opts.log or function() end,
        points = {}, cot_targets = {}, held = {}, sent = {}, points_ttl = opts.points_ttl,
    }, Translator)
    return t
end

-- Remembered points (a 9-line's IP, egress and friendly refs) expire after
-- points_ttl seconds (default 6 h), so a long mission doesn't keep every CoT uid.
function Translator:remember(e)
    if e.uid ~= '' and e.lat and e.lon then
        local now = os.time()
        self.points[e.uid] = { lat = e.lat, lon = e.lon, hae = e.hae or 0, type = e.type, callsign = e.callsign, t = now }
        self.npoints = (self.npoints or 0) + 1
        if self.npoints >= 256 then
            self.npoints = 0
            local ttl = self.points_ttl or 21600
            for uid, p in pairs(self.points) do
                if now - (p.t or now) > ttl then self.points[uid] = nil end
            end
        end
    end
end

function M.envelope(id, src, now, origin, unit, nl, positions)
    return { type = 'cas_request', version = 1, id = id, via = 'link', source = src,
             received_ms = math.floor(now * 1000),
             recipient = { dcs_unit = unit }, coord_frame = 'wgs84', origin = origin,
             nineline = nl, positions = positions }
end

-- Not re-sending the same request (ATAK can repeat an event).
function Translator:fresh(key, now)
    for k, t in pairs(self.sent) do if now - t > self.repeat_s then self.sent[k] = nil end end
    if self.sent[key] then return false end
    self.sent[key] = now
    return true
end

-- A CoT event. Returns a cas_request or nil.
function Translator:cot(ev, src, now, unit)
    local e = M.event(ev)
    if not e then return nil end
    self:remember(e)
    local n = M.parse_nineline(e)
    if not n or not n.lat or not n.lon then return nil end
    local keep = {}
    for _, c in ipairs(self.cot_targets) do if now - c.t <= self.match_s then keep[#keep + 1] = c end end
    keep[#keep + 1] = { t = now, lat = n.lat, lon = n.lon, id = n.uid, prio = math.huge }
    self.cot_targets = keep
    for i = #self.held, 1, -1 do
        local h = self.held[i]
        if M.dist_m(h.lat, h.lon, n.lat, n.lon) <= self.match_m then
            self.log(h.req.origin .. ' ' .. h.req.id .. ' replaced by CoT 9-line ' .. n.uid)
            table.remove(self.held, i)
        end
    end
    local key = string.format('cot:%s:%.5f:%.5f:%s:%s', n.uid, n.lat, n.lon, n.heading, n.ip_name)
    if not self:fresh(key, now) then self.log('CoT 9-line ' .. n.uid .. ' repeated, not re-sent'); return nil end

    local pos = {}
    for k, uid in pairs({ ip = n.ip_uid, egress = n.egress_uid, friendly = n.friendly_uid }) do
        local p = uid ~= '' and self.points[uid]
        if p then pos[k] = { lat = string.format('%.6f', p.lat), lon = string.format('%.6f', p.lon),
                             hae = string.format('%.1f', p.hae), callsign = p.callsign } end
    end
    -- line 3 in metres: ATAK gives NM, except km for rotary wing
    -- (same rule as armatak_sadl_format.line3_metres and ArmaTAK)
    local dist = tonumber(n.distance)
    if dist then
        local km = (n.munition_category or ''):lower() == 'rotary'
        dist = dist * (km and 1000 or M_PER_NM)
    end
    local fr = self.points[n.friendly_uid]
    local nl = {
        uid = n.uid, callsign = n.callsign, sender = n.sender, sender_uid = n.sender_uid,
        lat = string.format('%.7f', n.lat), lon = string.format('%.7f', n.lon), hae = string.format('%.1f', n.hae or 0),
        type_of_control = n.type_of_control, method_of_attack = n.method_of_attack,
        ip_name = n.ip_name, ip_uid = n.ip_uid,
        heading = n.heading, distance = dist and string.format('%.1f', dist) or '',
        distance_m = dist and string.format('%.1f', dist) or nil,
        description = n.description, munition = n.munition, munition_category = n.munition_category,
        mark_type = self.mark_names[n.mark_type] or n.mark_type, laser_code = n.laser_code,
        friendly_uid = n.friendly_uid,
        friendly_text = fr and M.friendly_text(n.lat, n.lon, fr.lat, fr.lon,
            type(self.magvar) == 'function' and self.magvar(n.lat, n.lon) or tonumber(self.magvar)) or nil,
        egress_name = n.egress_name, egress_uid = n.egress_uid,
        egress_heading = n.egress_heading, egress_distance = n.egress_distance, egress_pull = n.egress_pull,
        remarks = n.remarks,
    }
    return M.envelope(n.uid, src, now, 'cot', unit, nl, next(pos) and pos or nil)
end

-- Hold a cas_request from an add-on input for `hold_s` before it is sent
-- (Translator:tick). `prio` ranks inputs that can carry the same target
-- (CoT is above every add-on input). The request is dropped (returns false)
-- when a CoT 9-line, or a request of higher priority, for a target within
-- `match_m` was seen in the last `match_s`, or is already held; a held
-- request of lower priority for that target is replaced. `name` is the
-- input's name, used in the hook's log and reply routing.
function Translator:hold(req, lat, lon, prio, name)
    if type(req) ~= 'table' or not lat or not lon then return false end
    prio = prio or 1
    local now = (req.received_ms or 0) / 1000
    for _, c in ipairs(self.cot_targets) do
        if now - c.t <= self.match_s and (c.prio or math.huge) > prio and M.dist_m(c.lat, c.lon, lat, lon) <= self.match_m then
            self.log(tostring(req.origin) .. ' ' .. tostring(req.id) .. ' duplicates ' .. tostring(c.id))
            return false
        end
    end
    for i = #self.held, 1, -1 do
        local h = self.held[i]
        if M.dist_m(h.lat, h.lon, lat, lon) <= self.match_m then
            if h.prio > prio or (h.prio == prio and h.req.id == req.id) then
                self.log(tostring(req.origin) .. ' ' .. tostring(req.id) .. ' duplicates held ' .. tostring(h.req.id))
                return false
            elseif h.prio < prio then
                self.log(tostring(h.req.origin) .. ' ' .. tostring(h.req.id) .. ' replaced by ' .. tostring(req.origin) .. ' ' .. tostring(req.id))
                table.remove(self.held, i)
            end
        end
    end
    self.held[#self.held + 1] = { due = now + self.hold_s, lat = lat, lon = lon, prio = prio, name = name, req = req }
    return true
end

-- Held requests whose wait is over. Returns a list of cas_requests and a
-- parallel list of their input names. A released request blocks later
-- lower-priority requests for the same target, as a CoT 9-line does.
function Translator:tick(now)
    local out, names = {}, {}
    for i = #self.held, 1, -1 do
        local h = self.held[i]
        if now >= h.due then
            table.remove(self.held, i)
            self.cot_targets[#self.cot_targets + 1] = { t = now, lat = h.lat, lon = h.lon, id = h.req.id, prio = h.prio }
            if self:fresh('h:' .. h.req.id, now) then
                table.insert(out, 1, h.req); table.insert(names, 1, h.name or h.req.origin)
            else self.log(h.req.origin .. ' ' .. h.req.id .. ' repeated, not re-sent') end
        end
    end
    return out, names
end

return M
