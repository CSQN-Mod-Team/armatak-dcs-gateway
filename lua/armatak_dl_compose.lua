-- armatak_dl_compose.lua
-- Pure helpers for the in-game datalink composer (armatak_dl_composer_hook):
-- coordinate parsing, recipient lists, building dl_message / cas_request JSON
-- tables, and turning gateway replies into status lines. No DCS APIs here;
-- the hook passes in what it reads from DCS, so this is tested offline.
local M = {}

M.KINDS = { 'nine_line', 'mission', 'text', 'point', 'drop' }
M.KIND_LABEL = {
    nine_line = '9-LINE (J28.2 + J12.0)',
    mission = 'TARGET / MSN ASSIGN (J12.0)',
    text = 'FREE TEXT (J28.2)',
    point = 'POINT (J3.5 / J12.6, test)',
    idm_point = 'APACHE POINT (IDM: target, threat or control measure)',
    drop = 'DROP POINT',
}
M.MARKS = { 'NONE', 'WP', 'LASER', 'IR', 'SMOKE', 'ILLUM', 'BEACON', 'OTHER' }
-- Jets the composer can task, and how the gateway reaches each:
-- SADL (A-10C II), Link 16 J3.2 marker (F/A-18C, F-16C), IDM (AH-64D).
M.SADL_TYPES = { ['A-10C_2'] = 'SADL', ['FA-18C_hornet'] = 'L16', ['F-16C_50'] = 'L16', ['AH-64D_BLK_II'] = 'IDM' }

-- Apache points the IDM accepts (control measures over IDM must be friendly or
-- neutral: enemy ones are dropped by the AH-64D). Idents as in the AH-64D's
-- DataTypes.lua; 'cm' marks the control-measure meaning of a shared ident.
M.IDM_IDENTS = {
    'TG', 'ZU', 'S6', 'SA8', 'SA13', 'SA15', 'SA6', 'SA11', 'SA10', 'SA3', 'SA2', 'GS', 'GU', 'U', 'TR',
    'FU', 'FI', 'AM', 'MI', 'FL', 'AH', 'AD', 'HO', 'MD',
    'CP', 'BP:cm', 'AA:cm', 'HA', 'FA', 'FC', 'FF', 'FM', 'AP', 'BR', 'GL',
}

local FT_PER_M, M_PER_NM = 3.28083989501, 1852.0

local function trim(s) return (tostring(s or ''):gsub('^%s+', ''):gsub('%s+$', '')) end

