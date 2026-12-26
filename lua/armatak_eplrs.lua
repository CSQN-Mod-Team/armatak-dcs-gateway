-- ArmaTAK SADL gateway: friendly ground PPLI (EPLRS) from ATAK self-SA.
--
-- A JTAC's ATAK/WinTAK sends its own position (self-SA) as CoT. This module
-- keeps the latest one per client and turns it into the text DCS's own EPLRS
-- ground units put on the datalink, a K05.01 ground PPLI, which the hook
-- injects into the player's A-10C II SADL (avSADL::parse_K05_01_Msg ->
-- updateEPLRS_Item): the JTAC shows on the TAD as a friendly ground track.
--
-- K05.01 layout, from SADL_msgsPacker::packGroundPPLI (wRadio.dll) and its one
-- caller, the ground vehicle datalink in Transport.dll (DCS 2.9.30):
--   K05.01,<TN>,<alt ft>,<lat %.5f>,<lon %.5f>,<course deg>,<speed kt>,<platform>
--   TN        4-digit decimal (SADL_msgsPacker::getUniqueStrTN: '0' + n when n < 1000)
--   alt       unit altitude MSL in feet, integer
--   course    true course in degrees, integer
--   speed     ground speed in knots, integer
--   platform  0 generic ground, 5 SAM / SAM TR, 6 tanks (Transport.dll's choice)
-- The hook also uses it for the proxy fallback (armatak_eplrs_proxy.lua).
local LI = require('armatak_link_in')
local M = {}
local okG, GEOID = pcall(require, 'armatak_geoid')   -- EGM96: HAE <-> MSL
if not okG then GEOID = { hae_to_msl = function(h) return h end, msl_to_hae = function(m) return m end } end

local FT_PER_M = 3.280839895013123
local KT_PER_MPS = 1.9438444924406046

M.DEFAULTS = {
    mode = 'inject',     -- 'inject' (into this client's jet), 'proxy' (spawn EPLRS vehicles, server), 'both', 'off'
    source = 'atak',     -- 'atak': only TAK clients' self-SA; 'friendly_ground': every a-f-G event
    roles = nil,         -- e.g. { 'Forward Observer', 'JTAC' }: only TAK clients with this team role
    callsigns = nil,     -- e.g. { 'JTAC1' }: only these callsigns
    interval = 5,        -- seconds between K05.01 injections per client
    stale_s = 120,       -- forget a client this long after its last self-SA
    tn_base = 7000,      -- TNs are tn_base + (hash of the uid % 1000), 4 digits
    tns = nil,           -- fixed TN per callsign, e.g. { JTAC1 = '7701' }
    platform = 0,        -- K05.01 platform: 0 generic ground
    max_clients = 16,
}

function M.config(user)
    local o = {}
    for k, v in pairs(M.DEFAULTS) do o[k] = v end
    for k, v in pairs(user or {}) do o[k] = v end
    return o
end

local function round(x) return math.floor(x + 0.5) end

-- K05.01 text for one ground PPLI. alt_m MSL (metres), course deg true,
-- speed m/s.
function M.k0501(tn, lat, lon, alt_m, course_deg, speed_mps, platform)
    local alt = round((alt_m or 0) * FT_PER_M)
    local crs = round(course_deg or 0) % 360
    local spd = math.max(0, round((speed_mps or 0) * KT_PER_MPS))
    return string.format('K05.01,%s,%d,%.5f,%.5f,%d,%d,%d', tn, alt, lat, lon, crs, spd, platform or 0)
end

-- Stable 4-digit TN for a CoT uid (djb2 hash).
function M.tn_for(uid, base)
    local h = 5381
    for i = 1, #uid do h = (h * 33 + uid:byte(i)) % 4294967296 end
    return string.format('%04d', ((base or 7000) + h % 1000) % 10000)
end

local function inList(list, v)
    if not list then return true end
    for _, x in ipairs(list) do if x == v then return true end end
    return false
end

-- Fields of one CoT event (XML string or takproto_decode table) that matter
-- here: identity, position, TAK-client markers, course/speed.
function M.read(ev)
    local e = LI.event(ev)
    if not e then return nil end
    local d = e.detail or ''
    local r = { uid = e.uid, type = e.type, how = e.how, callsign = e.callsign,
                lat = e.lat, lon = e.lon, hae = e.hae }
    if type(ev) == 'table' then
        r.role = ev.group_role or LI.attr(d, '__group', 'role')
        r.client = ev.takv or ev.group_role ~= nil or d:find('<__group', 1, true) ~= nil or d:find('<takv', 1, true) ~= nil
        r.course, r.speed = ev.course, ev.speed
    else
        r.role = LI.attr(d, '__group', 'role')
        r.client = d:find('<__group', 1, true) ~= nil or d:find('<takv', 1, true) ~= nil
    end
    if r.course == nil then r.course = LI.attr(d, 'track', 'course') end
    if r.speed == nil then r.speed = LI.attr(d, 'track', 'speed') end
    r.course, r.speed = LI.fnum(r.course), LI.fnum(r.speed)     -- finite or nil
    -- unknown CoT values
    if r.hae and r.hae > 9e6 then r.hae = 0 end
    if r.speed and r.speed < 0 then r.speed = 0 end
    if r.course and r.course < 0 then r.course = 0 end
    return r
end

local Tracker = {}
Tracker.__index = Tracker

function M.new(opts)
    return setmetatable({ o = M.config(opts), clients = {}, n = 0, log = (opts and opts.log) or function() end }, Tracker)
end

-- Why a CoT event is not a JTAC PPLI source, or nil when it is.
function Tracker:reject(r)
    local o = self.o
    if not r or r.uid == '' or not r.lat or not r.lon then return 'no position' end
    if r.uid:sub(1, 4) == 'DCS-' then return 'own output' end
    if not r.type:match('^a%-f%-G') then return 'not friendly ground' end
    if o.source ~= 'friendly_ground' and not r.client then return 'not a TAK client' end
    if o.roles and not inList(o.roles, r.role) then return 'role ' .. tostring(r.role) end
    if o.callsigns and not inList(o.callsigns, r.callsign) then return 'callsign ' .. tostring(r.callsign) end
    return nil
end

-- A CoT event. Returns the client record when it was taken.
function Tracker:cot(ev, now)
    local r = M.read(ev)
    if self:reject(r) then return nil end
    -- the hook's map placement, for tablets on the Arma map
    if self.map then
        r.lat, r.lon = self.map(r.lat, r.lon)
        if not r.lat or not r.lon then return nil end
    end
    local c = self.clients[r.uid]
    if not c then
        if self.n >= self.o.max_clients then return nil end
        local tn = self.o.tns and self.o.tns[r.callsign] or M.tn_for(r.uid, self.o.tn_base)
        c = { uid = r.uid, tn = tn, next = now, first = true }
        self.clients[r.uid] = c
        self.n = self.n + 1
        self.log(string.format('EPLRS: %s (%s, role %s) -> TN %s', r.callsign, r.uid, tostring(r.role), tn))
    end
    c.callsign, c.lat, c.lon, c.hae = r.callsign, r.lat, r.lon, r.hae or 0
    if r.course then c.course = r.course end
    if r.speed then c.speed = r.speed end
    c.seen = now
    return c
end

-- Drops stale clients; returns the ones gone (for the proxy to remove).
function Tracker:expire(now)
    local gone = {}
    for uid, c in pairs(self.clients) do
        if now - c.seen > self.o.stale_s then
            self.clients[uid] = nil
            self.n = self.n - 1
            gone[#gone + 1] = c
            self.log('EPLRS: ' .. tostring(c.callsign) .. ' (TN ' .. c.tn .. ') stale, dropped')
        end
    end
    return gone
end

-- K05.01 texts due now: { { client, text }, ... }
function Tracker:due(now)
    local out = {}
    for _, c in pairs(self.clients) do
        if now >= c.next then
            c.next = now + self.o.interval
            out[#out + 1] = { client = c,
                text = M.k0501(c.tn, c.lat, c.lon, GEOID.hae_to_msl(c.hae, c.lat, c.lon), c.course, c.speed, self.o.platform) }
        end
    end
    table.sort(out, function(a, b) return a.client.tn < b.client.tn end)
    return out
end

function Tracker:list()
    local l = {}
    for _, c in pairs(self.clients) do l[#l + 1] = c end
    table.sort(l, function(a, b) return a.tn < b.tn end)
    return l
end

return M
