-- armatak_pod_fov.lua -- the targeting pod's live field of view, read from the
-- text of the pod page (list_indication) on the right display. Pure Lua 5.1.
--   local FOV = require('armatak_pod_fov')
--   local id = FOV.indication_id(unit_type)          -- nil: cannot be read
--   local hfov, vfov = FOV.fov(unit_type, text)      -- degrees, or nil
--
-- The angles are the full width of the picture, measured in DCS. Anything the
-- page does not say clearly (another page, another pod, a view that was never
-- measured) gives nil: an angle is not guessed. The OH58D has no readable zoom.
-- The AH-64D's view is on no page: M.apache below watches the view switch.
local M = {}

-- list_indication device of the right display, by DCS type
local IDS = { ['A-10C'] = 2, ['A-10C_2'] = 2, ['FA-18C_hornet'] = 3, ['F-16C_50'] = 5 }

function M.indication_id(unit_type) return IDS[unit_type or ''] end

-- "-----", a name, then its value (none, one or several lines)
local function elements(text)
    local out, name, val, want = {}, nil, {}, false
    local function close()
        if name then out[#out + 1] = { name, (table.concat(val):match('^%s*(.-)%s*$')) } end
        name, val = nil, {}
    end
    for line in (text .. '\n'):gmatch('(.-)\r?\n') do
        if line:match('^%-%-%-%-%-+$') then close(); want = true
        elseif want then name, want = line, false
        elseif line == 'children are {' or line == '}' then close()
        elseif name then val[#val + 1] = line end
    end
    close()
    return out
end

-- The one value among the elements `pick` accepts; nil when none, or when two
-- of them disagree.
local function one(els, pick)
    local found
    for _, e in ipairs(els) do
        if pick(e[1], e[2]) then
            if found and found ~= e[2] then return nil end
            found = e[2]
        end
    end
    return found
end

-- Several of the pages' label elements have generated names, so those are
-- found by what they say.
local function says(els, words)
    return one(els, function(_, v) return words[v] ~= nil end)
end

local function named(els, name)
    return one(els, function(n) return n == name end)
end

local function set(...)
    local t = {}
    for _, v in ipairs({ ... }) do t[v] = v end
    return t
end

-- Litening in the A-10C and the Viper: 0Z..9Z, the angle divided by (Z + 1)
local function litening(els, zoomName, sensors)
    local z = tonumber((named(els, zoomName) or ''):match('^(%d)Z$'))
    local sensor = says(els, sensors)
    local view = says(els, set('WIDE', 'NARO'))
    if not z or not sensor or not view then return nil end
    local tv = sensor == 'CCD' or sensor == 'TV'
    local base = view == 'NARO' and 1.0 or (tv and 3.5 or 4.0)
    return base / (z + 1)
end

local function a10(els) return litening(els, 'TGP_zoom_level', set('CCD', 'WHOT', 'BHOT')) end

local function hornetLitening(els)
    local z = tonumber((named(els, 'MPD_FLIR_ZoomValue') or ''):match('^Z(%d)$'))
    local sensor = says(els, set('CCD', 'FLIR'))
    local view = says(els, set('WIDE', 'NAR'))
    if not z or not sensor or not view then return nil end
    if sensor == 'FLIR' then
        return (view == 'WIDE' and 4.4 or 1.3) / (1 + 0.27 * z)
    end
    return (view == 'WIDE' and 3.5 or 1.0) / (1 + 0.28 * z)
end

-- IR and TV alike; only these views and zoom steps exist
local ATFLIR = {
    WFOV = { ['Z1.0'] = 6.0 },
    MFOV = { ['Z1.0'] = 3.0, ['Z2.0'] = 1.5 },
    NAR = { ['Z1.0'] = 0.70, ['Z2.0'] = 0.35 },
}

local function hornet(els)
    local z = named(els, 'MPD_AFLIR_ZoomValue_Z')
    if not z then return hornetLitening(els) end
    local view = says(els, ATFLIR)
    return view and ATFLIR[view][z] or nil
end

-- Sniper, 1.0X..4.0X. In TV the view label reads TV instead of WIDE or NARO.
-- XR is its own fixed view, measured at 1.0X: the label it needs, its angle.
local SNIPER_XR = { ['W-XR'] = { 'WIDE', 1.5 }, ['N-XR'] = { 'NARO', 0.42 }, TVXR = { 'TV', 0.21 } }

local function sniper(els)
    local x = tonumber((named(els, 'ATP_ZoomLevel') or ''):match('^(%d%.%d)X$'))
    local flir = says(els, set('WHOT', 'BHOT'))
    local view = says(els, set('WIDE', 'NARO'))
    local tv = false
    for _, e in ipairs(els) do
        if e[2] == 'TV' or e[2] == 'TVXR' then tv = true end
    end
    if tv then
        if flir or view then return nil end
        view = 'TV'
    elseif not flir then
        return nil
    end
    if not x or x < 1 or not view then return nil end
    local xr = one(els, function(n, v) return (n == 'ATP_XR_Processing_Label' and v ~= '') or SNIPER_XR[v] ~= nil end)
    if xr then
        local m = SNIPER_XR[xr]
        return (m and m[1] == view and x == 1) and m[2] or nil
    end
    return (view == 'NARO' and 1.25 or 4.5) / x
end

local function viper(els)
    if named(els, 'ATP_ZoomLevel') then return sniper(els) end
    return litening(els, 'TGP_ZoomLevel', set('WHOT', 'BHOT', 'TV'))
end

local READ = { ['A-10C'] = a10, ['A-10C_2'] = a10, ['FA-18C_hornet'] = hornet, ['F-16C_50'] = viper }

-- unit_type and the text of its indication -> hfov, vfov in degrees, or nil.
-- These pictures are square, so both are the same.
function M.fov(unit_type, text)
    local read = READ[unit_type or '']
    if not read or type(text) ~= 'string' then return nil end
    local v = read(elements(text))
    if not v then return nil end
    return v, v
end

-- -> get(id): the text of a cockpit display, or nil. A hook may have
-- list_indication itself (the Export table); net.dostring_in into the export
-- state is the way that has been seen to work. export, net: DCS's tables.
function M.reader(export, net, log)
    local how, failed
    return function(id)
        local text, by
        if type(export) == 'table' and export.list_indication then
            local ok, s = pcall(export.list_indication, id)
            if ok and type(s) == 'string' and s ~= '' then text, by = s, 'Export.list_indication' end
        end
        if not text then
            local ok, s, good = pcall(net.dostring_in, 'export', string.format(
                'local ok, s = pcall(list_indication, %d) return ok and tostring(s or "") or ""', id))
            if ok and good ~= false and type(s) == 'string' then
                if s ~= '' then text, by = s, 'net.dostring_in' end
            elseif not failed then
                failed = true
                log('video: the pod page cannot be read (' .. tostring(s)
                    .. '); its zoom is not sent and the map cone uses sensor_fov')
            end
        end
        if by and by ~= how then how = by; log('video: pod page read with ' .. by) end
        return text
    end
end

-- ------------------------------------------- AH-64D TADS, front seat (CPG)
-- The view switch shows only while it is held (cockpit arguments 492 and 493),
-- so it is read every frame and the last press remembered. Unknown, and so no
-- angle: before the first press, in the back seat (nothing shows the view the
-- AI gunner takes), or when the TADS is not the sight.
local APACHE = {
    FLIR = { W = 34, M = 6.8, N = 2.1, Z = 1.0 },
    TV = { W = 2.7, M = 2.7, N = 0.62, Z = 0.31 },
}
local APACHE_SQUARE = 0.87   -- the picture's height against its width
local TADS_PAGE = 20         -- the indication with the sight and sensor
local SEAT_EVERY_S = 0.5

local ARGS_CODE = 'local d = GetDevice(0) if not d or not d.get_argument_value then return "" end '
    .. 'return tostring(d:get_argument_value(492)) .. " " .. tostring(d:get_argument_value(493))'
-- cockpit param SEAT: 1 in front, 0 in back
local SEAT_CODE = 'local p = list_cockpit_params() '
    .. 'return tostring(p):match([[%f[%w_]SEAT"?%s*[:=]%s*"?([%d%.]+)]]) or ""'
M.SEAT_CODE = SEAT_CODE

local Apache = {}
Apache.__index = Apache

-- net: DCS's table; get: a M.reader. -> :frame(now), :fov(), :forget()
function M.apache(net, get, log)
    return setmetatable({ net = net, get = get, log = log }, Apache)
end

function Apache:run(code)
    local ok, s, good = pcall(self.net.dostring_in, 'export', code)
    if ok and good ~= false and type(s) == 'string' then return s end
    if not self.failed then
        self.failed = true
        self.log('video: the Apache cockpit cannot be read (' .. tostring(s) .. '); its field of view is not sent')
    end
end

function Apache:forget() self.view, self.front, self.seat_at = nil, false, nil end

function Apache:frame(now)
    local a, b = (self:run(ARGS_CODE) or ''):match('^(%S+) (%S+)$')
    a, b = tonumber(a), tonumber(b)
    if not a or not b then return self:forget() end
    if not self.seat_at or now < self.seat_at or now - self.seat_at >= SEAT_EVERY_S then
        self.seat_at = now
        self.front = tonumber(self:run(SEAT_CODE) or '') == 1
        if not self.front then self.view = nil end
    end
    if not self.front then return end
    if b > 0.5 then self.view = 'W'
    elseif a < -0.5 then self.view = 'M'
    elseif b < -0.5 then self.view = 'N'
    elseif a > 0.5 then self.view = 'Z' end
end

-- -> hfov, vfov in degrees, or nil
function Apache:fov()
    if not self.view or not self.front then return nil end
    local text = self.get(TADS_PAGE)
    if type(text) ~= 'string' then return nil end
    local els = elements(text)
    local angles = APACHE[named(els, 'SelectedSensor') or '']
    if not angles or named(els, 'SightSelectStatus') ~= 'TADS' then return nil end
    local h = angles[self.view]
    return h, h * APACHE_SQUARE
end

return M
