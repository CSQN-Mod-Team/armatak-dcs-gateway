-- armatak_sadl_format.lua
-- Pure Lua 5.1 helpers for the ArmaTAK -> A-10C II DCS Data Gateway:
-- a small JSON codec and the mapping from ArmaTAK's cas_request JSON
-- (docs/dcs-gateway.md in the ArmaTAK repo) to the arguments of DCS's own
-- SADL packers (SADL_msgsPacker::pack9Liner / packMissionAssignment).
-- No DCS APIs here, so it is unit-tested offline.
local M = {}
local okG, GEOID = pcall(require, 'armatak_geoid')   -- EGM96: HAE <-> MSL
if not okG then GEOID = { hae_to_msl = function(h) return h end, msl_to_hae = function(m) return m end } end

---------------------------------------------------------------- JSON
local function decode_error(s, i, msg) error(string.format('json: %s at %d', msg, i), 0) end

local esc_map = { ['"'] = '"', ['\\'] = '\\', ['/'] = '/', b = '\b', f = '\f', n = '\n', r = '\r', t = '\t' }

local function utf8_char(cp)
    if cp < 0x80 then return string.char(cp)
    elseif cp < 0x800 then return string.char(0xC0 + math.floor(cp / 0x40), 0x80 + cp % 0x40)
    elseif cp < 0x10000 then
        return string.char(0xE0 + math.floor(cp / 0x1000), 0x80 + math.floor(cp / 0x40) % 0x40, 0x80 + cp % 0x40)
    else
        return string.char(0xF0 + math.floor(cp / 0x40000), 0x80 + math.floor(cp / 0x1000) % 0x40,
            0x80 + math.floor(cp / 0x40) % 0x40, 0x80 + cp % 0x40)
    end
end

local decode_value

local function skip_ws(s, i)
    local _, e = s:find('^[ \t\r\n]*', i)
    return e + 1
end

