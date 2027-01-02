-- armatak_klv.lua -- MISB ST 0601 metadata (KLV: key, length, value) for the
-- targeting pod video: where the jet is, where the pod looks and the ground
-- point at the centre of the picture. The DLL (klv_relay) puts these packets
-- into the MPEG-TS stream beside the pictures. Pure Lua 5.1.
--   local KLV = require('armatak_klv')
--   local bytes = KLV.packet{ time_us = ..., sensor_lat = ..., ... }
local M = {}

-- UAS Datalink Local Set, the 16-byte universal key.
M.KEY = '\6\14\43\52\2\11\1\1\14\1\3\1\1\0\0\0'
M.VERSION = 19   -- tag 65: ST 0601.19
M.MISSION_ID = 'DCS SIMULATION'   -- tag 3: never taken for a real aircraft
-- MISP time (ST 0603) has no leap seconds: it is TAI less a fixed 8.000082 s,
-- and TAI is 37 s ahead of UTC since 2017. Tag 136 carries the whole seconds.
M.MISP_OFFSET_US = 28999918
M.LEAP_SECONDS = 29

-- v (a whole number, negative: two's complement) as n bytes, big end first.
local function be(v, n)
    if v < 0 then v = v + 2 ^ (8 * n) end
    local t = {}
    for i = n, 1, -1 do
        t[i] = string.char(v % 256)
        v = math.floor(v / 256)
    end
    return table.concat(t)
end

local function round(v) return math.floor(v + 0.5) end
local function clamp(v, lo, hi) if v < lo then return lo elseif v > hi then return hi end return v end

-- lo..hi mapped onto an unsigned n-byte number
local function umap(v, lo, hi, n)
    return be(round((clamp(v, lo, hi) - lo) / (hi - lo) * (2 ^ (8 * n) - 1)), n)
end
-- -max..max mapped onto a signed n-byte number (the most negative value means
-- "out of range" and is never sent)
local function smap(v, max, n)
    return be(round(clamp(v, -max, max) / max * (2 ^ (8 * n - 1) - 1)), n)
end
-- ST 0601 items 90 and 91: +/-90 degrees. A roll beyond that (inverted) is
-- sent as "out of range" (ST 0601.13-27), never clamped.
local function fullPitch(v) return smap(v, 90, 4) end
local function fullRoll(v) return math.abs(v) > 90 and '\128\0\0\0' or smap(v, 90, 4) end
local function angle(v) return umap(v % 360, 0, 360, 4) end
local function heading(v) return umap(v % 360, 0, 360, 2) end

-- Security marking (ST 0102), only ever what the settings say.
local CLASSES = { UNCLASSIFIED = 1, RESTRICTED = 2, CONFIDENTIAL = 3, SECRET = 4, ['TOP SECRET'] = 5 }

-- The countries each DCS map shows (ISO 3166), by the mission's theatre name,
-- for object_countries = 'map'. ST 0102.10-26 wants the country under the
-- centre of the picture listed (others may be too), and the gateway does not
-- work that out: so every country the pod could look at, the main one first.
-- From general knowledge of the maps: when in doubt a country is listed.
M.MAP_COUNTRIES = {
    Caucasus = 'GE;RU;TR;AM;AZ;UA',
    Nevada = 'US',
    PersianGulf = 'AE;IR;OM;QA;SA;BH',
    Syria = 'SY;LB;CY;TR;IL;JO;IQ;PS',
    SinaiMap = 'EG;IL;JO;SA;PS;LB;SY',
    Falklands = 'FK;AR;CL',
    MarianaIslands = 'GU;MP',
    MarianaIslandsWWII = 'GU;MP',
    Normandy = 'FR;GB;BE;JE;GG',
    TheChannel = 'FR;GB;BE;NL',
    Kola = 'NO;SE;FI;RU',
    Afghanistan = 'AF;PK;IR;TM;UZ;TJ;CN',
    Iraq = 'IQ;IR;SY;TR;JO;SA;KW',
    GermanyCW = 'DE;PL;CZ;DK;NL;BE;LU;FR;AT;CH',
}

-- cfg = { classification, classifying_country, object_countries } with ISO
-- 3166 two-letter codes (several object countries: 'CA;US'); the classifying
-- country may also be 'NATO', and object_countries may be 'map'. -> a clean
-- copy, or nil when any of the three is missing or wrong: a marking is not
-- guessed. nil, 'map' when only the map's countries are not known.
function M.security(cfg, theatre)
    if type(cfg) ~= 'table' then return nil end
    local class = tostring(cfg.classification or ''):upper()
    local by = tostring(cfg.classifying_country or ''):upper()
    local of = tostring(cfg.object_countries or ''):upper()
    if not CLASSES[class] or not (by == 'NATO' or by:match('^%a%a$')) then return nil end
    if of == 'MAP' then
        of = M.MAP_COUNTRIES[theatre or '']
        if not of then return nil, 'map' end
    end
    for c in (of .. ';'):gmatch('([^;]*);') do
        if not c:match('^%a%a$') then return nil end
    end
    return { classification = class, classifying_country = by, object_countries = of }
end

local function item(tag, value) return string.char(tag, #value) .. value end

-- The local set inside tag 48. Country codes: ISO 3166 two-letter (method 1),
-- or for a NATO classifying country ISO 3166 mixed (11); the object countries are UTF-16, the rest ASCII; version ST 0102.12.
local function securitySet(s)
    local method = #s.classifying_country == 4 and '\11' or '\1'
    return item(1, string.char(CLASSES[s.classification])) .. item(2, method) .. item(3, '//' .. s.classifying_country)
        .. item(12, '\1') .. item(13, (s.object_countries:gsub('.', '\0%0'))) .. item(22, be(12, 2))
end

-- ST 1204 core identifier: version 1; the sensor and the platform are both
-- "virtual" (they are simulated), each with 16 bytes of its own.
local function coreId(id) return '\1\80' .. id.sensor .. id.platform end

-- tag, field name, encoder. In the order they are sent (the time comes first).
local TAGS = {
    { 2,  'time_us',          function(v) return be(math.floor(v), 8) end },
    { 3,  'mission_id',       function(v) return tostring(v):sub(1, 127) end },
    { 5,  'platform_heading', heading },
    { 6,  'platform_pitch',   function(v) return smap(v, 20, 2) end },
    { 7,  'platform_roll',    function(v) return smap(v, 50, 2) end },
    { 10, 'platform',         function(v) return tostring(v):sub(1, 100) end },
    { 11, 'sensor',           function(v) return tostring(v):sub(1, 100) end },
    { 12, 'coordinates',      function(v) return tostring(v):sub(1, 100) end },
    { 13, 'sensor_lat',       function(v) return smap(v, 90, 4) end },
    { 14, 'sensor_lon',       function(v) return smap(v, 180, 4) end },
    { 15, 'sensor_alt',       function(v) return umap(v, -900, 19000, 2) end },
    { 16, 'hfov',             function(v) return umap(v, 0, 180, 2) end },
    { 17, 'vfov',             function(v) return umap(v, 0, 180, 2) end },
    { 18, 'rel_azimuth',      angle },
    { 19, 'rel_elevation',    function(v) return smap(v, 180, 4) end },
    { 20, 'rel_roll',         angle },
    { 21, 'slant_range',      function(v) return umap(v, 0, 5000000, 4) end },
    { 22, 'target_width',     function(v) return umap(v, 0, 10000, 2) end },
    { 23, 'center_lat',       function(v) return smap(v, 90, 4) end },
    { 24, 'center_lon',       function(v) return smap(v, 180, 4) end },
    { 25, 'center_elevation', function(v) return umap(v, -900, 19000, 2) end },
    { 48, 'security',         securitySet },
    { 65, 'version',          function(v) return be(v, 1) end },
    { 90, 'platform_pitch_full', fullPitch },
    { 91, 'platform_roll_full',  fullRoll },
    { 94, 'core_id',          coreId },
    { 136, 'leap_seconds',    function(v) return be(v, 1) end },
}

-- BER length
local function length(n)
    if n < 128 then return string.char(n) end
    if n < 256 then return '\129' .. string.char(n) end
    return '\130' .. be(n, 2)
end

-- The 16-bit sum ST 0601 puts last: over everything before the value itself.
function M.checksum(s)
    local sum = 0
    for i = 1, #s do
        local b = s:byte(i)
        sum = (sum + (i % 2 == 1 and b * 256 or b)) % 65536
    end
    return sum
end

-- fields: by the names above; a missing one is left out. -> the packet
function M.packet(fields)
    local body = {}
    for _, t in ipairs(TAGS) do
        local v = fields[t[2]]
        if t[2] == 'version' and v == nil then v = M.VERSION end
        if v ~= nil then
            local enc = t[3](v)
            -- tags from 128 take two bytes (BER-OID)
            local tag = t[1] < 128 and string.char(t[1]) or string.char(128 + math.floor(t[1] / 128), t[1] % 128)
            body[#body + 1] = tag .. length(#enc) .. enc
        end
    end
    body = table.concat(body)
    local head = M.KEY .. length(#body + 4) .. body .. '\1\2'
    return head .. be(M.checksum(head), 2)
end

return M
