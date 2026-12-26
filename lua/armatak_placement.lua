-- ArmaTAK SADL gateway: where the Arma terrain sits on the DCS theatre.
--
-- One setting, the mission's SRS_A3_Map.hpp (or the same values as a table),
-- used both ways: Arma positions are shifted onto the theatre on the way in,
-- and the jet's positions are shifted back for tablets that work in the Arma
-- frame. A hand-written map_coord still works; its inverse is found here.
-- "Arma positions" are the lat/lon ArmaTAK's projection gives.
-- Keep hub/placement.py in step. Plain Lua 5.1, no DCS calls.
local M = {}

local function num(v)
    v = tonumber(v)
    if v and v == v and v > -math.huge and v < math.huge then return v end
    return nil
end

-- { world, mode, shift = { dlat, dlon } } -> checked placement, or nil, why.
function M.make(t)
    if type(t) ~= 'table' then return nil, 'placement must be a table or the path of SRS_A3_Map.hpp' end
    local world = t.world
    if type(world) ~= 'string' or not world:match('^[%w_]+$') then return nil, 'placement: world must be the Arma worldName' end
    local mode = num(t.mode or 0)
    if mode ~= 0 and mode ~= 1 then return nil, 'placement: mode must be 0 or 1' end
    local s = type(t.shift) == 'table' and t.shift or {}
    local dlat, dlon = num(s[1]), num(s[2])
    if not dlat or not dlon or math.abs(dlat) > 180 or math.abs(dlon) > 360 then
        return nil, 'placement: shift must be { latitude, longitude } in degrees'
    end
    return { world = world:lower(), mode = mode, dlat = dlat, dlon = dlon }
end

-- SRS-A3's mission file: class SRS_A3_Map { world = ".."; mode = 0; shift[] = {"..",".."}; };
function M.parse_hpp(text)
    text = tostring(text):gsub('/%*.-%*/', ''):gsub('//[^\n]*', '')
    local at = select(2, text:find('class%s+SRS_A3_Map%s*{'))
    local body = at and text:sub(at + 1) or ''
    local world = body:match('%f[%w]world%s*=%s*"([^"]*)"%s*;')
    local mode = body:match('%f[%w]mode%s*=%s*(%d+)%s*;')
    local a, b = body:match('%f[%w]shift%[%]%s*=%s*{%s*"?([%-%+%d%.eE]+)"?%s*,%s*"?([%-%+%d%.eE]+)"?%s*}%s*;')
    if not (world and mode and a) then return nil, 'not an SRS_A3_Map.hpp (needs class SRS_A3_Map with world, mode and shift[])' end
    return M.make({ world = world, mode = mode, shift = { a, b } })
end

-- The conversion for this config, or nil (nothing set), or nil, why.
--   opts.placement  table as M.make, or the path of SRS_A3_Map.hpp
--   opts.map_coord  function(lat, lon, world) -> lat, lon; wins over placement
--   opts.dir        folder a relative path is read from
-- Returns { to_dcs(lat, lon, world) -> lat, lon | nil, nil, why;
--           to_arma(lat, lon) -> lat, lon | nil;  frame() -> 'arma[:world]' }
function M.new(opts)
    local world                     -- the last Arma world named by an input
    local function seen(w) if w and w ~= '' then world = tostring(w):lower() end end

    local forward = opts.map_coord
    if type(forward) == 'function' then
        return {
            to_dcs = function(lat, lon, w) seen(w); return forward(lat, lon, w) end,
            -- the inverse of any smooth, near-translation mapping
            to_arma = function(lat, lon)
                local x, y = lat, lon
                for _ = 1, 30 do
                    local ok, a, b = pcall(forward, x, y, world)
                    if not ok or not num(a) or not num(b) then return nil end
                    local ex, ey = lat - a, lon - b
                    if math.abs(ex) < 1e-8 and math.abs(ey) < 1e-8 then return x, y end
                    x, y = x + ex, y + ey
                end
                return nil
            end,
            frame = function() return world and ('arma:' .. world) or 'arma' end,
        }
    end

    local p = opts.placement
    if p == nil or p == '' then return nil end
    local made, why
    if type(p) == 'string' then
        local path = p
        if not (path:match('^%a:') or path:match('^[\\/]')) then path = (opts.dir or '') .. path end
        local f = io.open(path, 'rb')
        if not f then return nil, 'placement: cannot read ' .. path end
        local text = f:read(65536) or ''
        f:close()
        made, why = M.parse_hpp((text:gsub('^\239\187\191', '')))
    else
        made, why = M.make(p)
    end
    if not made then return nil, why end
    return {
        to_dcs = function(lat, lon, w)
            if w and w ~= '' and tostring(w):lower() ~= made.world then
                return nil, nil, 'position is on ' .. tostring(w) .. ', the mission placement is for ' .. made.world
            end
            return lat + made.dlat, lon + made.dlon
        end,
        to_arma = function(lat, lon) return lat - made.dlat, lon - made.dlon end,
        frame = function() return 'arma:' .. made.world end,
    }
end

return M
