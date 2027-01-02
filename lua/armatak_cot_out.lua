-- DCS Data Gateway: CoT output of the player's own jet (PPLI) and SPI.
--
-- Plain CoT XML, which ATAK / WinTAK / TAK Server accept on the SA multicast
-- (239.2.3.1:6969) next to TAK-protocol traffic. Input is the own-ship table
-- the hook samples once a second:
--   pos = { unit, callsign, lat, lon, alt_m (MSL; sent as HAE in the CoT point), heading_deg, course_deg,
--           true_course_deg (or nil), speed_mps, time }      spi = nil | { lat, lon, alt_m }
local M = {}
local okG, GEOID = pcall(require, 'armatak_geoid')   -- EGM96: HAE <-> MSL
if not okG then GEOID = { hae_to_msl = function(h) return h end, msl_to_hae = function(m) return m end } end

local function esc(s)
    return (tostring(s or ''):gsub('&', '&amp;'):gsub('"', '&quot;'):gsub('<', '&lt;'):gsub('>', '&gt;'))
end

-- CoT time stamp for epoch seconds (UTC), millisecond precision.
function M.iso(t)
    local s = math.floor(t)
    return os.date('!%Y-%m-%dT%H:%M:%S', s) .. string.format('.%03dZ', math.floor((t - s) * 1000 + 0.5) % 1000)
end

-- Stable CoT UID for a DCS unit name.
function M.uid(unit)
    return 'DCS-' .. tostring(unit or 'UNKNOWN'):gsub('[^%w%-_%.]', '_')
end

-- DCS's Heading, and a course worked out from its velocity x/z, are from the
-- map's north (grid north), up to several degrees off true north and changing
-- with place. map_north = { lat, lon, lat, lon }: two points 1 km apart along
-- map north at the jet. -> map north's bearing from true north in degrees, or
-- nil when it cannot be worked out.
function M.map_angle(map_north)
    if type(map_north) ~= 'table' then return nil end
    local la1, lo1 = tonumber(map_north[1]), tonumber(map_north[2])
    local la2, lo2 = tonumber(map_north[3]), tonumber(map_north[4])
    if not (la1 and lo1 and la2 and lo2) then return nil end
    la1, la2 = math.rad(la1), math.rad(la2)
    local dlo = math.rad(lo2 - lo1)
    return math.deg(math.atan2(math.sin(dlo) * math.cos(la2),
        math.cos(la1) * math.sin(la2) - math.sin(la1) * math.cos(la2) * math.cos(dlo)))
end

