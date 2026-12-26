-- Magnetic variation from the World Magnetic Model, picked by date as DCS does:
-- the newest 5-year epoch at or before the date (1985 for earlier dates, 2025
-- for later ones), with its secular change. No DCS APIs: unit-tested offline.
local DATA = require('armatak_wmm_data')
local M = {}
local NMAX = 12
local RAD = math.pi / 180
local A, F, RE = 6378.137, 1 / 298.257223563, 6371.2

-- { Year, Month, Day } (a mission's date) or os.date('!*t') -> decimal year.
function M.decimal_year(d)
    if type(d) ~= 'table' then return nil end
    local y, m, day = tonumber(d.Year or d.year), tonumber(d.Month or d.month), tonumber(d.Day or d.day)
    if not y or not m or not day then return nil end
    local before = { 0, 31, 59, 90, 120, 151, 181, 212, 243, 273, 304, 334 }
    local leap = y % 4 == 0 and (y % 100 ~= 0 or y % 400 == 0)
    local days = (before[m] or 0) + day - 1 + ((leap and m > 2) and 1 or 0)
    return y + days / (leap and 366 or 365)
end

-- Degrees east at sea level, or nil when it cannot be worked out.
function M.declination(lat, lon, year)
    if not (lat and lon and year) or math.abs(lat) > 89.99 then return nil end
    local epoch = math.max(1985, math.min(2025, math.floor(year / 5) * 5))
    local model, t = DATA[epoch], year - epoch
    local phi, lambda = lat * RAD, lon * RAD
    -- geodetic (WGS84, height 0) to geocentric spherical
    local e2 = F * (2 - F)
    local rc = A / math.sqrt(1 - e2 * math.sin(phi) ^ 2)
    local p, z = rc * math.cos(phi), rc * (1 - e2) * math.sin(phi)
    local r = math.sqrt(p * p + z * z)
    local phic = math.asin(z / r)
    -- Legendre functions of cos(colatitude) with derivatives, Schmidt semi-normalised
    local x, s = math.sin(phic), math.cos(phic)
    local P, dP, S = {}, {}, {}
    for n = 0, NMAX do P[n], dP[n], S[n] = {}, {}, {} end
    P[0][0], dP[0][0], S[0][0] = 1, 0, 1
    for n = 1, NMAX do
        for m = 0, n do
            if m == n then
                P[n][m] = s * P[n - 1][m - 1]
                dP[n][m] = s * dP[n - 1][m - 1] + x * P[n - 1][m - 1]
            elseif n == 1 then
                P[n][m] = x * P[n - 1][m]
                dP[n][m] = x * dP[n - 1][m] - s * P[n - 1][m]
            else
                local k = ((n - 1) * (n - 1) - m * m) / ((2 * n - 1) * (2 * n - 3))
                local p2, d2 = P[n - 2][m] or 0, dP[n - 2][m] or 0
                P[n][m] = x * P[n - 1][m] - k * p2
                dP[n][m] = x * dP[n - 1][m] - s * P[n - 1][m] - k * d2
            end
        end
        S[n][0] = S[n - 1][0] * (2 * n - 1) / n
        for m = 1, n do S[n][m] = S[n][m - 1] * math.sqrt((n - m + 1) * (m == 1 and 2 or 1) / (n + m)) end
    end
    local bt, bp, br, i = 0, 0, 0, 0
    for n = 1, NMAX do
        local ar = (RE / r) ^ (n + 2)
        for m = 0, n do
            i = i + 1
            local c = model[i]
            local g, h = c[1] + t * c[3], c[2] + t * c[4]
            local cm, sm = math.cos(m * lambda), math.sin(m * lambda)
            local pnm, dpnm = P[n][m] * S[n][m], dP[n][m] * S[n][m]
            br = br + (n + 1) * ar * (g * cm + h * sm) * pnm
            bt = bt - ar * (g * cm + h * sm) * dpnm
            bp = bp + ar * m * (g * sm - h * cm) * pnm
        end
    end
    if s < 1e-8 then return nil end
    local north, east, down = -bt, bp / s, -br
    local psi = phic - phi
    return math.atan2(east, north * math.cos(psi) - down * math.sin(psi)) / RAD
end

return M