local function decode_string(s, i)
    local out, j = {}, i + 1
    while true do
        local c = s:sub(j, j)
        if c == '' then decode_error(s, j, 'unterminated string') end
        if c == '"' then return table.concat(out), j + 1 end
        if c == '\\' then
            local n = s:sub(j + 1, j + 1)
            if n == 'u' then
                local hex = s:sub(j + 2, j + 5)
                if not hex:match('^%x%x%x%x$') then decode_error(s, j, 'bad \\u escape') end
                local cp = tonumber(hex, 16)
                j = j + 6
                if cp >= 0xD800 and cp <= 0xDBFF and s:sub(j, j + 1) == '\\u' then
                    local lo = tonumber(s:sub(j + 2, j + 5), 16)
                    if lo and lo >= 0xDC00 and lo <= 0xDFFF then
                        cp = 0x10000 + (cp - 0xD800) * 0x400 + (lo - 0xDC00)
                        j = j + 6
                    end
                end
                out[#out + 1] = utf8_char(cp)
            elseif esc_map[n] then
                out[#out + 1] = esc_map[n]; j = j + 2
            else
                decode_error(s, j, 'bad escape')
            end
        else
            local k = s:find('["\\]', j)
            if not k then decode_error(s, j, 'unterminated string') end
            out[#out + 1] = s:sub(j, k - 1); j = k
        end
    end
end

-- L4: nesting deeper than this is refused (a hostile datagram would otherwise
-- run the decoder out of C stack).
local MAX_DEPTH, depth = 32, 0
local function enter(s, i)
    depth = depth + 1
    if depth > MAX_DEPTH then decode_error(s, i, 'nested too deep') end
end

local function decode_array(s, i)
    enter(s, i)
    local arr, j = {}, skip_ws(s, i + 1)
    if s:sub(j, j) == ']' then depth = depth - 1; return arr, j + 1 end
    while true do
        local v
        v, j = decode_value(s, j)
        arr[#arr + 1] = v
        j = skip_ws(s, j)
        local c = s:sub(j, j)
        if c == ']' then depth = depth - 1; return arr, j + 1 end
        if c ~= ',' then decode_error(s, j, "expected ',' or ']'") end
        j = skip_ws(s, j + 1)
    end
end

local function decode_object(s, i)
    enter(s, i)
    local obj, j = {}, skip_ws(s, i + 1)
    if s:sub(j, j) == '}' then depth = depth - 1; return obj, j + 1 end
    while true do
        if s:sub(j, j) ~= '"' then decode_error(s, j, 'expected key') end
        local k
        k, j = decode_string(s, j)
        j = skip_ws(s, j)
        if s:sub(j, j) ~= ':' then decode_error(s, j, "expected ':'") end
        local v
        v, j = decode_value(s, skip_ws(s, j + 1))
        obj[k] = v
        j = skip_ws(s, j)
        local c = s:sub(j, j)
        if c == '}' then depth = depth - 1; return obj, j + 1 end
        if c ~= ',' then decode_error(s, j, "expected ',' or '}'") end
        j = skip_ws(s, j + 1)
    end
end

M.null = setmetatable({}, { __tostring = function() return 'null' end })

decode_value = function(s, i)
    i = skip_ws(s, i)
    local c = s:sub(i, i)
    if c == '{' then return decode_object(s, i)
    elseif c == '[' then return decode_array(s, i)
    elseif c == '"' then return decode_string(s, i)
    elseif s:sub(i, i + 3) == 'true' then return true, i + 4
    elseif s:sub(i, i + 4) == 'false' then return false, i + 5
    elseif s:sub(i, i + 3) == 'null' then return M.null, i + 4
    else
        -- L4: JSON's number grammar only, so "1-2" is an error, not nil
        local int = s:match('^-?%d+', i)
        if not int then decode_error(s, i, 'unexpected character') end
        local j = i + #int
        local frac = s:match('^%.%d+', j)
        if frac then j = j + #frac end
        local exp = s:match('^[eE][-+]?%d+', j)
        if exp then j = j + #exp end
        local n = tonumber(s:sub(i, j - 1))
        if not n then decode_error(s, i, 'bad number') end
        return n, j
    end
end

function M.json_decode(s)
    if type(s) ~= 'string' then error('json: input is not a string', 0) end
    depth = 0
    local v, i = decode_value(s, 1)
    i = skip_ws(s, i)
    if i <= #s then decode_error(s, i, 'trailing data') end
    return v
end

local function encode_string(s)
    return '"' .. s:gsub('[%c"\\]', function(c)
        local m = { ['"'] = '\\"', ['\\'] = '\\\\', ['\n'] = '\\n', ['\r'] = '\\r', ['\t'] = '\\t' }
        return m[c] or string.format('\\u%04x', c:byte())
    end) .. '"'
end

function M.json_encode(v)
    local t = type(v)
    if v == nil or v == M.null then return 'null'
    elseif t == 'boolean' then return tostring(v)
    elseif t == 'number' then
        if v ~= v or v == math.huge or v == -math.huge then return 'null' end
        -- not %d: on Windows Lua 5.1 makes that 32-bit, which breaks a time in ms
        if v == 0 then return '0' end
        if v == math.floor(v) and math.abs(v) < 1e15 then return string.format('%.0f', v) end
        return string.format('%.10g', v)
    elseif t == 'string' then return encode_string(v)
    elseif t == 'table' then
        -- L4: an array only when every key is 1..#v (a mixed table is an object)
        local n, keys = #v, 0
        for _ in pairs(v) do keys = keys + 1 end
        if (n > 0 and keys == n) or next(v) == nil and getmetatable(v) == M.array_mt then
            local parts = {}
            for i = 1, #v do parts[i] = M.json_encode(v[i]) end
            return '[' .. table.concat(parts, ',') .. ']'
        end
        local keys, orig = {}, {}
        for k in pairs(v) do local sk = tostring(k); keys[#keys + 1] = sk; orig[sk] = k end
        table.sort(keys)
        local parts = {}
        for _, k in ipairs(keys) do parts[#parts + 1] = encode_string(k) .. ':' .. M.json_encode(v[orig[k]]) end
        return '{' .. table.concat(parts, ',') .. '}'
    end
    error('json: cannot encode ' .. t, 0)
end
M.array_mt = {}

---------------------------------------------------------------- helpers
local M_PER_NM, FT_PER_M = 1852.0, 3.28083989501

-- A finite number, or nil. "1e400", "inf" and NaN are not numbers here: they
-- would reach DCS's message parser as garbage (HDG:-9223372036854775808).
local function num(v)
    if v == nil or v == M.null then return nil end
    v = tonumber(v)
    if not v or v ~= v or v == math.huge or v == -math.huge then return nil end
    return v
end
local function clamp(v, lo, hi) return math.max(lo, math.min(hi, v)) end
M.num = num

-- Keep a log from growing without end: when `path` is over `max_bytes`
-- (default 5 MB) it becomes `path .. '.1'` (replacing the one before) and the
-- log starts again. Call before the log is opened. True when it rotated.
-- The size comes from lfs.attributes: a file object inside DCS has no seek.
-- lfs is reached as the hooks reach it, with require; DCS has it as a global too.
local function file_system()
    local ok, fs = pcall(require, 'lfs')
    if not (ok and type(fs) == 'table') then fs = rawget(_G, 'lfs') end
    return type(fs) == 'table' and fs or nil
end
function M.rotate_log(path, max_bytes)
    if not path then return false end
    local fs = file_system()
    local attr = fs and fs.attributes and fs.attributes(path)
    local size = type(attr) == 'table' and attr.size or nil
    if not size then                    -- outside DCS (the tests): stock Lua has seek
        local fh = io.open(path, 'rb')
        if not fh then return false end
        local ok, n = pcall(function() return fh:seek('end') end)
        fh:close()
        size = ok and n or 0
    end
    if size <= (max_bytes or 5 * 1024 * 1024) then return false end
    os.remove(path .. '.1')
    return os.rename(path, path .. '.1') and true or false
end

-- Text that goes inside DCS's CSV J-message: no commas (field separator),
-- no "//" (line separator), printable ASCII only, upper case, length-capped.
function M.clean(s, maxlen)
    if s == nil or s == M.null then return '' end
    s = tostring(s):upper()
    s = s:gsub('//', '/'):gsub(',', ' '):gsub('[^\32-\126]', ' '):gsub('%s+', ' ')
    s = s:match('^%s*(.-)%s*$')
    if maxlen and #s > maxlen then s = s:sub(1, maxlen) end
    return s
end

-- 5-digit octal track number for a sender, stable for a given callsign, never
-- 00000 and never equal to `avoid` (the jet's own TN).
function M.track_number(seed, avoid)
    local h = 5381
    for i = 1, #seed do h = (h * 33 + seed:byte(i)) % 32768 end
    local function oct(n)
        local d = {}
        for k = 5, 1, -1 do d[k] = n % 8; n = math.floor(n / 8) end
        return table.concat(d)
    end
    local tn = oct(h)
    if tn == '00000' or tn == avoid then tn = oct((h + 7) % 32768) end
    return tn
end

-- ATAK's line 3 in metres: km for rotary wing, from a BP or a keyhole, and NM
-- for fixed wing (NM checked against two captures' IP and target positions;
-- km from a BP is the rule we were given, no capture yet). ArmaTAK and the CoT input put
-- the result in nineline.distance_m.
function M.line3_metres(distance, munition_category)
    local d = num(distance)
    if not d then return nil end
    if tostring(munition_category or ''):lower() == 'rotary' then return d * 1000 end
    return d * M_PER_NM
end

-- Coordinate frames a cas_request can carry:
--   absent / "arma" / "arma:<worldName>"  ArmaTAK's projection of an Arma
--                                         terrain: opts.coord maps it to DCS
--   "wgs84" / "dcs"                       real lat/lon on the DCS theatre: as is
-- Returns 'arma', world | 'wgs84' | nil, the unknown frame.
function M.frame(msg)
    local f = msg.coord_frame
    if f == nil or f == M.null or f == '' then return 'arma', nil end
    f = tostring(f)
    if f == 'arma' then return 'arma', nil end
    local world = f:match('^arma:(.+)$')
    if world then return 'arma', world end
    if f == 'wgs84' or f == 'dcs' then return 'wgs84', nil end
    return nil, f
end

-- L3: the one table of 9-line line 7 (mark) codes, for every input. ATAK-MIL's
-- line_7 is a code: 2 with a laser code in the 2026-11-21 capture, 12 for the IR
-- mark in the 2026-12-08 plugin capture. 3 = IR is ArmaTAK's older assumption,
-- kept until a capture confirms or replaces it.
local MARK_TYPES = { ['0'] = 'NONE', ['1'] = 'WP', ['2'] = 'LASER', ['3'] = 'IR', ['4'] = 'SMOKE',
    ['5'] = 'ILLUM', ['6'] = 'BEACON', ['7'] = 'OTHER', ['12'] = 'IR' }
M.MARK_TYPES = MARK_TYPES

-- Metres and true bearing between two points (flat earth: a 9-line's IP and
-- target are tens of km apart at most).
local function leg(a_lat, a_lon, b_lat, b_lon)
    local x = (b_lon - a_lon) * math.cos(math.rad((a_lat + b_lat) / 2)) * 111320
    local y = (b_lat - a_lat) * 111320
    return math.sqrt(x * x + y * y), math.deg(math.atan2(x, y)) % 360
end

-- Map an ArmaTAK cas_request (decoded JSON table) to the fields for DCS's
-- packers. `opts`:
--   coord(lat, lon, world) -> lat, lon   map ArmaTAK lat/lon (coord_frame 'arma[:world]')
--                                  to the DCS theatre (default identity); never applied to 'wgs84'
--   theatre_var(lat, lon) -> degrees east: the theatre's magnetic variation for the mission
--                                  date. Set: headings are given in it (see below)
--   sender_var(lat, lon) -> degrees east: the variation the sender's tablet used
--   own_tn                         receiving jet's TN (avoided for the sender TN)
--   sender_tn                      fixed sender TN (default: derived from the 9-line sender/callsign)
--   ground(lat, lon) -> metres MSL DCS terrain height; used for 'arma' frames, whose heights
--                                  are the Arma terrain's, not the ground the point lands on
--   line4 = 'sender'               keep the sender's height in the 9-line's ELEV text
-- Returns a table or nil, err.
function M.from_cas_request(msg, opts)
    opts = opts or {}
    if type(msg) ~= 'table' or msg.type ~= 'cas_request' then return nil, 'not a cas_request' end
    local nl = msg.nineline
    if type(nl) ~= 'table' then return nil, 'missing nineline' end
    local lat, lon = num(nl.lat), num(nl.lon)
    if not lat or not lon then return nil, 'nineline has no target lat/lon' end
    if lat < -90 or lat > 90 or lon < -180 or lon > 180 then return nil, 'target lat/lon out of range' end
    local frame, world = M.frame(msg)
    if not frame then return nil, 'unknown coord_frame ' .. tostring(world) end
    if frame == 'arma' and opts.coord then
        local why
        lat, lon, why = opts.coord(lat, lon, world)
        if not lat or not lon then return nil, why or 'coordinate mapping failed' end
    end

    -- Plausible ranges: below the Dead Sea to above Everest, and 0-999 NM.
    -- Line 6 is MSL. `hae` is height above the ellipsoid in every frame (ATAK/CoT, and
    -- ArmaTAK with coord_frame 'arma:<world>'), so take the geoid height off where the
    -- sender is: its own position, not the point map_coord or the hub moved it to.
    -- Composer and dl_message heights are already MSL (alt_ref 'msl').
    local hae_m = num(nl.hae)
    if hae_m == 9999999 then hae_m = nil end      -- CoT's "unknown"
    local sent_m = hae_m or 0
    if hae_m and nl.alt_ref ~= 'msl' then
        local at = type(msg.sender_pos) == 'table' and msg.sender_pos or nl
        sent_m = GEOID.hae_to_msl(hae_m, num(at.lat) or lat, num(at.lon) or lon)
    end
    local sender_ft = clamp(sent_m * FT_PER_M, -1500, 30000)
    -- sender_pos: the hub moved it here from the Arma map
    local from_arma = frame == 'arma' or type(msg.sender_pos) == 'table'
    local elev_ft, elev_src = sender_ft, from_arma and 'sender' or 'sender_msl'
    if opts.ground and (from_arma or not hae_m) then
        local g = num(opts.ground(lat, lon))
        if g then elev_ft, elev_src = clamp(g * FT_PER_M, -1500, 30000), 'dcs_terrain' end
    end
    local hdg = num(nl.heading)
    -- distance_m when the sender worked it out (ArmaTAK, CoT input), else
    -- `distance` in metres (composer, translators)
    local dist_m = num(nl.distance_m) or num(nl.distance)
    local egress_hdg = num(nl.egress_heading)

    -- Headings arrive magnetic by the sender's variation (today, at the
    -- position its tablet shows); the cockpit flies the theatre's variation for
    -- the mission date. With the IP's position, lines 2 and 3 are worked out
    -- again from the mapped points instead.
    local tvar = opts.theatre_var and opts.theatre_var(lat, lon)
    if tvar then
        local at = type(msg.sender_pos) == 'table' and msg.sender_pos or nl
        local svar = opts.sender_var and opts.sender_var(num(at.lat), num(at.lon))
        if svar then
            if hdg then hdg = (hdg + svar - tvar) % 360 end
            if egress_hdg then egress_hdg = (egress_hdg + svar - tvar) % 360 end
        end
        local ip = type(msg.positions) == 'table' and type(msg.positions.ip) == 'table' and msg.positions.ip
        local ip_lat, ip_lon = ip and num(ip.lat), ip and num(ip.lon)
        if ip_lat and ip_lon and frame == 'arma' and opts.coord then ip_lat, ip_lon = opts.coord(ip_lat, ip_lon, world) end
        if ip_lat and ip_lon then
            local d, b = leg(ip_lat, ip_lon, lat, lon)
            if d > 1 then hdg, dist_m = (b - tvar) % 360, d end
        end
    end
    local dist_nm = dist_m and clamp(dist_m / M_PER_NM, 0, 999) or 0

    local mark = MARK_TYPES[tostring(nl.mark_type or '')] or M.clean(nl.mark_type, 8)
    if nl.laser_code and nl.laser_code ~= M.null and tostring(nl.laser_code) ~= '' then
        mark = mark .. ' ' .. M.clean(nl.laser_code, 4)
    end
    if mark == '' then mark = 'NONE' end

    local desc = M.clean(nl.description, 40)
    local munition = M.clean(nl.munition, 16)
    if munition ~= '' then desc = (desc ~= '' and (desc .. ' ') or '') .. munition end
    if desc == '' then desc = M.clean(nl.callsign, 40) end

    local egress = M.clean(nl.egress_name, 20)
    local pull = M.clean(nl.egress_pull, 10)
    if pull ~= '' then egress = (egress ~= '' and (egress .. ' ') or '') .. pull end

    local friendly = M.clean(nl.friendly_text or nl.friendly_name, 30)
    if friendly == '' then friendly = 'SEE ATAK' end

    local sender_seed = tostring((nl.sender ~= M.null and nl.sender) or (msg.source ~= M.null and msg.source) or 'ARMATAK')
    local recipient = type(msg.recipient) == 'table' and msg.recipient or nil
    local dcs_unit = recipient and recipient.dcs_unit
    if dcs_unit == M.null then dcs_unit = nil end

    return {
        id = msg.id ~= M.null and msg.id or nl.uid,
        via = msg.via,
        dcs_unit = dcs_unit,
        sender_tn = opts.sender_tn or M.track_number(sender_seed, opts.own_tn),
        ip = M.clean(nl.ip_name, 20) ~= '' and M.clean(nl.ip_name, 20) or 'N/A',
        heading = hdg and (math.floor(hdg + 0.5) % 360) or 0,
        distance_nm = dist_nm,
        elevation_ft = elev_ft,          -- for the J12.0, J3.x and IDM point
        elevation_source = elev_src,     -- 'dcs_terrain', 'sender_msl' (wgs84) or 'sender'
        line4_ft = opts.line4 == 'sender' and sender_ft or elev_ft,
        description = desc,
        lat = lat,
        lon = lon,
        friendly = friendly,
        egress_heading = egress_hdg and (math.floor(egress_hdg + 0.5) % 360) or 0,
        mark = mark,
        egress = egress,
    }
end

-- Degrees-decimal-minutes the way DCS's LatToString/LongToString print them.
function M.ddm(lat, lon)
    local function part(v, pos, neg, degw)
        local h = v < 0 and neg or pos
        v = math.abs(v)
        local d = math.floor(v)
        local m = (v - d) * 60
        if m >= 59.9995 then d = d + 1; m = 0 end
        return string.format('%s%0' .. degw .. 'd %06.3f', h, d, m)
    end
    return part(lat, 'N', 'S', 2) .. ' ' .. part(lon, 'E', 'W', 3)
end

-- J28.2 free text in the layout of DCS's pack9Liner (verified offline):
--   J28.2,<src>,<dst>,1: IP:..//2: HDG:..//3: DIST:..//4: ELEV:..//5: DESC:..//
--   6: <ddm>//7: MARK:..//8: FRND:..//9: EGRS:..//
-- pack9Liner only takes a numeric egress heading; we write the egress name and
-- pull before it, which the MSG page shows as text (tested 2026-12-08).
function M.nine_line_text(f, own_tn)
    local egrs = string.format('%03d', f.egress_heading)
    if f.egress ~= '' then egrs = f.egress .. ' ' .. egrs end
    return string.format('J28.2,%s,%s,1: IP:%s//2: HDG:%03d//3: DIST:%.1f//4: ELEV:%.0f//5: DESC:%s//6: %s//7: MARK:%s//8: FRND:%s//9: EGRS:%s//',
        f.sender_tn, own_tn or '', f.ip, f.heading, f.distance_nm, f.line4_ft or f.elevation_ft, f.description,
        M.ddm(f.lat, f.lon), f.mark, f.friendly, egrs)
end

-- J12.0 mission assignment in the layout of DCS's packMissionAssignment
-- (src, dst, lat, lon, elev_ft, a, _, b): fields 9 and 15 are a and b, whose
-- meaning is not known; 5 and 7 are the values tested in the jet on
-- 2026-12-08 (TAD symbol + WILCO/CANTCO). Elevation is quantised to 25 ft.
--
-- Column map from SADL_msgsParser::J12_0::getIdx (wRadio.dll, 2026-12-08),
-- named by the field ids the other packers share (docs/DCS-SADL-FIELDS.md):
--   1 src TN  2 dst TN  3 =41 (fld 0F)  4 fld 19  5 fld 10 (text)  6 lat  7 lon
--   8 fld 2B (packer arg "a"; course in J2.2/J3.x)  9 fld 3C (speed in J2.2/J3.x)
--   10 fld 04  11 fld 29 elev  12 fld 2A elev  13 fld 1A  14 fld 1D (packer int "b")
--   15 fld 05  16 fld 06  17 fld 12 (text)  18 fld 3E (text)  19 fld 2C  20 fld 2D
--   21 fld 39 (text)  22 fld 3A (text)  23 fld 4E (text)  24 fld 4F (text)
-- `overrides` = { [column] = value } replaces columns 3-24 (J12.0 lab, see
-- M.parse_overrides); values are already sanitised.
M.J120_COLUMNS = 24
function M.mission_assignment_text(f, own_tn, overrides)
    local q = math.floor(math.max(f.elevation_ft, 0) / 25) * 25
    local text = string.format('J12.0,%s,%s,41,0,,%.5f,%.5f,5,0,,%d,%d,0,7,,,,,0,0,,,,',
        f.sender_tn, own_tn or '', f.lat, f.lon, q, q)
    if not overrides or next(overrides) == nil then return text end
    local cols = {}
    for c in (text .. ','):gmatch('([^,]*),') do cols[#cols + 1] = c end
    for col, v in pairs(overrides) do
        if type(col) == 'number' and col >= 3 and col <= M.J120_COLUMNS then cols[col + 1] = v end
    end
    return table.concat(cols, ',', 1, M.J120_COLUMNS + 1)
end

-- "8=123 14=3 17=ALPHA_ONE" -> { [8]='123', [14]='3', [17]='ALPHA ONE' } for
-- the J12.0 lab ('_' stands for a space; "9=" empties a column). Columns 3-24
-- only; letters, digits, '.', '-' and spaces, at most 20 characters.
function M.parse_overrides(s)
    if type(s) ~= 'string' or s == '' then return nil end
    local out, n = {}, 0
    for col, v in s:gmatch('(%d+)=(%S*)') do
        local c = tonumber(col)
        if c and c >= 3 and c <= M.J120_COLUMNS then
            v = v:upper():gsub('_', ' '):gsub('[^%w%.%- ]', ''):sub(1, 20)
            out[c] = v; n = n + 1
        end
    end
    if n == 0 then return nil end
    return out
end

---------------------------------------------------------------- composer messages
-- Messages composed in DCS by a Combined Arms player (armatak_dl_composer_hook)
-- arrive as `dl_message` JSON. Layouts below come from DCS's own packers in
-- wRadio.dll (SADL_msgsPacker), run offline on 2026-12-08.

-- J28.2 free text for the MSG page. Lines are separated by "//".
function M.text_message(sender_tn, own_tn, lines)
    local out = {}
    for _, l in ipairs(lines) do
        local c = M.clean(l, 40)
        if c ~= '' then out[#out + 1] = c end
        if #out >= 10 then break end
    end
    if #out == 0 then return nil, 'empty text' end
    return 'J28.2,' .. sender_tn .. ',' .. (own_tn or '') .. ',' .. table.concat(out, '//') .. '//'
end

-- J3.5 land (ground) point track, in the layout of packLandTrack
-- (srcTN, trackTN, i0, i1, i2, d1, lat, lon, d4, d5):
--   J3.5,<src>,<track>,0,<d1>,<lat>,<lon>,<d4>,<d5>,<i2>,<i0>,<i1>,0,,
-- Only the lat/lon columns are known for sure; the others are kept
-- configurable (opts.j35) until they are checked on the TAD.
function M.land_track_text(sender_tn, track_tn, lat, lon, o)
    o = o or {}
    return string.format('J3.5,%s,%s,0,%.0f,%.5f,%.5f,%.0f,%.0f,%d,%d,%d,0,,',
        sender_tn, track_tn, o.d1 or 0, lat, lon, o.d4 or 0, o.d5 or 0, o.i2 or 0, o.i0 or 0, o.i1 or 0)
end

-- J12.6 point (packMiniSPI: src, a, b, c, d, lat, lon, alt):
--   J12.6,<src>,<a>,<b>,<c>,<lat>,<lon>,,<alt rounded to 100>,<d>,,
function M.spi_text(sender_tn, lat, lon, alt_ft, o)
    o = o or {}
    local alt = math.floor((alt_ft or 0) / 100 + 0.5) * 100
    return string.format('J12.6,%s,%d,%d,%d,%.5f,%.5f,,%d,%d,,',
        sender_tn, o.a or 0, o.b or 0, o.c or 0, lat, lon, alt, o.d or 0)
end

-- 5-digit octal TN for a point id (stable, never 00000).
function M.point_tn(point_id, avoid)
    return M.track_number('PT:' .. tostring(point_id), avoid)
end

-- A dl_message 9-line's height is MSL (composer: the DCS map), not CoT's HAE.
function M.msl_nineline(nl)
    if type(nl) ~= 'table' then return nl end
    local t = {}
    for k, v in pairs(nl) do t[k] = v end
    t.alt_ref = 'msl'
    return t
end

local function latlon(t, opts)
    local lat, lon = num(t.lat), num(t.lon)
    if not lat or not lon then return nil, nil, 'no lat/lon' end
    if lat < -90 or lat > 90 or lon < -180 or lon > 180 then return nil, nil, 'lat/lon out of range' end
    return lat, lon
end

-- Map a dl_message to SADL text messages. Returns a table
--   { kind, id, sender_tn, msgs = { 'J..', ... }, wants_answer, point = {...} }
-- or nil, err. opts: own_tn, sender_tn (fixed), j35, j126 (field overrides),
-- coord (as from_cas_request). A dl_message is in the theatre's frame (the
-- in-DCS composer) unless its coord_frame says 'arma[:world]'.
function M.from_dl_message(msg, opts)
    opts = opts or {}
    if type(msg) ~= 'table' or msg.type ~= 'dl_message' then return nil, 'not a dl_message' end
    local frame, world = M.frame(msg)
    if frame == 'arma' and opts.coord and msg.coord_frame and msg.coord_frame ~= M.null and msg.coord_frame ~= '' then
        local moved = {}
        for k, v in pairs(msg) do moved[k] = v end
        local function move(t)
            local lat, lon = num(t.lat), num(t.lon)
            if not lat or not lon then return true end
            local a, b, why = opts.coord(lat, lon, world)
            if not a or not b then return nil, why or 'coordinate mapping failed' end
            t.lat, t.lon = a, b
            return true
        end
        local ok, why = move(moved)
        if ok and type(msg.nineline) == 'table' then
            local nl = {}
            for k, v in pairs(msg.nineline) do nl[k] = v end
            moved.nineline = nl
            ok, why = move(nl)
        end
        if not ok then return nil, why end
        msg = moved
    end
    local kind = msg.kind
    local seed = tostring((msg.from ~= M.null and msg.from) or 'CA')
    local src = opts.sender_tn or M.track_number(seed, opts.own_tn)
    local own = opts.own_tn or ''
    local r = { kind = kind, id = msg.id ~= M.null and msg.id or nil, sender_tn = src, msgs = {} }
    if kind == 'nine_line' then
        local f, err = M.from_cas_request({ type = 'cas_request', id = msg.id, recipient = msg.recipient,
            nineline = M.msl_nineline(msg.nineline), source = msg.from, coord_frame = 'wgs84' }, { own_tn = own, sender_tn = src })
        if not f then return nil, err end
        r.msgs = { M.nine_line_text(f, own), M.mission_assignment_text(f, own) }
        r.wants_answer = true
    elseif kind == 'text' then
        local lines = msg.lines
        if type(lines) ~= 'table' then lines = { tostring(msg.text or '') } end
        local t, err = M.text_message(src, own, lines)
        if not t then return nil, err end
        r.msgs = { t }
    elseif kind == 'mission' then
        local lat, lon, err = latlon(msg, opts)
        if not lat then return nil, err end
        local ovr = opts.allow_j12_overrides ~= false and M.parse_overrides(msg.j12) or nil
        r.msgs = { M.mission_assignment_text({ sender_tn = src, lat = lat, lon = lon,
            elevation_ft = clamp(num(msg.elev_ft) or 0, -1500, 30000) }, own, ovr) }
        r.overrides = ovr
        if msg.text and msg.text ~= M.null and tostring(msg.text) ~= '' then
            table.insert(r.msgs, 1, (M.text_message(src, own, { msg.text })))
        end
        r.wants_answer = true
    elseif kind == 'point' then
        local lat, lon, err = latlon(msg, opts)
        if not lat then return nil, err end
        local pid = tostring(msg.point_id ~= M.null and msg.point_id or msg.id or 'P')
        local fmt = msg.format == 'J12.6' and 'J12.6' or 'J3.5'
        local tn = M.point_tn(pid, own)
        local text = fmt == 'J12.6' and M.spi_text(src, lat, lon, clamp(num(msg.elev_ft) or 0, -1500, 30000), opts.j126)
            or M.land_track_text(src, tn, lat, lon, opts.j35)
        r.msgs = { text }
        r.point = { id = pid, format = fmt, tn = tn, text = text }
        if msg.label and msg.label ~= M.null and tostring(msg.label) ~= '' then
            -- a long id (ArmaTAK sends the marker's uid) would push the label off the line
            local head = #pid <= 12 and ('POINT ' .. pid) or 'POINT'
            table.insert(r.msgs, 1, (M.text_message(src, own, { head .. ': ' .. tostring(msg.label), M.ddm(lat, lon) })))
        end
    elseif kind == 'subscribe' then
        r.subscribe = true
    elseif kind == 'drop' then
        r.drop = tostring(msg.point_id ~= M.null and msg.point_id or '*')
    else
        return nil, 'unknown kind ' .. tostring(kind)
    end
    return r
end

-- WILCO/CANTCO reply for the gateway.
function M.response_json(id, dcs_unit, response, extra)
    local t = { type = 'cas_response', version = 1, id = id, dcs_unit = dcs_unit, response = response }
    if extra then for k, v in pairs(extra) do t[k] = v end end
    return M.json_encode(t)
end

return M