-- DCS world x, z (metres) -> lat, lon. DCS's own Export.lua names the function
-- LoLoCoordinatesToGeoCoordinates and ED's API page LoCoordinatesToGeoCoordinates,
-- so both are tried, then the terrain module (GameGUI state). E: the Export
-- table, or nil. -> fn(x, z) giving lat, lon, or nothing when none of them can.
function M.geo_converter(E)
    local tries = {}
    for _, name in ipairs({ 'LoLoCoordinatesToGeoCoordinates', 'LoCoordinatesToGeoCoordinates' }) do
        local f = E and E[name]
        if f then tries[#tries + 1] = function(x, z) local g = f(x, z); return g.latitude, g.longitude end end
    end
    local okT, T = pcall(require, 'terrain')
    if okT and type(T) == 'table' and T.convertMetersToLatLon then tries[#tries + 1] = T.convertMetersToLatLon end
    return function(x, z)
        for _, f in ipairs(tries) do
            local ok, lat, lon = pcall(f, x, z)
            if ok and tonumber(lat) and tonumber(lon) then return lat, lon end
        end
    end
end

-- A direction from map north, from true north instead; nil when not known.
function M.true_deg(deg, map_north)
    local angle = M.map_angle(map_north)
    if not deg or not angle then return nil end
    return (deg + angle) % 360
end

-- What a DCS unit type is on the map: the CoT type after 'a-f-A-M' (MIL-STD-2525
-- letters: F fixed wing, H helicopter; then A attack, F fighter, C cargo,
-- T trainer, U utility, R reconnaissance), and the name people know it by.
local AIRFRAMES = {
    ['A-10A'] = { '-F-A', 'A-10A' }, ['A-10C'] = { '-F-A', 'A-10C' }, ['A-10C_2'] = { '-F-A', 'A-10C II' },
    ['AV8BNA'] = { '-F-A', 'AV-8B' }, ['AJS37'] = { '-F-A', 'AJS 37' }, ['Su-25'] = { '-F-A', 'Su-25' },
    ['Su-25T'] = { '-F-A', 'Su-25T' }, ['MosquitoFBMkVI'] = { '-F-A', 'Mosquito FB VI' },
    ['F-16C_50'] = { '-F-F', 'F-16C' }, ['FA-18C_hornet'] = { '-F-F', 'F/A-18C' }, ['F-15C'] = { '-F-F', 'F-15C' },
    ['F-15ESE'] = { '-F-F', 'F-15E' }, ['F-14B'] = { '-F-F', 'F-14B' }, ['F-14A-135-GR'] = { '-F-F', 'F-14A' },
    ['F-14A-135-GR-Early'] = { '-F-F', 'F-14A' }, ['F-4E-45MC'] = { '-F-F', 'F-4E' }, ['F-5E-3'] = { '-F-F', 'F-5E' },
    ['F-86F Sabre'] = { '-F-F', 'F-86F' }, ['M-2000C'] = { '-F-F', 'Mirage 2000C' },
    ['Mirage-F1CE'] = { '-F-F', 'Mirage F1CE' }, ['Mirage-F1EE'] = { '-F-F', 'Mirage F1EE' },
    ['JF-17'] = { '-F-F', 'JF-17' }, ['J-11A'] = { '-F-F', 'J-11A' }, ['Su-27'] = { '-F-F', 'Su-27' },
    ['Su-33'] = { '-F-F', 'Su-33' }, ['MiG-15bis'] = { '-F-F', 'MiG-15bis' }, ['MiG-19P'] = { '-F-F', 'MiG-19P' },
    ['MiG-21Bis'] = { '-F-F', 'MiG-21bis' }, ['MiG-29A'] = { '-F-F', 'MiG-29A' }, ['MiG-29S'] = { '-F-F', 'MiG-29S' },
    ['L-39C'] = { '-F-T', 'L-39C' }, ['L-39ZA'] = { '-F-T', 'L-39ZA' }, ['C-101CC'] = { '-F-T', 'C-101CC' },
    ['C-101EB'] = { '-F-T', 'C-101EB' }, ['MB-339A'] = { '-F-T', 'MB-339A' },
    ['AH-64D_BLK_II'] = { '-H-A', 'AH-64D' }, ['Ka-50'] = { '-H-A', 'Ka-50' }, ['Ka-50_3'] = { '-H-A', 'Ka-50 III' },
    ['Mi-24P'] = { '-H-A', 'Mi-24P' }, ['SA342L'] = { '-H-A', 'SA342L' }, ['SA342M'] = { '-H-A', 'SA342M' },
    ['SA342Mistral'] = { '-H-A', 'SA342 Mistral' }, ['SA342Minigun'] = { '-H-A', 'SA342 Minigun' },
    ['OH58D'] = { '-H-R', 'OH-58D' }, ['UH-1H'] = { '-H-U', 'UH-1H' }, ['Mi-8MT'] = { '-H-U', 'Mi-8MTV2' },
    ['CH-47Fbl1'] = { '-H-C', 'CH-47F' },
}
-- The example config used to set this for every aircraft, and the installer
-- keeps an existing config, so it cannot mean "the pilot chose this".
local OLD_DEFAULT_TYPE = 'a-f-A-M-F-A'

-- CoT type and airframe name of a DCS unit type. An aircraft not in the table
-- (a mod, a new module) is a military aircraft under its DCS name.
-- cfgType: cot_output.type, used when it was set by hand.
function M.airframe(unitType, cfgType)
    local known = AIRFRAMES[unitType or '']
    local typ = 'a-f-A-M' .. (known and known[1] or '')
    if cfgType and cfgType ~= '' and cfgType ~= OLD_DEFAULT_TYPE then typ = cfgType end
    return typ, known and known[2] or (unitType and unitType ~= '' and unitType) or 'aircraft'
end

local function event(uid, typ, how, now, stale_s, lat, lon, hae, detail)
    return string.format('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        .. '<event version="2.0" uid="%s" type="%s" how="%s" time="%s" start="%s" stale="%s">'
        .. '<point lat="%.7f" lon="%.7f" hae="%.1f" ce="10.0" le="10.0"/><detail>%s</detail></event>',
        esc(uid), esc(typ), esc(how), M.iso(now), M.iso(now), M.iso(now + stale_s), lat, lon, hae, detail)
end

-- opts: type and aircraft (from M.airframe), stale_s (default 10), remarks,
-- extra (raw detail XML appended, e.g. the TGP video's <__video>/<sensor>).
function M.ppli(pos, now, opts)
    opts = opts or {}
    if type(pos) ~= 'table' or not pos.lat or not pos.lon then return nil end
    local cs = pos.callsign or pos.unit or 'DCS'
    local aircraft = opts.aircraft or 'aircraft'
    local detail = string.format('<contact callsign="%s"/><__group name="Cyan" role="Team Member"/>'
        .. '<track course="%.1f" speed="%.1f"/><precisionlocation geopointsrc="DCS" altsrc="DCS"/>'
        .. '<takv platform="DCS World" device="%s" os="Windows" version="armatak-sadl"/>'
        .. '<remarks>%s</remarks>%s',
        esc(cs), (pos.true_course_deg or pos.course_deg or pos.heading_deg or 0) % 360, math.max(pos.speed_mps or 0, 0),
        esc(aircraft), esc(opts.remarks or ('DCS ' .. aircraft .. ' ' .. tostring(pos.unit or ''))),
        opts.extra or '')
    return event(M.uid(pos.unit), opts.type or 'a-f-A-M', 'm-g', now, opts.stale_s or 10,
        pos.lat, pos.lon, GEOID.msl_to_hae(pos.alt_m or 0, pos.lat, pos.lon), detail)
end

-- SPI point linked to the jet, while it is transmitting one.
function M.spi(pos, spi, now, opts)
    opts = opts or {}
    if type(spi) ~= 'table' or not spi.lat or not spi.lon then return nil end
    local parent = M.uid(pos and pos.unit)
    local cs = (pos and (pos.callsign or pos.unit) or 'DCS') .. ' SPI'
    local detail = string.format('<contact callsign="%s"/>'
        .. '<link uid="%s" type="%s" relation="p-p"/><precisionlocation geopointsrc="DCS" altsrc="DCS"/>'
        .. '<remarks>SPI from DCS SADL</remarks>',
        esc(cs), esc(parent), esc(opts.type or 'a-f-A-M'))
    return event(parent .. '.SPI', 'b-m-p-s-p-i', 'm-g', now, opts.stale_s or 10,
        spi.lat, spi.lon, GEOID.msl_to_hae(spi.alt_m or 0, spi.lat, spi.lon), detail)
end

-- One-to-one GeoChat (b-t-f) from the jet to a TAK contact, e.g. the JTAC's
-- WILCO / CANTCO. o = { from_uid, from_callsign, to_uid, to_callsign, text,
-- from_type, lat, lon, stale_s }. ATAK shows it in the chat with the jet's contact.
function M.geochat(o, now)
    if type(o) ~= 'table' or not o.to_uid or o.to_uid == '' or not o.from_uid then return nil end
    local mid = string.format('%s-%.0f', o.from_uid, math.floor(now * 1000))   -- not %d: 32-bit on Windows
    local uid = string.format('GeoChat.%s.%s.%s', o.from_uid, o.to_uid, mid)
    local to_cs = o.to_callsign ~= nil and o.to_callsign ~= '' and o.to_callsign or o.to_uid
    local detail = string.format(
        '<__chat parent="RootContactGroup" groupOwner="false" messageId="%s" chatroom="%s" id="%s" senderCallsign="%s">'
        .. '<chatgrp uid0="%s" uid1="%s" id="%s"/></__chat>'
        .. '<link uid="%s" type="%s" relation="p-p"/>'
        .. '<remarks source="BAO.F.ARMATAK-SADL.%s" to="%s" time="%s">%s</remarks>',
        esc(mid), esc(to_cs), esc(o.to_uid), esc(o.from_callsign),
        esc(o.from_uid), esc(o.to_uid), esc(o.to_uid),
        esc(o.from_uid), esc(o.from_type or 'a-f-A-M'), esc(o.from_uid), esc(o.to_uid), M.iso(now), esc(o.text))
    return event(uid, 'b-t-f', 'h-g-i-g-o', now, o.stale_s or 3600, o.lat or 0, o.lon or 0, 0, detail)
end

return M
