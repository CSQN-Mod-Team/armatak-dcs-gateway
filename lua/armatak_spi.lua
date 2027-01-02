-- armatak_spi.lua -- reads the A-10C's and A-10C II's SPI and says whether the
-- SADL is transmitting it. Pure Lua over the native module and DCS's Export table, so
-- it can be tested with mocks.
--
--   local SPI = require('armatak_spi')
--   local snap, why = SPI.read(require('armatak_sadl'), SPI.default_converter())
--   -- snap = { lat=, lon=, alt_m=, source='TGP', broadcast_set=bool,
--   --          broadcast_on=bool, transmitting=bool, x=, y=, z= }
--
--   local tr = SPI.tracker{ min_move_m = 10, refresh_s = 5 }
--   local ev = tr:update(snap, now)   -- nil | { kind='spi', ... } | { kind='spi_stop' }
--
-- Call native.find_sadl() first (the gateway hook already does): without the
-- SADL the broadcast flags are unknown and `transmitting` is false.
local M = {}

-- A-10C II Cockpit\Scripts\devices.lua ids of the devices that can own the SPI.
M.SOURCES = {
    [10] = 'MAVERICK', [11] = 'TGP', [12] = 'HUD', [19] = 'HUD', [21] = 'STEERPOINT',
    [26] = 'TAD', [32] = 'SADL', [33] = 'IAM', [57] = 'TISL', [75] = 'HMCS',
}
-- Fallback by class name when the device id is unknown.
local CLASS_HINTS = {
    {'TGP', 'TGP'}, {'Litening', 'TGP'}, {'Maverick', 'MAVERICK'}, {'TAD', 'TAD'},
    {'Navigation', 'STEERPOINT'}, {'HUD', 'HUD'}, {'IFFCC', 'HUD'}, {'IAM', 'IAM'},
    {'HMCS', 'HMCS'}, {'Helmet', 'HMCS'}, {'TISL', 'TISL'}, {'SADL', 'SADL'},
}

function M.source_name(raw)
    if raw.source_device and M.SOURCES[raw.source_device] then return M.SOURCES[raw.source_device] end
    local cls = raw.source
    if type(cls) == 'string' then
        for _, h in ipairs(CLASS_HINTS) do
            if cls:find(h[1], 1, true) then return h[2] end
        end
        return cls
    end
    return 'UNKNOWN'
end

-- Converter from DCS world x/z (metres) to lat, lon: Export's
-- LoCoordinatesToGeoCoordinates, else the terrain module (GameGUI state).
function M.default_converter()
    local E = rawget(_G, 'Export')
    if E and E.LoCoordinatesToGeoCoordinates then
        return function(x, z)
            local g = E.LoCoordinatesToGeoCoordinates(x, z)
            return g.latitude, g.longitude
        end
    end
    local ok, T = pcall(require, 'terrain')
    if ok and T and T.convertMetersToLatLon then
        return function(x, z) return T.convertMetersToLatLon(x, z) end
    end
    return nil
end

-- read(native, conv) -> snapshot | nil, reason.  conv(x, z) -> lat, lon
function M.read(native, conv)
    local raw, why = native.spi()
    if not raw then return nil, why end
    if raw.x ~= raw.x or raw.z ~= raw.z then return nil, 'SPI is NaN' end
    if raw.x == 0 and raw.y == 0 and raw.z == 0 then return nil, 'no SPI' end
    if not conv then return nil, 'no coordinate converter' end
    local ok, lat, lon = pcall(conv, raw.x, raw.z)
    if not ok or type(lat) ~= 'number' or type(lon) ~= 'number' then return nil, 'coordinate conversion failed' end
    return {
        lat = lat, lon = lon, alt_m = raw.y,
        x = raw.x, y = raw.y, z = raw.z,
        source = M.source_name(raw), source_class = raw.source,
        broadcast_set = raw.broadcast_set, broadcast_on = raw.broadcast_on,
        transmitting = raw.broadcast_on == true,
    }
end

-- Emits an 'spi' event when transmission starts, when the SPI moves more than
-- min_move_m or its source changes, and every refresh_s while it stays put;
-- one 'spi_stop' when transmission ends (or the SPI can no longer be read).
local Tracker = {}
Tracker.__index = Tracker

function M.tracker(opts)
    opts = opts or {}
    return setmetatable({
        min_move_m = opts.min_move_m or 10,
        refresh_s = opts.refresh_s or 5,
        last = nil, last_t = nil,
    }, Tracker)
end

function Tracker:update(snap, now)
    if not (snap and snap.transmitting) then
        if self.last then self.last = nil; self.last_t = nil; return { kind = 'spi_stop' } end
        return nil
    end
    local l = self.last
    local send = not l
        or snap.source ~= l.source
        or ((snap.x - l.x) ^ 2 + (snap.y - l.y) ^ 2 + (snap.z - l.z) ^ 2) > self.min_move_m ^ 2
        or (now - self.last_t) >= self.refresh_s
    if not send then return nil end
    self.last = snap; self.last_t = now
    local ev = { kind = 'spi' }
    for k, v in pairs(snap) do ev[k] = v end
    return ev
end

return M
