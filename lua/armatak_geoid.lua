-- Geoid height (EGM96) so altitudes can be told apart: DCS and the datalinks use
-- MSL (height above the geoid), ATAK/CoT use HAE (height above the WGS84 ellipsoid).
--   HAE = MSL + N        MSL = HAE - N        N = M.undulation(lat, lon)
-- N is about +20 m over the Caucasus, -30 m over Nevada, +10 m over the Gulf, so
-- skipping the correction puts a target on the 9-line that far off the ground.
-- The grid (armatak_geoid_data.lua) is EGM96 at 1 degree, read row by row on first use.
local M = {}
M.enabled = true   -- the hook sets this from cfg.geoid_correct

local data
local cache = {}   -- row index -> array of N in metres

local function grid()
    if data == nil then
        local ok, d = pcall(require, 'armatak_geoid_data')
        data = ok and type(d) == 'table' and d or false
    end
    return data or nil
end

local function row(d, i)
    local r = cache[i]
    if r then return r end
    local s = d.rows[i + 1]
    if not s then return nil end
    r = {}
    local n = 0
    for v in s:gmatch('%-?%d+') do n = n + 1; r[n] = tonumber(v) * d.unit_m end
    cache[i] = r
    return r
end

-- Geoid undulation in metres at lat/lon (degrees), bilinear; 0 if unavailable.
function M.undulation(lat, lon)
    lat, lon = tonumber(lat), tonumber(lon)
    if not lat or not lon or lat ~= lat or lon ~= lon then return 0 end
    local d = grid()
    if not d then return 0 end
    if lat > 90 then lat = 90 elseif lat < -90 then lat = -90 end
    lon = (lon + 180) % 360 - 180
    local fy = (lat - d.lat0) / d.step
    local fx = (lon - d.lon0) / d.step
    local i, j = math.floor(fy), math.floor(fx)
    local last = #d.rows - 1
    if i >= last then i = last - 1 end
    local ty, tx = fy - i, fx - j
    local r0, r1 = row(d, i), row(d, i + 1)
    if not r0 or not r1 then return 0 end
    local a, b, c, e = r0[j + 1], r0[j + 2], r1[j + 1], r1[j + 2]
    if not (a and b and c and e) then return 0 end
    return a * (1 - ty) * (1 - tx) + b * (1 - ty) * tx + c * ty * (1 - tx) + e * ty * tx
end

-- HAE (ellipsoid) metres -> MSL metres at lat/lon. No-op when disabled.
function M.hae_to_msl(hae, lat, lon)
    if not M.enabled then return hae end
    return hae - M.undulation(lat, lon)
end

-- MSL metres -> HAE metres at lat/lon. No-op when disabled.
function M.msl_to_hae(msl, lat, lon)
    if not M.enabled then return msl end
    return msl + M.undulation(lat, lon)
end

return M