---------------------------------------------------------------- coordinates
-- Accepts:
--   decimal       "42.1667, 42.5" / "42.1667 42.5" / "-33.9 151.2"
--   hemisphere    "N42.1667 E42.5"
--   deg-dec-min   "N42 10.000 E042 30.000"
--   deg-min-sec   "N42 10 00 E042 30 00" (also with ° ' " marks)
--   MGRS          "37T GG 12345 67890" when `mgrs_to_ll(str) -> lat, lon` is given
-- Returns lat, lon or nil, err.
function M.parse_coords(s, mgrs_to_ll)
    s = trim(s):upper()
    if s == '' then return nil, 'no coordinates' end
    local clean = s:gsub('[\176\194\'"`]', ' '):gsub('º', ' '):gsub(',', ' '):gsub('%s+', ' ')
    clean = trim(clean)

    local function finish(lat, lon)
        if not lat or not lon then return nil, 'cannot read coordinates' end
        if lat < -90 or lat > 90 or lon < -180 or lon > 180 then return nil, 'coordinates out of range' end
        return lat, lon
    end

    -- hemisphere letters
    local h1, rest1, h2, rest2 = clean:match('^([NS])%s*([%d%.%s]+)%s+([EW])%s*([%d%.%s]+)$')
    if h1 then
        local function part(txt, h)
            local nums = {}
            for n in txt:gmatch('[%d%.]+') do nums[#nums + 1] = tonumber(n) end
            if #nums < 1 or #nums > 3 then return nil end
            for _, v in ipairs(nums) do if not v then return nil end end
            local v = nums[1] + (nums[2] or 0) / 60 + (nums[3] or 0) / 3600
            if nums[2] and nums[2] >= 60 then return nil end
            if nums[3] and nums[3] >= 60 then return nil end
            if h == 'S' or h == 'W' then v = -v end
            return v
        end
        return finish(part(rest1, h1), part(rest2, h2))
    end

    -- plain decimal pair
    local a, b = clean:match('^(%-?%d+%.?%d*)%s+(%-?%d+%.?%d*)$')
    if a then return finish(tonumber(a), tonumber(b)) end

    -- MGRS: zone + band, square, easting/northing
    if clean:match('^%d%d?%a%s?%a%a%s?%d+%s?%d*$') then
        if not mgrs_to_ll then return nil, 'MGRS needs the DCS map' end
        local ok, lat, lon = pcall(mgrs_to_ll, clean)
        if ok and lat then return finish(lat, lon) end
        return nil, 'cannot read MGRS'
    end
    return nil, 'cannot read coordinates'
end

-- Normalise MGRS text to DCS's "37 T GG 12345 67890" form (5-digit E/N).
function M.mgrs_parts(s)
    s = trim(s):upper():gsub('%s+', '')
    local zone, band, sq, digits = s:match('^(%d%d?)(%a)(%a%a)(%d*)$')
    if not zone then return nil end
    if #digits % 2 ~= 0 or #digits > 10 then return nil end
    local half = #digits / 2
    local e, n = digits:sub(1, half), digits:sub(half + 1)
    local function pad(x) return tonumber(((x .. '00000'):sub(1, 5))) or 0 end
    return tonumber(zone), band, sq, pad(e), pad(n)
end

---------------------------------------------------------------- recipients
-- players: list of { id, name, side, unit_type, unit_name, callsign }
-- me: { id, side, unit_type, unit_name }
-- Returns a list of { id, label, unit_name, loopback } for SADL-equipped jets
-- on my side, with my own jet first when I fly one (loopback: no network).
function M.recipients(players, me)
    local out = {}
    if me and M.SADL_TYPES[me.unit_type or ''] and me.unit_name then
        out[#out + 1] = { id = me.id, label = 'OWN JET: ' .. me.unit_name, unit_name = me.unit_name, loopback = true,
                          link = M.SADL_TYPES[me.unit_type] }
    end
    local list = {}
    for _, p in ipairs(players or {}) do
        if p.id ~= (me and me.id) and M.SADL_TYPES[p.unit_type or '']
            and (not me or not me.side or me.side == 0 or p.side == me.side) and p.unit_name then
            list[#list + 1] = p
        end
    end
    table.sort(list, function(x, y) return tostring(x.unit_name) < tostring(y.unit_name) end)
    for _, p in ipairs(list) do
        local who = p.callsign and p.callsign ~= '' and p.callsign or p.unit_name
        out[#out + 1] = { id = p.id, label = string.format('%s (%s) %s', who, p.name or '?', M.SADL_TYPES[p.unit_type]),
                          unit_name = p.unit_name, link = M.SADL_TYPES[p.unit_type] }
    end
    return out
end

---------------------------------------------------------------- building
local function num(v) return tonumber(v) end

-- Build the JSON table for one message.
-- form: kind, from (sender callsign), unit (recipient unit name), lat, lon,
--   elev_m, and per kind:
--   nine_line: ip, heading, distance_nm, description, mark (index or name),
--              laser, friendly, egress
--   mission:   text (optional line shown on MSG)
--   text:      text (lines split on "/" or newline)
--   point:     point_id, label, format ('J3.5' | 'J12.6')
--   drop:      point_id ('*' = all)
-- Returns msg, nil or nil, err.
function M.build(form, id)
    local kind = form.kind
    local unit = trim(form.unit)
    if unit == '' then return nil, 'pick a recipient' end
    local base = { type = 'dl_message', version = 1, id = id, kind = kind,
        from = trim(form.from) ~= '' and trim(form.from) or 'JTAC',
        recipient = { dcs_unit = unit } }

    local needs_pos = kind == 'nine_line' or kind == 'mission' or kind == 'point' or kind == 'idm_point'
    if needs_pos then
        if not num(form.lat) or not num(form.lon) then return nil, 'set a target position' end
        base.lat, base.lon = num(form.lat), num(form.lon)
        base.elev_ft = (num(form.elev_m) or 0) * FT_PER_M
    end

    if kind == 'nine_line' then
        local mark = form.mark
        if type(mark) == 'number' then mark = M.MARKS[mark] end
        local mark_idx
        for i, m in ipairs(M.MARKS) do if m == mark then mark_idx = i - 1 end end
        local egress = trim(form.egress)
        local egress_hdg = num(egress:match('(%d%d?%d?)%s*$'))
        base.nineline = {
            lat = base.lat, lon = base.lon,
            hae = (num(form.elev_m) or 0),
            ip_name = trim(form.ip) ~= '' and trim(form.ip) or 'N/A',
            heading = num(form.heading) or 0,
            distance = (num(form.distance_nm) or 0) * M_PER_NM,
            description = trim(form.description),
            mark_type = mark_idx and tostring(mark_idx) or tostring(mark or ''),
            laser_code = trim(form.laser) ~= '' and trim(form.laser) or nil,
            friendly_text = trim(form.friendly),
            egress_name = egress_hdg and trim(egress:gsub('(%d%d?%d?)%s*$', '')) or egress,
            egress_heading = egress_hdg or 0,
            sender = base.from,
        }
        if base.nineline.description == '' then return nil, 'line 5: describe the target' end
    elseif kind == 'mission' then
        base.text = trim(form.text)
        if trim(form.j12) ~= '' then base.j12 = trim(form.j12) end
    elseif kind == 'text' then
        local lines = {}
        for l in (tostring(form.text or '') .. '\n'):gsub('/', '\n'):gmatch('([^\n]*)\n') do
            l = trim(l)
            if l ~= '' then lines[#lines + 1] = l end
        end
        if #lines == 0 then return nil, 'type a message' end
        base.lines = lines
    elseif kind == 'point' then
        base.point_id = trim(form.point_id) ~= '' and trim(form.point_id) or ('P' .. tostring(id))
        base.label = trim(form.label)
        base.format = form.format == 'J12.6' and 'J12.6' or 'J3.5'
    elseif kind == 'idm_point' then
        local ident, as = trim(form.ident or form.point_id):upper():match('^([%w]+):?(%a*)$')
        if not ident then return nil, 'pick an Apache point type' end
        base.ident, base.as = ident, as ~= '' and as:lower() or nil
        base.alt_m = num(form.elev_m) or 0
    elseif kind == 'drop' then
        base.point_id = trim(form.point_id) ~= '' and trim(form.point_id) or '*'
    else
        return nil, 'unknown message type'
    end
    return base
end

---------------------------------------------------------------- replies
-- Turn a gateway reply (cas_status / cas_response / dl_status) into a line
-- for the composer's status box.
function M.status_line(r, label)
    label = label or (r and r.dcs_unit) or '?'
    if type(r) ~= 'table' then return nil end
    if r.type == 'cas_response' then
        return string.format('%s: %s (%ss)', label, tostring(r.response), tostring(r.seconds or '?'))
    elseif r.type == 'cas_status' or r.type == 'dl_status' then
        if r.status == 'delivered' then return label .. ': DELIVERED' .. (r.note and (' - ' .. r.note) or '') end
        return label .. ': REJECTED - ' .. tostring(r.reason or '?')
    end
    return nil
end

---------------------------------------------------------------- JTAC board
-- State kept by the composer hook:
--   tasks = { [id] = { id, summary, unit, kind, t, status, answer, secs } }
--   spis  = { [unit] = { lat, lon, alt_m, source, t } }
--   marks = { [idx] = { idx, text, lat, lon, alt_m, t } }

-- Record a gateway reply against its task. Returns the task or nil.
function M.task_update(tasks, r, now)
    local t = r and r.id and tasks[r.id]
    if not t then return nil end
    if r.type == 'cas_response' then
        t.answer, t.secs = tostring(r.response), r.seconds
    elseif r.type == 'cas_status' or r.type == 'dl_status' then
        t.status = r.status == 'delivered' and 'DELIVERED' or ('REJECTED ' .. tostring(r.reason or ''))
    end
    t.updated = now
    return t
end

-- SPI / spi_stop from a jet's gateway.
function M.spi_update(spis, r, now)
    if type(r) ~= 'table' or not r.dcs_unit then return end
    if r.type == 'spi' and tonumber(r.lat) and tonumber(r.lon) then
        spis[r.dcs_unit] = { lat = tonumber(r.lat), lon = tonumber(r.lon), alt_m = tonumber(r.alt_m) or 0,
                             source = r.source, t = now }
    elseif r.type == 'spi_stop' then
        spis[r.dcs_unit] = nil
    end
end

-- dl_mark from the server's F10 mark relay.
function M.mark_update(marks, r, now)
    if type(r) ~= 'table' or r.idx == nil then return end
    if r.removed then marks[r.idx] = nil; return end
    if not tonumber(r.lat) or not tonumber(r.lon) then return end
    marks[r.idx] = { idx = r.idx, text = tostring(r.text or ''), lat = tonumber(r.lat), lon = tonumber(r.lon),
                     alt_m = tonumber(r.alt_m) or 0, t = now }
end

local function ddm(lat, lon)
    local function part(v, pos, neg, w)
        local h = v < 0 and neg or pos
        v = math.abs(v)
        local d = math.floor(v)
        local m = (v - d) * 60
        if m >= 59.9995 then d = d + 1; m = 0 end
        return string.format('%s%0' .. w .. 'd %06.3f', h, d, m)
    end
    return part(lat, 'N', 'S', 2) .. ' ' .. part(lon, 'E', 'W', 3)
end
M.ddm = ddm

-- Targets to pick from: SPIs (newest first) then marks (newest first).
-- SPIs older than spi_stale_s are left out.
function M.picks(spis, marks, now, spi_stale_s)
    local out, sl, ml = {}, {}, {}
    for unit, p in pairs(spis or {}) do
        if not spi_stale_s or now - p.t <= spi_stale_s then sl[#sl + 1] = { unit = unit, p = p } end
    end
    table.sort(sl, function(a, b) return a.p.t > b.p.t end)
    for _, e in ipairs(sl) do
        out[#out + 1] = { key = 'spi:' .. e.unit, kind = 'spi', lat = e.p.lat, lon = e.p.lon, alt_m = e.p.alt_m,
            label = string.format('SPI %s %s', e.unit, e.p.source or '') }
    end
    for _, m in pairs(marks or {}) do ml[#ml + 1] = m end
    table.sort(ml, function(a, b) return a.t > b.t end)
    for _, m in ipairs(ml) do
        local text = m.text:gsub('%s+', ' ')
        out[#out + 1] = { key = 'mark:' .. tostring(m.idx), kind = 'mark', lat = m.lat, lon = m.lon, alt_m = m.alt_m,
            label = 'MARK ' .. (text ~= '' and text:sub(1, 24) or ('#' .. tostring(m.idx))) }
    end
    return out
end

-- The board: open tasks (newest first) and live SPIs.
function M.board(tasks, spis, now, max_tasks)
    local lines, tl = {}, {}
    for _, t in pairs(tasks or {}) do tl[#tl + 1] = t end
    table.sort(tl, function(a, b) return a.t > b.t end)
    lines[#lines + 1] = 'TASKS'
    if #tl == 0 then lines[#lines + 1] = '  none' end
    for i = 1, math.min(#tl, max_tasks or 5) do
        local t = tl[i]
        local state = t.answer and (t.answer .. (t.secs and string.format(' %.0fs', t.secs) or '')) or t.status or 'SENT'
        lines[#lines + 1] = string.format('  %-8s %-26s %s', tostring(t.unit):sub(1, 8), tostring(t.summary):sub(1, 26), state)
    end
    lines[#lines + 1] = 'SPIs'
    local sl = {}
    for unit, p in pairs(spis or {}) do sl[#sl + 1] = { unit = unit, p = p } end
    table.sort(sl, function(a, b) return a.unit < b.unit end)
    if #sl == 0 then lines[#lines + 1] = '  none' end
    for _, e in ipairs(sl) do
        lines[#lines + 1] = string.format('  %-8s %-5s %s %5.0f ft  %ds ago', e.unit:sub(1, 8), tostring(e.p.source or ''):sub(1, 5),
            ddm(e.p.lat, e.p.lon), (e.p.alt_m or 0) * FT_PER_M, math.floor(now - e.p.t + 0.5))
    end
    return table.concat(lines, '\n')
end

-- One-line summary of what is about to be sent.
function M.summary(msg)
    if msg.kind == 'nine_line' then
        return string.format('9-LINE %s -> %s', msg.nineline.description, msg.recipient.dcs_unit)
    elseif msg.kind == 'mission' then
        return 'MSN ASSIGN -> ' .. msg.recipient.dcs_unit
    elseif msg.kind == 'text' then
        return 'TEXT "' .. (msg.lines[1] or '') .. '" -> ' .. msg.recipient.dcs_unit
    elseif msg.kind == 'point' then
        return string.format('POINT %s (%s) -> %s', msg.point_id, msg.format, msg.recipient.dcs_unit)
    elseif msg.kind == 'drop' then
        return 'DROP ' .. msg.point_id .. ' -> ' .. msg.recipient.dcs_unit
    end
    return msg.kind
end

return M
