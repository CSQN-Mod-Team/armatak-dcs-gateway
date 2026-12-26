-- AH-64D IDM (DCS "AFAPD") messages for a CAS 9-line (experimental).
--
-- Formats copied from real Apache transmissions captured on 2026-12-08
-- (DCS 2.9.32), each "AFAPD,<type>,<16 header fields>,<body>":
--   header field 1 = sender subscriber ID, field 2 = receiver subscriber ID
--   (the mission's TN_IDM_LB of each unit), the other 14 empty.
--   free text (type 0): <title>,<line>,<line>,<line>,<line>
--   target point (type 7): 1,<symbol>,<slot>,<ident>,<lat>,<lon>,<alt m>,0
--     slot = point number - 1 (T50 = 49); symbol 80 was a captured TG point.
-- A target point and free text from "2" to "1" were received and stored in an
-- Apache on 2026-12-08. A slot of -1 crashed DCS when the point was stored.
local M = {}

M.FREE_TEXT, M.TARGET_POINT = 0, 7
M.LINES_PER_TEXT = 4
M.MAX_FIELD = 44     -- characters per text field (40 cut a line in game; the longest captured was 42)

-- An IDM subscriber ID is a few letters or digits. Anything else (a comma
-- would shift every field after it) is dropped.
local function id(v) return (tostring(v or ''):gsub('[^%w]', ''):sub(1, 8)) end

-- A point's numbers must be finite: %d and %f of NaN or infinity reach the
-- Apache as garbage, and a bad slot index has crashed DCS.
local function finite(v) return type(v) == 'number' and v == v and v ~= math.huge and v ~= -math.huge end
local function position(lat, lon, alt_m)
    lat, lon, alt_m = tonumber(lat), tonumber(lon), tonumber(alt_m or 0)
    if not (finite(lat) and finite(lon) and lat >= -90 and lat <= 90 and lon >= -180 and lon <= 180) then
        error('point lat/lon missing or out of range')
    end
    return lat, lon, finite(alt_m) and alt_m or 0
end

local function header(src, dst)
    local h = { id(src), id(dst) }
    for _ = 3, 16 do h[#h + 1] = '' end
    return table.concat(h, ',')
end

-- IDM text fields cannot hold commas (the separator); keep it upper case.
function M.clean(s, max)
    s = tostring(s or ''):upper():gsub('[,\r\n]', ' '):gsub('%s+', ' '):gsub('^ ', ''):gsub(' $', '')
    if max and #s > max then s = s:sub(1, max) end
    return s
end

function M.free_text(src, dst, title, lines)
    local body = { M.clean(title, M.MAX_FIELD) }
    for i = 1, M.LINES_PER_TEXT do body[#body + 1] = M.clean(lines and lines[i], M.MAX_FIELD) end
    return 'AFAPD,' .. M.FREE_TEXT .. ',' .. header(src, dst) .. ',' .. table.concat(body, ',')
end

-- Target point T<slot+1>. slot 0..49.
function M.target_point(src, dst, slot, lat, lon, alt_m, symbol)
    slot = math.floor(tonumber(slot) or 49)
    if not (slot >= 0 and slot <= 49) then error('target slot out of range 0..49: ' .. tostring(slot)) end
    lat, lon, alt_m = position(lat, lon, alt_m)
    return string.format('AFAPD,%d,%s,1,%d,%d,T%02d,%.10f,%.10f,%.10f,0',
        M.TARGET_POINT, header(src, dst), symbol or 80, slot, slot + 1, lat, lon, alt_m)
end

-- The 9-line as IDM free-text messages: title "9L <n>/<N> T<nn>" and four lines each.
-- f is armatak_sadl_format.from_cas_request's table; ddm formats line 6.
function M.nine_line_texts(src, dst, f, ident, ddm)
    local egrs = string.format('%03d', f.egress_heading or 0)
    if f.egress and f.egress ~= '' then egrs = f.egress .. ' ' .. egrs end
    local lines = {
        '1 IP ' .. tostring(f.ip),
        string.format('2 HDG %03d', f.heading or 0),
        string.format('3 DIST %.1f KM', (f.distance_nm or 0) * 1.852),   -- helicopters work in km
        string.format('4 ELEV %.0f', f.elevation_ft or 0),
        '5 ' .. tostring(f.description),
        '6 ' .. (ddm and ddm(f.lat, f.lon) or string.format('%.5f %.5f', f.lat, f.lon)),
        '7 MARK ' .. tostring(f.mark),
        '8 FRND ' .. tostring(f.friendly),
        '9 EGRS ' .. egrs,
    }
    local out, n = {}, math.ceil(#lines / M.LINES_PER_TEXT)
    for i = 1, n do
        local chunk = {}
        for j = 1, M.LINES_PER_TEXT do chunk[j] = lines[(i - 1) * M.LINES_PER_TEXT + j] end
        out[#out + 1] = M.free_text(src, dst, string.format('9L %d/%d %s', i, n, ident or ''), chunk)
    end
    return out
end

-- Rotating target slots so successive 9-lines do not overwrite each other:
-- slots last, last-1, ... first, then wrap (default T50 down to T41).
function M.slots(first, last)
    local self = { first = first or 40, last = last or 49 }
    self.next = self.last
    function self:take()
        local s = self.next
        self.next = s - 1
        if self.next < self.first then self.next = self.last end
        return s
    end
    return self
end

-- The player's IDM subscriber ID and a sender ID from the mission:
-- own = the player unit's TN_IDM_LB; sender = another unit's in the same
-- group (the wingman), else fallback.
function M.ids_from_mission(mission, unit_name, fallback_own, fallback_sender)
    local own, sender
    local ok = pcall(function()
        for _, coal in pairs(mission.coalition) do
            for _, c in pairs(coal.country or {}) do
                for _, cat in pairs({ c.helicopter, c.plane }) do
                    for _, g in pairs((cat or {}).group or {}) do
                        local mine = false
                        for _, u in pairs(g.units or {}) do if u.name == unit_name then mine = true end end
                        if mine then
                            for _, u in pairs(g.units or {}) do
                                local tn = u.AddPropAircraft and u.AddPropAircraft.TN_IDM_LB
                                if tn and tostring(tn) ~= '' then
                                    if u.name == unit_name then own = tostring(tn)
                                    elseif not sender then sender = tostring(tn) end
                                end
                            end
                        end
                    end
                end
            end
        end
    end)
    own = own or fallback_own
    sender = sender or fallback_sender
    if sender == own then sender = fallback_sender ~= own and fallback_sender or nil end
    return own, sender, ok
end

-- Point symbol codes (Point_ID in the AH-64D's Cockpit\Scripts\Computers\DTU\
-- DataTypes.lua, DCS 2.9.32). Targets/threats use message type 7, control
-- measures type 5. Only the ones the gateway uses are listed.
M.SYMBOL = {
    TG = 80, GU = 81, S6 = 99, ZU = 100, HK = 103, RO = 104, AA = 105, RA = 108,
    GS = 110, TR = 111, U = 112, SP = 114, PT = 122, ST = 123, CH = 125, GP = 135, VU = 136,
    -- control measures
    FU = 24, FI = 22, AM = 14, AE = 34, ED = 37, EI = 41, EM = 43, EU = 46, CP = 54,
}
function M.SYMBOL.SA(n) return (n >= 1 and n <= 17) and 81 + n or nil end   -- SA-1 = 82 ... SA-17 = 98

-- The target/threat symbol for a 9-line line 5 description: the matching
-- air-defence threat when it names one, else the plain target point (TG).
function M.threat_symbol(desc)
    local d = tostring(desc or ''):upper()
    local S = M.SYMBOL
    if d:find('ZSU') or d:find('SHILKA') then return S.ZU, 'ZU' end
    if d:find('2S6') or d:find('TUNGUSKA') then return S.S6, 'S6' end
    if d:find('SA%-?19') or d:find('STRELA%-?10') then return S.SA(13), 'SA13' end
    local n = tonumber(d:match('SA%-?(%d+)'))
    if n and S.SA(n) then return S.SA(n), 'SA' .. n end
    for _, p in ipairs({ { 'STINGER', 'ST' }, { 'MANPAD', 'ST' }, { 'PATRIOT', 'PT' }, { 'HAWK', 'HK' },
                         { 'ROLAND', 'RO' }, { 'RAPIER', 'RA' }, { 'GEPARD', 'GP' }, { 'VULCAN', 'VU' },
                         { 'CHAPARRAL', 'CH' }, { 'RADAR', 'TR' } }) do
        if d:find(p[1], 1, true) then return S[p[2]], p[2] end
    end
    if d:find('AAA') or d:find('FLAK') or d:find('AIR DEFEN') then return S.GS, 'GS' end
    if d:find('SAM') then return S.SP, 'SP' end
    return S.TG, 'TG'
end

-- Control measure (message type 5) in slot 50..98 = C51..C99.
-- Captured: AFAPD,5,1,2,<14 empty>,1,54,56,C57,<lat>,<lon>,<alt m>,0
M.CONTROL_MEASURE = 5
function M.control_measure(src, dst, slot, symbol, lat, lon, alt_m)
    slot = math.floor(tonumber(slot) or 50)
    if not (slot >= 50 and slot <= 98) then error('control measure slot out of range 50..98: ' .. tostring(slot)) end
    lat, lon, alt_m = position(lat, lon, alt_m)
    return string.format('AFAPD,%d,%s,1,%d,%d,C%02d,%.10f,%.10f,%.10f,0',
        M.CONTROL_MEASURE, header(src, dst), symbol, slot, slot + 1, lat, lon, alt_m)
end

-- The full Point_ID table from the AH-64D's own DataTypes.lua when the game
-- folder is readable (falls back to M.SYMBOL). ids = { AE = 34, ... }
function M.load_point_ids(path)
    local chunk = path and loadfile(path)
    if not chunk then return nil end
    local env = {}
    setfenv(chunk, env)
    if not pcall(chunk) or type(env.Point_ID) ~= 'table' then return nil end
    return env.Point_ID
end

-- Idents the game's table defines twice (control measure and threat); the
-- Lua table keeps the threat. as='cm' picks the control measure.
M.CM_DUPLICATES = { AA = 57, AD = 12, AS = 15, BP = 59, GP = 77 }

-- An IDM point for an ident: 'cm' (control measure) or 'tt' (target/threat).
-- Enemy control measures (codes 32-52) are not accepted over the IDM (tested
-- 2026-12-08: the slot is cleared, nothing drawn), so they are sent as the red
-- target point (TG) instead and reported as such.
-- Returns kind, code, note | nil, err
function M.classify(ident, ids, as)
    if as == 'cm' and M.CM_DUPLICATES[ident] then return 'cm', M.CM_DUPLICATES[ident] end
    local code = (ids or {})[ident] or (type(M.SYMBOL[ident]) == 'number' and M.SYMBOL[ident]) or nil
    if not code then return nil, 'unknown ident ' .. tostring(ident) end
    if code >= 32 and code <= 52 then return 'tt', M.SYMBOL.TG, 'enemy ' .. ident .. ' sent as TG (no enemy CMs over IDM)' end
    if code >= 11 and code <= 79 then return 'cm', code end
    if code >= 80 and code <= 140 then return 'tt', code end
    return nil, 'ident ' .. tostring(ident) .. ' is not a control measure or target'
end
return M
