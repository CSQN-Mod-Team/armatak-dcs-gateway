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
local function angle(v) return umap(v % 360, 0, 360, 4) end
local function heading(v) return umap(v % 360, 0, 360, 2) end

-- tag, field name, encoder. In the order they are sent (the time comes first).
local TAGS = {
    { 2,  'time_us',          function(v) return be(math.floor(v), 8) end },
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
    { 23, 'center_lat',       function(v) return smap(v, 90, 4) end },
    { 24, 'center_lon',       function(v) return smap(v, 180, 4) end },
    { 25, 'center_elevation', function(v) return umap(v, -900, 19000, 2) end },
    { 65, 'version',          function(v) return be(v, 1) end },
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
            body[#body + 1] = string.char(t[1]) .. length(#enc) .. enc
        end
    end
    body = table.concat(body)
    local head = M.KEY .. length(#body + 4) .. body .. '\1\2'
    return head .. be(M.checksum(head), 2)
end

return M
