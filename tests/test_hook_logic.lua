-- Drives lua\armatak_sadl_hook.lua with mocked DCS, lfs, log and native
-- module, checking filtering, injection order, replies and WILCO handling.
-- usage: lua_host.exe tests\test_hook_logic.lua <repo-dir>
local root = arg[1] or '.'
package.path = root .. '\\lua\\?.lua;' .. package.path
local F = require('armatak_sadl_format')

local passed, failed = 0, 0
local function check(name, cond, detail)
    if cond then passed = passed + 1
    else failed = failed + 1; print('FAIL ' .. name .. (detail and (': ' .. tostring(detail)) or '')) end
end

-- ---------------------------------------------------------------- mocks
local clock, unitName, unitCallsign, unitType = 0, 'Hog 1-1', nil, 'A-10C_2'
local callbacks
DCS = {
    getRealTime = function() return clock end,
    getPlayerUnit = function() return '16777472' end,
    getUnitProperty = function(id, p) if p == 4 then return unitCallsign end return unitName end,
    UNIT_NAME = 3, UNIT_CALLSIGN = 4,
    getUnitType = function() return unitType end,
    setUserCallbacks = function(t) callbacks = t end,
}
package.preload['lfs'] = function()
    return { writedir = function() return root .. '\\tests\\fake_writedir\\' end,
             -- DCS's own folder: none here, so the AH-64D's point table is not readable
             currentdir = function() return root .. '\\tests\\no_dcs_here' end }
end
package.preload['log'] = function() return { INFO = 1, ERROR = 2, write = function() end } end

local native = {
    queue = {}, sent = {}, injected = {}, events = {}, out = {}, listens = {}, listenFail = {},
    listenOpen = {}, from = {},
    sadlOk = true, wilcoAvail = false, hookOk = true, started = nil, logs = {},
}
package.preload['armatak_sadl'] = function()
    return {
        open_log = function() return true end,
        log = function(s) if s:find('map north', 1, true) then native.northSaid = (native.northSaid or 0) + 1 end; native.lastlog = s; native.logs[#native.logs + 1] = s end,
        version = function() return 'mock' end,
        start = function(h, p) native.started = h .. ':' .. p; return true end,
        poll = function() local q = native.queue; native.queue = {}; return q end,
        send = function(h, p, d) native.sent[#native.sent + 1] = { host = h, port = p, msg = F.json_decode(d) }; return true end,
        find_sadl = function() if native.sadlOk then return true end return nil, 'no cockpit context' end,
        state = function() return { joined = true, own_tn = '0101', wilco_available = native.wilcoAvail } end,
        inject = function(raw) native.injected[#native.injected + 1] = raw; return true end,
        hook_wilco = function() if native.hookOk then return true end return nil, 'refused' end,
        wilco_events = function() local e = native.events; native.events = {}; return e end,
        listen = function(name) native.listens[#native.listens + 1] = name; local f = native.listenFail[name]; if f then return nil, f end; native.listenOpen[name] = true; return true, 'mock' end, unlisten = function() end,
        send_to = function(h, p, d) native.out[#native.out + 1] = { host = h, port = p, data = d }; return 1 end,
        takproto_decode = function() return nil, 'mock' end,
        send_from = function(name, h, p, d) if not native.listenOpen[name] then return nil, 'no listener' end; native.from[#native.from + 1] = { name = name, host = h, port = p, data = d }; return true end,
        release = function() native.released = true end,
        spi = function() if native.spiRaw then return native.spiRaw end return nil, 'no SPI (mock)' end,
        -- the AH-64D's IDM: there only while a test sets native.idm
        idm_state = function() return native.idm and { own = '7' } or nil end,
        idm_inject = function(raw) native.idm_sent[#native.idm_sent + 1] = raw; return true end,
        idm_reset = function() end,
    }
end

-- A fake add-on through the add-on interface (cfg.addons default
-- 'armatak_links_addon'): one input 'fake', datagrams are 'lat,lon,id'.
local addon = { calls = {}, api = nil }
package.preload['armatak_links_addon'] = function()
    return {
        name = 'fake', inputs = { 'fake' },
        init = function(api)
            addon.api = api
            api.cfg.input_modes.fake = true
            api.cfg.fake_input = { host = '0.0.0.0', port = 5555 }
            return true
        end,
        on_start = function() addon.calls[#addon.calls + 1] = 'start' end,
        on_stop = function() addon.calls[#addon.calls + 1] = 'stop' end,
        on_datagram = function(d, now)
            local lat, lon, id = d.data:match('^([^,]+),([^,]+),(.+)$')
            lat, lon = tonumber(lat), tonumber(lon)
            local req = addon.api.translator.envelope(id, d.from, now, 'fake', nil,
                { uid = id, callsign = 'FAKE', sender = 'FAKE', lat = string.format('%.6f', lat), lon = string.format('%.6f', lon),
                  hae = '0', description = 'FAKE TGT', remarks = '' })
            addon.held = addon.api.link():hold(req, lat, lon, 1, 'fake')
        end,
        on_output = function(pos)
            addon.outputs = (addon.outputs or 0) + 1
            addon.lastPos = pos
            addon.sendOk, addon.sendErr = addon.api.send_from('fake', 5555, '10.0.0.9', 5555, 'X')
        end,
    }
end

dofile(root .. '\\lua\\armatak_sadl_hook.lua')
check('addon loaded', native.logs and (function() for _, l in ipairs(native.logs) do if l:find('addon fake loaded (inputs: fake)', 1, true) then return true end end end)(),
    table.concat(native.logs, ' | '))
check('callbacks registered', callbacks and callbacks.onSimulationFrame ~= nil)

local function frame(dt) clock = clock + (dt or 0.25); callbacks.onSimulationFrame() end
local function cas(unit, id, via)
    local r = unit and string.format('{"dcs_unit":"%s"}', unit) or 'null'
    return { from = '127.0.0.1:50555', data = string.format(
        '{"type":"cas_request","version":1,"id":"%s","via":"%s","recipient":%s,"nineline":{"lat":"42.1666667","lon":"42.5","hae":"100","heading":"90","distance":"9260","ip_name":"Hammer","description":"BTR","mark_type":"2","laser_code":"1688","egress_name":"Home","egress_heading":"270","sender":"JTAC-1"}}',
        id, via or 'direct', r) }
end

callbacks.onSimulationStart()
check('listener started', native.started == '127.0.0.1:17200', native.started)

-- 1. direct 9-line for the player's jet: J28.2 then J12.0, 'delivered'
native.queue = { cas('Hog 1-1', 'id-1') }
frame()
check('two injections', #native.injected == 2, #native.injected)
check('first is J28.2', native.injected[1] and native.injected[1]:sub(1, 6) == 'J28.2,')
check('second is J12.0', native.injected[2] and native.injected[2]:sub(1, 6) == 'J12.0,')
check('J12.0 addressed to own TN', native.injected[2] and native.injected[2]:match('^J12%.0,%d+,0101,') ~= nil, native.injected[2])
check('J28.2 has target', native.injected[1] and native.injected[1]:find('N42 10.000 E042 30.000', 1, true) ~= nil, native.injected[1])
local s1 = native.sent[1]
check('delivered reply', s1 and s1.msg.type == 'cas_status' and s1.msg.status == 'delivered' and s1.msg.id == 'id-1')
check('delivered says which height', s1 and s1.msg.elevation_source == 'sender' and s1.msg.elevation_ft == math.floor((100 - require('armatak_geoid').undulation(42.1666667, 42.5)) * 3.28083989501 + 0.5), s1 and F.json_encode(s1.msg))
check('reply to sender host, port 17201', s1 and s1.host == '127.0.0.1' and s1.port == 17201)

-- 2. pilot presses WILCO (hook event) -> cas_response WILCO for id-1
native.events = { 'WILCO' }
frame(2.0)
local s2 = native.sent[2]
check('wilco reply', s2 and s2.msg.type == 'cas_response' and s2.msg.response == 'WILCO' and s2.msg.id == 'id-1', s2 and F.json_encode(s2.msg))
check('wilco reply timing', s2 and s2.msg.seconds and s2.msg.seconds > 0)

-- 3. 9-line for another jet is ignored (multiplayer: each client filters)
native.queue = { cas('Hog 1-2', 'id-2') }
frame()
check('other unit ignored', #native.injected == 2 and #native.sent == 2)

-- 4. broadcast ignored by default
native.queue = { cas(nil, 'id-3', 'broadcast') }
frame()
check('broadcast ignored', #native.injected == 2)

-- 5. garbage and other types do not break the loop
native.queue = { { from = '1.2.3.4:1', data = 'not json' }, { from = '1.2.3.4:1', data = '{"type":"track"}' }, cas('Hog 1-1', 'id-4') }
frame()
check('survives garbage', #native.injected == 4)
native.events = { 'CANTCO' }
frame()
check('cantco reply', native.sent[#native.sent].msg.response == 'CANTCO' and native.sent[#native.sent].msg.id == 'id-4')

-- 6. no SADL (not in an A-10C): rejected with reason, nothing injected
callbacks.onSimulationStop()
check('released on stop', native.released == true)
callbacks.onSimulationStart()
native.sadlOk = false
native.queue = { cas('Hog 1-1', 'id-5') }
frame(3)
local last = native.sent[#native.sent].msg
check('rejected without SADL', last.status == 'rejected' and last.id == 'id-5', F.json_encode(last))
check('nothing injected without SADL', #native.injected == 4)

-- 7. fallback without the hook: available -> cleared => ACKNOWLEDGED
callbacks.onSimulationStop(); callbacks.onSimulationStart()
native.sadlOk, native.hookOk = true, false
native.queue = { cas('Hog 1-1', 'id-6') }
frame(3)
native.wilcoAvail = true; frame()
native.wilcoAvail = false; frame()
last = native.sent[#native.sent].msg
check('fallback acknowledged', last.type == 'cas_response' and last.response == 'ACKNOWLEDGED' and last.id == 'id-6', F.json_encode(last))

-- 8. datalink input: a plain-XML CoT 9-line on the 'cot' listener goes into
--    the player's own jet with no reply on the network
native.hookOk = true
local nInj, nSent = #native.injected, #native.sent
native.queue = { { from = '192.168.1.156:6969', via = 'cot', data =
    '<event version="2.0" uid="tgt-9" type="a-h-G" how="h-g-i-g-o"><point lat="41.6666667" lon="45.0" hae="515" ce="9" le="9"/>' ..
    '<detail><contact callsign="TGT.9"/><nineline cas_toc="1" cas_moc="BOT" line_1="HAMMER" line_2="112.8" line_3="5.0" ' ..
    'line_5_description="Artillery" line_7="12" line_9="Back to IP" line_9_heading="293.0"/><creator uid="ANDROID-GEKKO" callsign="GEKKO"/></detail></event>' } }
frame()
check('cot 9-line injected', #native.injected == nInj + 2, #native.injected - nInj)
check('cot 9-line text', native.injected[nInj + 1] and native.injected[nInj + 1]:find('1: IP:HAMMER//2: HDG:113//3: DIST:5.0//', 1, true) ~= nil,
    native.injected[nInj + 1])
check('no network reply for link input', #native.sent == nSent)
-- the pilot's WILCO goes back to the CoT sender as a direct GeoChat from the jet
native.out = {}
native.events = { 'WILCO' }
frame(2.0)
local chat = native.out[#native.out]
check('wilco chat goes to the sa group', chat and chat.host == '239.2.3.1' and chat.port == 6969, chat and chat.host)
check('wilco chat is a direct b-t-f to the sender', chat and chat.data:find('type="b-t-f"', 1, true)
    and chat.data:find('<chatgrp uid0="DCS-Hog_1-1" uid1="ANDROID-GEKKO" id="ANDROID-GEKKO"/>', 1, true)
    and chat.data:find('chatroom="GEKKO"', 1, true), chat and chat.data)
check('wilco chat text', chat and chat.data:find('WILCO after', 1, true) ~= nil, chat and chat.data)
check('still no udp reply for link input', #native.sent == nSent)
-- the same event repeated straight away is not injected again
native.queue = { native.queue[1] or { from = '192.168.1.156:6969', via = 'cot', data = '' } }
frame()
check('unknown link datagram harmless', #native.injected == nInj + 2)

-- 8b. addressing: in multiplayer a 9-line sent to everyone is not injected;
--     one whose <marti><dest> names this jet (uid DCS-<unit> or callsign) is,
--     one naming another aircraft never is
local function logHas8(pat) for _, l in ipairs(native.logs) do if l:find(pat, 1, true) then return l end end end
local function cot9(uid, lat, marti)
    return { from = '192.168.1.156:6969', via = 'cot', data =
        '<event version="2.0" uid="' .. uid .. '" type="a-h-G" how="h-g-i-g-o"><point lat="' .. lat .. '" lon="45.0" hae="515" ce="9" le="9"/>' ..
        '<detail><contact callsign="' .. uid .. '"/><nineline line_1="HAMMER" line_2="112.8" line_3="5.0" line_5_description="Artillery" line_7="12"/>' ..
        (marti or '') .. '<creator callsign="GEKKO"/></detail></event>' }
end
DCS.isMultiplayer = function() return true end
nInj = #native.injected
native.queue = { cot9('tgt-mp-all', '41.61') }; frame()
check('MP: unaddressed cot 9-line not injected', #native.injected == nInj and logHas8('tgt-mp-all not injected: sent to all') ~= nil, #native.injected - nInj)
native.queue = { cot9('tgt-mp-other', '41.62', '<marti><dest callsign="Hog 1-2"/></marti>') }; frame()
check('MP: cot 9-line for another jet not injected', #native.injected == nInj and logHas8('tgt-mp-other not injected: addressed to another') ~= nil)
native.queue = { cot9('tgt-mp-cs', '41.63', '<marti><dest callsign="HOG 1-1"/></marti>') }; frame()
check('MP: cot 9-line to this callsign injected', #native.injected == nInj + 2, #native.injected - nInj)
native.queue = { cot9('tgt-mp-uid', '41.64', '<marti><dest uid="DCS-Hog_1-1"/></marti>') }; frame()
check('MP: cot 9-line to this CoT uid injected', #native.injected == nInj + 4, #native.injected - nInj)
DCS.isMultiplayer = nil

-- 9. own-jet PPLI out as CoT, about once a second; nothing when not in a jet
native.out = {}
Export = nil
frame(1.1); frame(1.1)
check('no ppli without own data', #native.out == 0, #native.out)
Export = {
    LoGetSelfData = function() return { LatLongAlt = { Lat = 41.62902, Long = 45.0273, Alt = 6000 },
        Heading = math.rad(306), UnitName = 'Hog 1-1' } end,
    LoGetVectorVelocity = function() return { x = 100, y = 0, z = -100 } end,   -- north-west
}
frame(1.1)
local o = native.out[#native.out]
check('ppli sent to SA multicast', o and o.host == '239.2.3.1' and o.port == 6969, o and o.host)
check('ppli content', o and o.data:find('uid="DCS-Hog_1-1"', 1, true) and o.data:find('type="a-f-A-M-F-A"', 1, true)
    and o.data:find('lat="41.6290200"', 1, true) and o.data:find(string.format('hae="%.1f"', 6000 + require('armatak_geoid').undulation(41.62902, 45.0273)), 1, true), o and o.data)  -- CoT hae = MSL + EGM96 N
unitType = 'AH-64D_BLK_II'; frame(1.1)
local heli = native.out[#native.out].data
check('ppli says what the jet is', heli:find('type="a-f-A-M-H-A"', 1, true) and heli:find('device="AH-64D"', 1, true), heli)
unitType = 'A-10C_2'; frame(1.1)
o = native.out[#native.out]
check('ppli track course/speed', o and o.data:find('course="315.0" speed="141.4"', 1, true) ~= nil, o and o.data)
local before = #native.out
frame(0.25)
check('ppli rate limited', #native.out == before)
frame(1.1)
check('ppli every interval', #native.out == before + 1)
-- identity: uid from the mission unit name, callsign from LoGetSelfData's
-- UnitName (the pilot callsign; live it was "New callsign" for unit "Player")
local realSelf = Export.LoGetSelfData
Export.LoGetSelfData = function() local s = realSelf(); s.UnitName = 'New callsign'; return s end
local p2 = ARMATAK_OWNSHIP()
check('"New callsign" not used', p2 and p2.unit == 'Hog 1-1' and p2.callsign == 'Hog 1-1', p2 and (p2.unit .. '/' .. p2.callsign))
-- the mission callsign (DCS.UNIT_CALLSIGN) wins over the unit and player names
unitName, unitCallsign = 'Player', 'Hog11'
p2 = ARMATAK_OWNSHIP()
check('callsign from the mission', p2 and p2.unit == 'Player' and p2.callsign == 'Hog 1-1', p2 and (p2.unit .. '/' .. p2.callsign))
local logged = false
for _, l in ipairs(native.logs) do if l == 'own-ship callsign: Hog 1-1 (unit Player)' then logged = true end end
check('callsign logged', logged)
unitName, unitCallsign = 'Hog 1-1', nil
check('callsign format', ARMATAK_FORMAT_CALLSIGN('Enfield12') == 'Enfield 1-2' and ARMATAK_FORMAT_CALLSIGN('Hog 1-1') == 'Hog 1-1'
    and ARMATAK_FORMAT_CALLSIGN('Pontiac 21') == 'Pontiac 2-1' and ARMATAK_FORMAT_CALLSIGN('101') == '101'
    and ARMATAK_FORMAT_CALLSIGN('') == nil, ARMATAK_FORMAT_CALLSIGN('Enfield12'))
Export.LoGetSelfData = realSelf
local pos = ARMATAK_OWNSHIP()
check('ownship table', pos and pos.unit == 'Hog 1-1' and math.abs(pos.heading_deg - 306) < 1e-6
    and math.abs(pos.course_deg - 315) < 1e-6 and math.abs(pos.speed_mps - 141.42) < 0.01)
Export = nil
-- 9. SPI: nothing while not transmitting; 'spi' when the SADL broadcasts it,
--    again when it moves; one 'spi_stop' when the broadcast ends
_G.Export = { LoCoordinatesToGeoCoordinates = function(x, z) return { latitude = 42 + x * 1e-5, longitude = 42 + z * 1e-5 } end }
local function spiSent()
    local out = {}
    for _, m in ipairs(native.sent) do if m.msg.type == 'spi' or m.msg.type == 'spi_stop' then out[#out + 1] = m end end
    return out
end
native.spiRaw = { x = 1000, y = 300, z = 0, source_device = 11, broadcast_set = true, broadcast_on = false }
frame(1.1)
check('no spi while not broadcasting', #spiSent() == 0, #spiSent())
native.spiRaw.broadcast_on = true
frame(1.1)
local sp = spiSent()
check('spi sent on broadcast', #sp == 1 and sp[1].msg.source == 'TGP' and math.abs(sp[1].msg.lat - 42.01) < 1e-9, sp[1] and F.json_encode(sp[1].msg))
check('spi to reply port', sp[1] and sp[1].port == 17201 and sp[1].host == '127.0.0.1')
check('spi names unit and TN', sp[1] and sp[1].msg.dcs_unit == 'Hog 1-1' and sp[1].msg.own_tn == '0101')
check('gateway spi() snapshot', ARMATAK_SADL_GATEWAY.spi() and ARMATAK_SADL_GATEWAY.spi().source == 'TGP')
frame(1.1)
check('unchanged spi not resent within refresh', #spiSent() == 1, #spiSent())
native.spiRaw = { x = 1500, y = 300, z = 0, source_device = 11, broadcast_set = true, broadcast_on = true }
frame(1.1)
check('moved spi resent', #spiSent() == 2, #spiSent())
native.spiRaw.broadcast_on = false
frame(1.1)
sp = spiSent()
check('spi_stop sent', #sp == 3 and sp[3].msg.type == 'spi_stop', sp[3] and F.json_encode(sp[3].msg))
frame(1.1)
check('spi_stop once', #spiSent() == 3)
-- a native error in the SPI read must not break the rest of the frame
local realSpi = package.loaded['armatak_sadl'].spi
package.loaded['armatak_sadl'].spi = function() error('boom') end
native.queue = { cas('Hog 1-1', 'id-9') }
local nInj2 = #native.injected
frame(1.1)
check('9-line still injected when spi read fails', #native.injected == nInj2 + 2)
package.loaded['armatak_sadl'].spi = realSpi

-- 10. the transmitting SPI also goes out as CoT next to the PPLI; not when
--     the broadcast is off
_G.Export.LoGetSelfData = function() return { LatLongAlt = { Lat = 41.62902, Long = 45.0273, Alt = 6000 },
    Heading = math.rad(306), UnitName = 'Hog 1-1' } end
_G.Export.LoGetVectorVelocity = function() return { x = 100, y = 0, z = -100 } end
native.spiRaw = { x = 1000, y = 300, z = 0, source_device = 11, broadcast_set = true, broadcast_on = true }
native.out = {}
frame(1.1); frame(1.1)
local function cotOf(kind)
    local n, last = 0, nil
    for _, o2 in ipairs(native.out) do if o2.data:find('type="' .. kind .. '"', 1, true) then n = n + 1; last = o2 end end
    return n, last
end
local nSpi, lastSpiOut = cotOf('b-m-p-s-p-i')
check('cot spi sent while transmitting', nSpi >= 1 and lastSpiOut.data:find('lat="42.0100000"', 1, true) ~= nil
    and lastSpiOut.data:find('uid="DCS-Hog_1-1"', 1, true) ~= nil, lastSpiOut and lastSpiOut.data)
check('cot ppli still sent', (cotOf('a-f-A-M-F-A')) >= 1)
native.spiRaw.broadcast_on = false
frame(1.1); native.out = {}; frame(1.1); frame(1.1)
check('no cot spi when not transmitting', (cotOf('b-m-p-s-p-i')) == 0 and (cotOf('a-f-A-M-F-A')) >= 1)
_G.Export = nil

-- 11. an input that cannot bind (WinTAK holds 6969: error 10013) is retried
--     every few seconds and opens once the port is free
callbacks.onSimulationStop()
native.listenFail = { cot = 'bind failed (10013)' }
native.listens = {}
callbacks.onSimulationStart()
local function count(name) local n = 0; for _, l in ipairs(native.listens) do if l == name then n = n + 1 end end; return n end
check('inputs opened at start', count('cot') == 1 and count('fake') == 1, table.concat(native.listens, ','))
frame(1); frame(1)
check('no retry before 5 s', count('cot') == 1, count('cot'))
frame(4)
check('cot retried', count('cot') == 2 and count('fake') == 1, count('cot'))
native.listenFail = {}
frame(5.1)
check('cot open after retry', count('cot') == 3, count('cot'))
frame(5.1); frame(5.1)
check('no retries once open', count('cot') == 3, count('cot'))


-- 12. a 10013 bind failure says which program to suspect; the optional
--     unicast CoT input opens next to the multicast one
local function logHas(pat) for _, l in ipairs(native.logs) do if l:find(pat, 1, true) then return l end end end
callbacks.onSimulationStop()
native.listenFail = { cot = 'bind failed (10013)' }
native.listens, native.logs = {}, {}
callbacks.onSimulationStart()
check('bind hint logged', logHas('FAILED port 6969 bind failed (10013) - another program holds this port exclusively (WinTAK?)') ~= nil,
    table.concat(native.logs, ' | '))
check('cot_udp off by default', count('cot_udp') == 0)
check('inputs listed', logHas('inputs: cot=true fake=true') ~= nil, table.concat(native.logs, ' | '))

-- 13. CoT input diagnostics: own echo counted, undecodable shown, 9-lines
--     logged, periodic summary; silence noted once
callbacks.onSimulationStop()
native.listenFail = {}
native.logs = {}
callbacks.onSimulationStart()
local own = '<event uid="DCS-Hog_1-1" type="a-f-A-M-F-A"><point lat="1" lon="2" hae="0"/><detail><contact callsign="Hog 1-1"/></detail></event>'
local sa = '<event uid="ANDROID-x" type="a-f-G-U-C"><point lat="41.6" lon="45.0" hae="0"/><detail><contact callsign="GEKKO"/></detail></event>'
native.queue = { { from = '192.168.1.237:6969', via = 'cot', data = own },
                 { from = '192.168.1.156:6969', via = 'cot', data = sa },
                 { from = '192.168.1.156:6969', via = 'cot', data = '\191\1\191garbage' } }
frame(0.3)
check('sa event shown', logHas('cot from 192.168.1.156:6969 (xml, ') and logHas('uid=ANDROID-x callsign=GEKKO') ~= nil, table.concat(native.logs, ' | '))
check('bad takproto shown', logHas('cot from 192.168.1.156:6969: mock') ~= nil, table.concat(native.logs, ' | '))
check('own echo not shown', logHas('DCS-Hog_1-1 callsign') == nil)
local nInj3 = #native.injected
native.queue = { { from = '192.168.1.156:6969', via = 'cot', data =
    '<event uid="NL-77" type="a-h-G"><point lat="42.1" lon="42.5" hae="10"/>' ..
    '<detail><nineline cas_toc="1" line_1="HAMMER" line_2="90" line_3="5" line_5_description="BTR" line_7="12"/></detail></event>' } }
frame(0.3)
check('9-line logged', logHas('uid=NL-77 callsign= [9-line]') ~= nil, table.concat(native.logs, ' | '))
check('9-line injected', #native.injected == nInj3 + 2, #native.injected - nInj3)
native.queue = { { from = '192.168.1.156:6969', via = 'cot', data =
    '<event uid="NL-77" type="a-h-G"><point lat="42.1" lon="42.5" hae="10"/>' ..
    '<detail><nineline cas_toc="1" line_1="HAMMER" line_2="90" line_3="5" line_5_description="BTR" line_7="12"/></detail></event>' } }
frame(0.3)
check('repeat explained', logHas('cot 9-line NL-77 not injected (repeat within 30 s') ~= nil)
frame(60)
check('stats logged', logHas('input cot: 5 datagrams in 60 s (9-lines 2, own echo 1, undecodable 1), last from 192.168.1.156:6969') ~= nil,
    table.concat(native.logs, ' | '))
native.logs = {}
frame(60.1)
check('silence noted', logHas('input cot: nothing received in 60 s') ~= nil,
    table.concat(native.logs, ' | '))
native.logs = {}
frame(60.1)
check('silence noted once', logHas('nothing received') == nil, table.concat(native.logs, ' | '))

-- 14. cot_udp: a 9-line on the second CoT input is handled the same way
local nInj4 = #native.injected
native.queue = { { from = '192.168.1.156:40000', via = 'cot_udp', data =
    '<event uid="NL-78" type="a-h-G"><point lat="42.2" lon="42.5" hae="10"/>' ..
    '<detail><nineline cas_toc="1" line_1="HAMMER" line_2="90" line_3="5" line_5_description="BTR" line_7="12"/></detail></event>' } }
frame(0.3)
check('cot_udp 9-line injected', #native.injected == nInj4 + 2, #native.injected - nInj4)

-- 15. add-on interface: a held add-on request is injected after hold_s; a
--     CoT 9-line for the same target replaces it; outputs reach the add-on
check('addon started', addon.calls[#addon.calls] == 'start', table.concat(addon.calls, ','))
local nInj5 = #native.injected
native.logs = {}
native.queue = { { from = '10.0.0.9:5555', via = 'fake', data = '42.3,42.5,F-1' } }
frame(0.3)
check('addon request held', addon.held == true and #native.injected == nInj5, #native.injected - nInj5)
frame(2.5)
check('addon request injected after hold', #native.injected == nInj5 + 2, #native.injected - nInj5)
check('addon request logged with input name', logHas('link fake -> cas_request') ~= nil, table.concat(native.logs, ' | '))
local nInj6 = #native.injected
native.queue = { { from = '10.0.0.9:5555', via = 'fake', data = '42.4,42.5,F-2' } }
frame(0.3)
native.queue = { { from = '192.168.1.156:6969', via = 'cot', data =
    '<event uid="NL-79" type="a-h-G"><point lat="42.4" lon="42.5" hae="10"/>' ..
    '<detail><nineline cas_toc="1" line_1="HAMMER" line_2="90" line_3="5" line_5_description="BTR" line_7="12"/></detail></event>' } }
frame(0.3)
frame(3)
check('cot replaces held addon request', #native.injected == nInj6 + 2, #native.injected - nInj6)
native.queue = { { from = '10.0.0.9:5555', via = 'fake', data = '42.4,42.5,F-3' } }
frame(0.3)
check('addon request after cot is a duplicate', addon.held == false)
native.queue = { { from = '10.0.0.9:5555', via = 'nobody', data = 'x' } }
frame(0.3)
check('unknown input logged', logHas('datagram from unknown input nobody') ~= nil)
_G.Export = { LoGetSelfData = function() return { LatLongAlt = { Lat = 42, Long = 42, Alt = 1000 }, Heading = 0, UnitName = 'Hog 1-1' } end,
              LoGetVectorVelocity = function() return { x = 100, y = 0, z = 0 } end }
frame(1.1); frame(1.1)
check('addon on_output called', (addon.outputs or 0) >= 1 and addon.lastPos and addon.lastPos.lat == 42, addon.outputs)
check('addon send_from through its listener', addon.sendOk == true and native.from[#native.from].name == 'fake', tostring(addon.sendErr))
_G.Export = nil
callbacks.onSimulationStop()
check('addon stopped', addon.calls[#addon.calls] == 'stop')

-- 13. respawn / slot change: the SADL is re-found every tick; a new one drops
--     the pending 9-line (its WILCO would be the old jet's), no SADL stops injects
local realFind = package.loaded['armatak_sadl'].find_sadl
local finds, findChanged = 0, false
package.loaded['armatak_sadl'].find_sadl = function()
    finds = finds + 1
    if not native.sadlOk then return nil, 'no cockpit context' end
    return true, findChanged
end
native.sadlOk, native.hookOk = true, true
callbacks.onSimulationStart()
native.queue = { cas('Hog 1-1', 'id-r1') }
frame(1)
local nInj = #native.injected
local before = finds
frame(0.3); frame(0.3)
check('SADL re-found every tick', finds >= before + 2, finds - before)
findChanged = true; frame(0.3); findChanged = false
check('respawn logged', logHas('SADL changed') ~= nil)
native.events = { 'WILCO' }; frame(0.3)
check('old WILCO not credited after respawn', not (native.sent[#native.sent].msg.type == 'cas_response' and native.sent[#native.sent].msg.id == 'id-r1'),
    F.json_encode(native.sent[#native.sent].msg))
native.sadlOk = false; frame(0.3)
check('SADL gone logged', logHas('SADL gone') ~= nil)
native.queue = { cas('Hog 1-1', 'id-r2') }; frame(0.3)
check('no inject after the SADL is gone', #native.injected == nInj and native.sent[#native.sent].msg.status == 'rejected', #native.injected - nInj)
native.sadlOk = true
package.loaded['armatak_sadl'].find_sadl = realFind
callbacks.onSimulationStop()

-- 14. datagrams queued between missions are dropped at simulation start; a
--     stale cas_request is rejected; one bad message does not lose the batch
native.queue = { cas('Hog 1-1', 'id-old') }
nInj = #native.injected
callbacks.onSimulationStart()
frame(1)
check('between-missions datagram dropped', #native.injected == nInj and logHas('received between missions') ~= nil)
local stale = cas('Hog 1-1', 'id-stale')
stale.data = stale.data:gsub('"version":1,', '"version":1,"received_ms":' .. string.format('%.0f', (os.time() - 7200) * 1000) .. ',')
local fresh = cas('Hog 1-1', 'id-fresh')
fresh.data = fresh.data:gsub('"version":1,', '"version":1,"received_ms":' .. string.format('%.0f', os.time() * 1000) .. ',')
native.queue = { stale, fresh }
frame(1)
local stRep
for _, m in ipairs(native.sent) do if m.msg.id == 'id-stale' then stRep = m.msg end end
check('stale 9-line rejected', stRep and stRep.status == 'rejected' and tostring(stRep.reason):find('stale', 1, true) ~= nil, stRep and F.json_encode(stRep))
check('fresh 9-line injected', #native.injected == nInj + 2, #native.injected - nInj)
local realInject = package.loaded['armatak_sadl'].inject
package.loaded['armatak_sadl'].inject = function(raw) if raw:find('BOOM', 1, true) then error('inject blew up') end return realInject(raw) end
local boom = cas('Hog 1-1', 'id-boom'); boom.data = boom.data:gsub('"BTR"', '"BOOM"')
nInj = #native.injected
native.queue = { boom, cas('Hog 1-1', 'id-after') }
frame(1)
check('error logged per message', logHas('message id-boom') ~= nil)
check('next message in the batch still injected', #native.injected == nInj + 2, #native.injected - nInj)
package.loaded['armatak_sadl'].inject = realInject
callbacks.onSimulationStop()

-- 15. N1: a change of player unit forgets the Link 16 and IDM communicators
--     (the Hornet/Viper/Apache equivalent of the SADL re-find above)
local NM = package.loaded['armatak_sadl']
local l16Resets, idmResets = 0, {}
NM.l16_reset = function() l16Resets = l16Resets + 1 end
NM.idm_reset = function(keep) idmResets[#idmResets + 1] = keep; return true end
callbacks.onSimulationStart()
local r0 = l16Resets
frame(0.3); frame(0.3)
check('same unit: Link 16 kept', l16Resets == r0, l16Resets - r0)
check('same unit: IDM kept', #idmResets == 0, #idmResets)
unitName = 'Hog 1-2'; frame(0.3)
check('unit change: Link 16 forgotten', l16Resets == r0 + 1, l16Resets - r0)
check('unit change: IDM forgotten unless just built', idmResets[1] == 10, tostring(idmResets[1]))
check('unit change logged', logHas('forgetting Link 16 / IDM') ~= nil)
frame(0.3)
check('no repeat reset on the same new unit', l16Resets == r0 + 1 and #idmResets == 1)
unitName = nil; frame(0.3)
check('to spectators: forgotten again', l16Resets == r0 + 2 and #idmResets == 2)
unitName = 'Hog 1-1'
callbacks.onSimulationStop()
NM.l16_reset, NM.idm_reset = nil, nil

-- 16. M1: two taskings before an answer. Each WILCO/CANTCO goes to the newest
--     unanswered one, the older one stays pending, and expires with a notice.
local function responses()
    local r = {}
    for _, x in ipairs(native.sent) do
        if x.msg.type == 'cas_response' or (x.msg.type == 'cas_status' and x.msg.status == 'expired') then r[#r + 1] = x.msg end
    end
    return r
end
native.sadlOk, native.hookOk = true, true
callbacks.onSimulationStart()
local base = #responses()
native.queue = { cas('Hog 1-1', 'id-p1') }; frame(1)
native.queue = { cas('Hog 1-1', 'id-p2') }; frame(1)
native.events = { 'WILCO' }; frame(0.3)
local rs = responses()
check('first answer goes to the newest tasking', rs[base + 1] and rs[base + 1].id == 'id-p2' and rs[base + 1].response == 'WILCO',
    rs[base + 1] and F.json_encode(rs[base + 1]))
native.events = { 'CANTCO' }; frame(0.3)
rs = responses()
check('second answer goes to the older tasking', rs[base + 2] and rs[base + 2].id == 'id-p1' and rs[base + 2].response == 'CANTCO',
    rs[base + 2] and F.json_encode(rs[base + 2]))
native.events = { 'WILCO' }; frame(0.3)
check('answer with nothing pending is only logged', #responses() == base + 2 and logHas('with no pending') ~= nil)
-- a resend of the same id does not make two entries
native.queue = { cas('Hog 1-1', 'id-p3') }; frame(1)
native.queue = { cas('Hog 1-1', 'id-p3') }; frame(1)
native.events = { 'WILCO' }; frame(0.3)
native.events = { 'WILCO' }; frame(0.3)
rs = responses()
check('resend replaced, one answer', #rs == base + 3 and rs[base + 3].id == 'id-p3', #rs - base)
-- expiry
native.queue = { cas('Hog 1-1', 'id-p4') }; frame(1)
frame(601)
rs = responses()
check('unanswered tasking expires with a notice', rs[base + 4] and rs[base + 4].id == 'id-p4' and rs[base + 4].status == 'expired',
    rs[base + 4] and F.json_encode(rs[base + 4]))
native.events = { 'WILCO' }; frame(0.3)
check('expired tasking is not answered later', #responses() == base + 4)
callbacks.onSimulationStop()

-- 18. #49: the sender's clock may be minutes out; only its own queue age and
--     the wildly old are refused
callbacks.onSimulationStart()
local function stamped(id, offset_s, age_s)
    local d = cas('Hog 1-1', id)
    d.data = d.data:gsub('"version":1,', '"version":1,"received_ms":' .. string.format('%.0f', (os.time() + offset_s) * 1000) .. ',')
    d.from, d.age_s = '10.1.1.' .. #id .. ':4000', age_s
    return d
end
local function reasonFor(id)
    for _, x in ipairs(native.sent) do if x.msg.id == id then return x.msg.status, x.msg.reason end end
end
local n0 = #native.injected
native.queue = { stamped('id-slow', -300, 0.1), stamped('id-fast5', 300, 0.1) }; frame(1)
check('sender 5 min slow or fast: both delivered', #native.injected == n0 + 4 and reasonFor('id-slow') == 'delivered' and reasonFor('id-fast5') == 'delivered',
    #native.injected - n0)
check('skew logged', logHas('its clock is 300 s behind') or logHas('its clock is 301 s behind'))
local logged = #native.logs
native.queue = { stamped('id-slo2', -300, 0.1) }; frame(1)
local again = 0
for i = logged + 1, #native.logs do if native.logs[i]:find('its clock is', 1, true) then again = again + 1 end end
check('skew logged once per sender', again == 0, again)
native.queue = { stamped('id-waited', 0, 500) }; frame(1)
local ws_, wr = reasonFor('id-waited')
check('one that waited in the queue is refused', ws_ == 'rejected' and tostring(wr):find('waited 500 s in the gateway', 1, true), wr)
native.queue = { stamped('id-ancient', -7200, 0.1) }; frame(1)
local os_, orsn = reasonFor('id-ancient')
check('a two-hour-old request is refused, naming the clocks', os_ == 'rejected' and tostring(orsn):find("sender's clock is 72", 1, true), orsn)
callbacks.onSimulationStop()

-- 19. #50: two ArmaTAK clients forward one 9-line: one injection, both answered
callbacks.onSimulationStart()
local function from(host, id, tgt)
    local d = cas('Hog 1-1', id)
    d.from = host .. ':4000'
    if tgt then d.data = d.data:gsub('"BTR"', '"' .. tgt .. '"') end
    return d
end
local function sentTo(host, typ)
    local n = 0
    for _, x in ipairs(native.sent) do if x.host == host and x.msg.id == 'id-dup' and x.msg.type == typ then n = n + 1 end end
    return n
end
local n1 = #native.injected
native.queue = { from('10.2.0.1', 'id-dup'), from('10.2.0.2', 'id-dup') }; frame(1)
check('same 9-line from two senders injected once', #native.injected == n1 + 2, #native.injected - n1)
check('both told delivered', sentTo('10.2.0.1', 'cas_status') == 1 and sentTo('10.2.0.2', 'cas_status') == 1)
native.events = { 'WILCO' }; frame(0.3)
check('both get the WILCO', sentTo('10.2.0.1', 'cas_response') == 1 and sentTo('10.2.0.2', 'cas_response') == 1)
native.queue = { from('10.2.0.3', 'id-dup') }; frame(1)
check('a late repeat hears the answer, no injection', #native.injected == n1 + 2 and sentTo('10.2.0.3', 'cas_response') == 1)
native.queue = { from('10.2.0.1', 'id-dup', 'T72') }; frame(1)
check('an edited 9-line is injected again', #native.injected == n1 + 4, #native.injected - n1)
frame(31)
native.queue = { from('10.2.0.1', 'id-dup', 'T72') }; frame(1)
check('the same one after repeat_s is injected again', #native.injected == n1 + 6, #native.injected - n1)
callbacks.onSimulationStop()
-- 20. #55: without spi_host / reply_host the SPI follows the JTACs that send
do
    local A = addon.api.cfg
    local function spiSends()
        local out = {}
        for _, x in ipairs(native.sent) do if x.msg.type == 'spi' then out[#out + 1] = x.host .. ':' .. x.port end end
        return out
    end
    local SPI_RAW = { x = 1000, y = 300, z = 0, source_device = 11, broadcast_set = true, broadcast_on = true }
    local function run(queue)
        native.sent = {}
        native.spiRaw = nil
        callbacks.onSimulationStart()
        native.queue = queue
        frame(1)
        native.spiRaw = SPI_RAW
        for _ = 1, 3 do frame(1.1) end
        native.spiRaw = nil
        callbacks.onSimulationStop()
        return table.concat(spiSends(), ' ')
    end
    check('SPI alone: this PC', run({}) == '127.0.0.1:17201', run({}))
    local d = cas('Hog 1-1', 'id-spi'); d.from = '10.3.0.5:40000'
    check('SPI to the 9-line sender', run({ d }) == '10.3.0.5:17201', run({ d }))
    local s = { from = '10.3.0.6:40001', data = '{"type":"dl_message","version":1,"kind":"subscribe","reply_to":"source"}' }
    check('SPI to every sender, on the port it asked for', run({ d, s }) == '10.3.0.5:17201 10.3.0.6:40001', run({ d, s }))
    A.spi_host = '10.9.9.9'
    check('spi_host still wins', run({ d }) == '10.9.9.9:17201', run({ d }))
    A.spi_host = nil
end

-- 17. M6: input_allow limits who may send to an input
addon.api.cfg.input_allow = { gateway = { '10.0.0.' } }
callbacks.onSimulationStart()
local nA = #native.injected
native.queue = { cas('Hog 1-1', 'id-a1') }; frame(1)
check('sender not in input_allow refused', #native.injected == nA and logHas('refused (not in input_allow)') ~= nil, #native.injected - nA)
local okd = cas('Hog 1-1', 'id-a2'); okd.from = '10.0.0.7:40000'
native.queue = { okd }; frame(1)
check('sender in input_allow prefix accepted', #native.injected == nA + 2, #native.injected - nA)
addon.api.cfg.input_allow = {}
callbacks.onSimulationStop()

-- #53: with a mission date, line 2 is given in that date's variation
do
    local W = require('armatak_wmm')
    DCS.getCurrentMission = function() return { mission = { theatre = 'Caucasus', date = { Year = 1991, Month = 1, Day = 17 } } } end
    local n = #native.injected
    native.queue = { cas('Hog 1-1', 'id-magvar') }
    frame()
    local want = math.floor((90 + W.declination(42.1666667, 42.5, W.decimal_year(os.date('!*t')))
        - W.declination(42.1666667, 42.5, W.decimal_year({ Year = 1991, Month = 1, Day = 17 }))) % 360 + 0.5)
    local j = native.injected[n + 1]
    check('line 2 in the mission date variation', want ~= 90 and j ~= nil and
        j:find(string.format('HDG:%03d//', want), 1, true) ~= nil, j)
    DCS.getCurrentMission = nil
end

-- P-4: DCS builds the whole mission as a new Lua table on every
-- getCurrentMission call. The hook reads it once per mission, not per 9-line.
do
    local W = require('armatak_wmm')
    local calls = 0
    local function mission_of(year)
        return function() calls = calls + 1; return { mission = { theatre = 'Caucasus', date = { Year = year, Month = 6, Day = 1 } } } end
    end
    local function hdg(year)        -- line 2 as the jet gets it, for a mission in that year
        return string.format('HDG:%03d//', math.floor((90 + W.declination(42.1666667, 42.5, W.decimal_year(os.date('!*t')))
            - W.declination(42.1666667, 42.5, W.decimal_year({ Year = year, Month = 6, Day = 1 }))) % 360 + 0.5))
    end
    DCS.getCurrentMission = mission_of(1985)
    callbacks.onSimulationStart()
    local n = #native.injected
    for i = 1, 5 do native.queue = { cas('Hog 1-1', 'id-once-' .. i) }; frame(1) end
    local all = true
    for i = 0, 4 do all = all and tostring(native.injected[n + 1 + 2 * i]):find(hdg(1985), 1, true) ~= nil end
    check('five 9-lines in the mission date variation', #native.injected == n + 10 and all, native.injected[n + 1])
    check('the mission is read once for five 9-lines', calls == 1, calls)
    -- the next mission is read again, and its own date is used
    callbacks.onSimulationStop()
    DCS.getCurrentMission = mission_of(2020)
    callbacks.onSimulationStart()
    n = #native.injected
    native.queue = { cas('Hog 1-1', 'id-next-mission') }; frame(1)
    check('the two dates give different headings', hdg(1985) ~= hdg(2020), hdg(1985) .. ' ' .. hdg(2020))
    check('next mission: its own date', tostring(native.injected[n + 1]):find(hdg(2020), 1, true) ~= nil, native.injected[n + 1])
    check('next mission: read once more', calls == 2, calls)
    -- a mission that cannot be read yet is asked for again, not remembered as missing
    callbacks.onSimulationStop()
    -- (1985, because its heading is degrees away from the uncorrected 090)
    local ready = false
    DCS.getCurrentMission = function() calls = calls + 1; if not ready then error('no mission') end return mission_of(1985)() end
    callbacks.onSimulationStart()
    n = #native.injected
    native.queue = { cas('Hog 1-1', 'id-not-ready') }; frame(1)
    ready = true
    native.queue = { cas('Hog 1-1', 'id-ready') }; frame(1)
    check('1985 is not the uncorrected heading', hdg(1985) ~= 'HDG:090//', hdg(1985))
    check('mission not readable: the heading goes out as sent', tostring(native.injected[n + 1]):find('HDG:090//', 1, true) ~= nil, native.injected[n + 1])
    check('a mission that was not readable is asked for again', tostring(native.injected[n + 3]):find(hdg(1985), 1, true) ~= nil, native.injected[n + 3])
    callbacks.onSimulationStop()
    -- AH-64D: the IDM ids come from the mission's datalink presets. They are
    -- looked up once per aircraft, so three 9-lines read the mission twice
    -- (its date, then the ids), not twice each.
    calls = 0
    DCS.getCurrentMission = function()
        calls = calls + 1
        return { mission = { theatre = 'Caucasus', date = { Year = 2020, Month = 6, Day = 1 },
            coalition = { blue = { country = { { helicopter = { group = { { units = {
                { name = 'CHAOS 4-1', AddPropAircraft = { TN_IDM_LB = '7' } },
                { name = 'CHAOS 4-2', AddPropAircraft = { TN_IDM_LB = '3' } } } } } } } } } } } }
    end
    local wasName, wasType = unitName, unitType
    unitName, unitType = 'CHAOS 4-1', 'AH-64D_BLK_II'
    native.sadlOk, native.idm, native.idm_sent = false, true, {}
    callbacks.onSimulationStart()
    for i = 1, 3 do native.queue = { cas('CHAOS 4-1', 'id-apache-' .. i) }; frame(1) end
    local toOwn = #native.idm_sent > 0
    for _, m in ipairs(native.idm_sent) do toOwn = toOwn and m:find('^AFAPD,%d+,9,7,') ~= nil end
    check('apache: three 9-lines sent over the IDM to the id in the mission', #native.idm_sent >= 6 and toOwn, native.idm_sent[1])
    check('apache: the mission is read twice for three 9-lines', calls == 2, calls)
    callbacks.onSimulationStop()
    unitName, unitType = wasName, wasType
    native.sadlOk, native.idm = true, nil
    DCS.getCurrentMission = nil
end

-- AH-64D points through the hook: a JTAC's idm_point (FU is a control measure,
-- TG and ZU are target/threat points) and the composer's 'point', which goes
-- to an Apache as a TG. Each is injected into the IDM, from the JTAC's id 9 to
-- the Apache's own id in the mission, and answered 'delivered' with its slot.
do
    DCS.getCurrentMission = function()
        return { mission = { theatre = 'Caucasus', date = { Year = 2020, Month = 6, Day = 1 },
            coalition = { blue = { country = { { helicopter = { group = { { units = {
                { name = 'CHAOS 4-1', AddPropAircraft = { TN_IDM_LB = '7' } },
                { name = 'CHAOS 4-2', AddPropAircraft = { TN_IDM_LB = '3' } } } } } } } } } } } }
    end
    local wasName, wasType = unitName, unitType
    unitName, unitType = 'CHAOS 4-1', 'AH-64D_BLK_II'
    native.sadlOk, native.idm, native.idm_sent = false, true, {}
    callbacks.onSimulationStart()
    local function point(id, fields)
        local m = { type = 'dl_message', version = 1, id = id, recipient = { dcs_unit = 'CHAOS 4-1' }, lat = 42.1666667, lon = 42.5 }
        for k, v in pairs(fields) do m[k] = v end
        return { from = '127.0.0.1:50555', data = F.json_encode(m) }
    end
    local function answer(id)
        for i = #native.sent, 1, -1 do
            local m = native.sent[i].msg
            if m.type == 'dl_status' and m.id == id then return m end
        end
    end
    local head = '9,7' .. string.rep(',', 14)   -- sender, receiver and fourteen empty address fields
    local where = ',42.1666667000,42.5000000000,100.0000000000,0'
    for _, c in ipairs({
        { 'pt-FU', { kind = 'idm_point', ident = 'FU', alt_m = 100 }, 'AFAPD,5,' .. head .. ',1,24,98,C99' .. where, 'C99' },
        { 'pt-TG', { kind = 'idm_point', ident = 'TG', alt_m = 100 }, 'AFAPD,7,' .. head .. ',1,80,49,T50' .. where, 'T50' },
        { 'pt-ZU', { kind = 'idm_point', ident = 'ZU', alt_m = 100 }, 'AFAPD,7,' .. head .. ',1,100,48,T49' .. where, 'T49' },
        { 'pt-BP', { kind = 'idm_point', ident = 'BP', as = 'cm', alt_m = 100 }, 'AFAPD,5,' .. head .. ',1,59,97,C98' .. where, 'C98' },
        { 'pt-composer', { kind = 'point', elev_ft = 0 }, 'AFAPD,7,' .. head .. ',1,80,47,T48,42.1666667000,42.5000000000,0.0000000000,0', 'T48' },
    }) do
        local n = #native.idm_sent
        native.queue = { point(c[1], c[2]) }
        frame(1)
        local st = answer(c[1])
        check('apache ' .. c[1] .. ': injected into the IDM', #native.idm_sent == n + 1 and native.idm_sent[n + 1] == c[3],
            native.idm_sent[n + 1] or native.lastlog)
        check('apache ' .. c[1] .. ': answered delivered, with its slot', st ~= nil and st.status == 'delivered' and st.point == c[4],
            st and F.json_encode(st) or 'no answer')
    end
    -- the aircraft's name cannot be read for a moment while its IDM still
    -- answers: the message goes out with the fallback id, as before
    unitName = nil
    local n = #native.idm_sent
    native.queue = { point('pt-noname', { kind = 'text', from = 'JTAC', lines = { 'HOLD AT BP' } }) }
    frame(1)
    local st = answer('pt-noname')
    check('apache, name not readable: text sent to the fallback id', #native.idm_sent == n + 1
        and native.idm_sent[n + 1] == 'AFAPD,0,9,1' .. string.rep(',', 14) .. ',JTAC,HOLD AT BP,,,', native.idm_sent[n + 1] or native.lastlog)
    check('apache, name not readable: answered delivered', st ~= nil and st.status == 'delivered', st and F.json_encode(st) or 'no answer')
    callbacks.onSimulationStop()
    unitName, unitType = wasName, wasType
    native.sadlOk, native.idm = true, nil
    DCS.getCurrentMission = nil
end

-- P-6: the 60 s stats line says how long the hooks' own work took, by the
-- DLL's clock (microseconds). A DLL without the clock: nothing is measured.
do
    local NM = package.loaded['armatak_sadl']
    local function lineWith(pat) for _, l in ipairs(native.logs) do if l:find(pat, 1, true) then return l end end end
    callbacks.onSimulationStart()
    native.logs = {}
    frame(61)
    check('tick time: no clock in the DLL, no line', lineWith('tick time') == nil, table.concat(native.logs, ' | '))
    local GW = ARMATAK_SADL_GATEWAY
    check('tick time: no clock for the composer either', type(GW.now_us) == 'function' and GW.now_us() == nil)
    -- three ticks that take 40, 100 and 310 us; the tick after them writes the line.
    -- The clock only moves while the DLL's poll runs, by the time set for that tick.
    local clk, takes, poll0 = 1000, 0, NM.poll
    NM.now_us = function() return clk end
    NM.poll = function(...) clk = clk + takes; return poll0(...) end
    for _, us in ipairs({ 40, 100, 310 }) do takes = us; frame() end
    native.logs = {}
    takes = 1
    frame(61)
    check('tick time: mean, max and count of the last period',
        lineWith('tick time') == 'tick time: gateway mean 150 us, max 310 us, 3 ticks', lineWith('tick time') or table.concat(native.logs, ' | '))
    check('tick time: the composer reads the same clock', GW.now_us and GW.now_us() == clk)
    for _, us in ipairs({ 2500, 500, -3, 'soon' }) do      -- the last two are nonsense and are left out
        if GW.tick_note then GW.tick_note('composer', us) end
    end
    native.logs = {}
    frame(61)
    check('tick time: each period starts again, and the composer has its part',
        lineWith('tick time') == 'tick time: gateway mean 1 us, max 1 us, 1 ticks; composer mean 1500 us, max 2500 us, 2 ticks',
        lineWith('tick time') or table.concat(native.logs, ' | '))
    check('slow tick: quick ticks write no line', lineWith('slow tick') == nil, lineWith('slow tick'))
    -- a tick the pilot would see as a stutter names its slowest call into the DLL
    native.logs = {}
    takes = 80000; frame()
    check('slow tick: the line gives the time, the part and the slowest call',
        lineWith('slow tick') == 'slow tick: 80 ms (messages and links 80 ms, SPI 0 ms, video 0 ms); slowest call poll 80 ms',
        lineWith('slow tick') or table.concat(native.logs, ' | '))
    native.logs = {}
    frame(2); frame(2)                          -- 2 s apart: each is past the wait the one before asked for
    check('slow tick: at most one line in 10 s', lineWith('slow tick') == nil, lineWith('slow tick'))
    native.logs = {}
    frame(11)
    check('slow tick: the next line counts the ones left out',
        (lineWith('slow tick') or ''):find('; 2 more slow ticks since the last line', 1, true) ~= nil, lineWith('slow tick') or table.concat(native.logs, ' | '))
    -- after a slow tick the gateway leaves the game alone until its share of the time is under 5 %
    frame(11)                                   -- clear of the waits above
    local polls = 0
    NM.poll = function(...) polls = polls + 1; clk = clk + takes; return poll0(...) end
    takes = 100000; frame(11)                   -- a 100 ms tick: the next one is 2 s away
    check('frame share: the slow tick itself ran', polls == 1, polls)
    takes = 1
    frame(0.25); frame(0.25); frame(1.0)        -- 1.5 s later: still waiting
    check('frame share: no tick for 2 s after a 100 ms tick', polls == 1, polls)
    frame(0.6)
    check('frame share: then it carries on', polls == 2, polls)
    frame(0.25)
    check('frame share: quick ticks keep the usual pace', polls == 3, polls)
    takes = 3000000; frame(11); takes = 1       -- 3 s: the wait stops at 5 s
    local before = polls
    frame(4.9)
    check('frame share: the wait is 5 s at most (not yet)', polls == before, polls - before)
    frame(0.2)
    check('frame share: the wait is 5 s at most (now)', polls == before + 1, polls - before)
    takes = 1
    NM.poll = poll0
    NM.now_us = nil
    callbacks.onSimulationStop()
end

-- the course in the jet's PPLI is from true north, through both export routes
do
    callbacks.onSimulationStart()
    local wasExport = Export
    local function selfData() return { LatLongAlt = { Lat = 42, Long = 41, Alt = 1000 }, Heading = math.rad(306), UnitName = 'Hog11' } end
    local plain = { LoGetSelfData = selfData,
                    LoGetVectorVelocity = function() return { x = 100, y = 0, z = -100 } end }
    local placed = function() local s = selfData(); s.Position = { x = 100, y = 0, z = 200 }; return s end
    -- map north leans 5 degrees east of true north at the jet
    local convert = function(x, z)
        if z ~= 200 then return { latitude = 42, longitude = 41 } end
        local d = x == 1100 and 0.008993216 or 0
        return { latitude = 42 + d * math.cos(math.rad(5)),
                 longitude = 41 + d * math.sin(math.rad(5)) / math.cos(math.rad(42)) }
    end
    local function leaned(p) return p and p.true_course_deg and math.abs(p.true_course_deg - (p.course_deg + 5) % 360) < 0.01 end
    local function unleaned(p) return p and p.lat and p.true_course_deg == nil end
    Export = { LoGetSelfData = placed, LoGetVectorVelocity = plain.LoGetVectorVelocity, LoCoordinatesToGeoCoordinates = convert }
    local p = ARMATAK_OWNSHIP()
    check('true course from Export', leaned(p), p and p.true_course_deg)
    check('the jet\'s own course and heading are left as DCS gives them',
          p and math.abs(p.course_deg - 315) < 1e-6 and math.abs(p.heading_deg - 306) < 1e-6)
    local wasNet = net
    local function state(conv)
        Export, net = nil, { dostring_in = function(_, code)
            local f = loadstring(code)
            setfenv(f, setmetatable({ LoGetSelfData = placed, LoGetVectorVelocity = plain.LoGetVectorVelocity,
                                      LoCoordinatesToGeoCoordinates = conv }, { __index = _G }))
            return f()
        end }
        return ARMATAK_OWNSHIP()
    end
    check('true course through the export state', leaned(state(convert)))
    check('a failed conversion: a position, no true course', unleaned(state(function() error('no') end)))
    state(function() error('no') end)
    check('a missing map north is logged once in the whole run', native.northSaid == 1, native.northSaid)
    Export, net = wasExport, wasNet
    callbacks.onSimulationStop()
end

-- Multicrew: the AH-64D's CPG, in slot '<unit>_2', which DCS's unit functions
-- do not know (they answer '')
do
    local wasUnit, wasProp, wasType, wasNet, wasExport = DCS.getPlayerUnit, DCS.getUnitProperty, DCS.getUnitType, net, Export
    local A = addon.api.cfg
    local seat = ''     -- '_2': this PC is in the second seat
    DCS.getPlayerUnit = function() return '16777472' .. seat end
    DCS.getUnitProperty = function(id, p)
        if id ~= '16777472' then return '' end
        return p == DCS.UNIT_CALLSIGN and 'Uzi11' or 'Gunship 1'
    end
    DCS.getUnitType = function(id) return id == '16777472' and 'AH-64D_BLK_II' or '' end
    net = { get_my_player_id = function() return 2 end,
            get_player_info = function(_, k) if k == 'slot' then return '16777472' .. seat end return 'PilotBob' end }
    Export = { LoGetSelfData = function()
                   return { Name = 'AH-64D_BLK_II', LatLongAlt = { Lat = 42, Long = 42, Alt = 1000 }, Heading = 0, UnitName = 'PilotBob' }
               end,
               LoGetVectorVelocity = function() return { x = 100, y = 0, z = 0 } end }
    callbacks.onSimulationStart()

    -- the second seat's contact carries the jet's mission callsign and airframe
    seat = '_2'
    native.out = {}
    frame(1.1)
    local xml = (native.out[#native.out] or {}).data or ''
    check('CPG: a contact of its own', xml:find('uid="DCS-Gunship_1.s2"', 1, true), xml)
    check('CPG: the mission callsign and the seat', xml:find('callsign="Uzi 1-1 CPG"', 1, true), xml)
    check('CPG: the airframe, not a generic aircraft', xml:find('type="a-f-A-M-H-A"', 1, true) and xml:find('device="AH-64D"', 1, true), xml)

    DCS.isMultiplayer = function() return true end
    local function nineLine(uid, lat, marti)
        local d = cot9(uid, lat, marti)
        d.data = d.data:gsub('<creator ', '<creator uid="ANDROID-GEKKO" ')
        return d
    end
    local function injects(uid, lat, dest)
        local n = #native.injected
        native.queue = { nineLine(uid, lat, dest and ('<marti><dest ' .. dest .. '/></marti>')) }
        frame()
        return #native.injected - n
    end
    -- a CPG that does take a 9-line (sent to all, cot_unaddressed = always)
    -- answers as a helicopter too
    A.cot_unaddressed = 'always'
    check('CPG: takes one sent to all', injects('tgt-cpg-all', '41.70') == 2)
    native.out = {}
    native.events = { 'WILCO' }
    frame(2.0)
    local chat
    for _, o in ipairs(native.out) do if o.data:find('type="b-t-f"', 1, true) then chat = o.data end end
    check('CPG: the answer\'s chat says what the jet is', chat and chat:find('type="a-f-A-M-H-A" relation', 1, true), chat)
    check('CPG: and comes from the CPG\'s own contact', chat and chat:find('DCS-Gunship_1.s2', 1, true)
        and chat:find('senderCallsign="Uzi 1-1 CPG"', 1, true), chat)
    A.cot_unaddressed = 'single_player'

    -- a 9-line to the second seat's contact: the first seat's gateway takes it
    seat = ''
    check('first seat: takes a 9-line to the CPG\'s uid', injects('tgt-cpg-uid', '41.71', 'uid="DCS-Gunship_1.s2"') == 2)
    check('first seat: takes a 9-line to the CPG\'s callsign', injects('tgt-cpg-cs', '41.72', 'callsign="Uzi 1-1 CPG"') == 2)
    check('first seat: and to the unit name with the seat', injects('tgt-cpg-unit', '41.73', 'callsign="GUNSHIP1 CPG"') == 2)
    check('first seat: not another jet\'s CPG, by callsign', injects('tgt-cpg-2', '41.74', 'callsign="Uzi 1-2 CPG"') == 0)
    check('first seat: not another jet\'s CPG, by uid', injects('tgt-cpg-3', '41.75', 'uid="DCS-Gunship_2.s2"') == 0)
    A.cot_output.callsign = 'Maverick'      -- set by hand on this PC only
    check('first seat: its own set callsign with the seat', injects('tgt-cpg-set', '41.76', 'callsign="Maverick CPG"') == 2)
    check('first seat: and the CPG under the mission callsign still', injects('tgt-cpg-set2', '41.77', 'callsign="Uzi 1-1 CPG"') == 2)
    A.cot_output.callsign = nil
    seat = '_2'
    check('second seat: its own contact as before (the first seat injects)', injects('tgt-s2-own', '41.78', 'callsign="Uzi 1-1 CPG"') == 0)
    check('second seat: its uid as before', injects('tgt-s2-uid', '41.79', 'uid="DCS-Gunship_1.s2"') == 0)
    check('second seat: the jet\'s callsign as before', injects('tgt-s2-jet', '41.80', 'callsign="Uzi 1-1"') == 0)
    -- where DCS does give a second seat the jet's id, that seat answered to the
    -- jet's callsign already: still so
    DCS.getPlayerUnit = function() return '16777472' end
    check('second seat with the jet\'s own id: its callsign still taken', injects('tgt-s2-base', '41.84', 'callsign="Uzi 1-1"') == 2)
    callbacks.onSimulationStop()

    -- a single-seat jet has no second contact: nothing changes
    DCS.getPlayerUnit, DCS.getUnitProperty, DCS.getUnitType, net, Export = wasUnit, wasProp, wasType, wasNet, wasExport
    callbacks.onSimulationStart()
    check('A-10C: a .s2 uid is not this jet', injects('tgt-a10-s2', '41.81', 'uid="DCS-Hog_1-1.s2"') == 0)
    check('A-10C: nor a callsign with a seat', injects('tgt-a10-seat', '41.82', 'callsign="Hog 1-1 SEAT 2"') == 0)
    check('A-10C: its own callsign as before', injects('tgt-a10-cs', '41.83', 'callsign="Hog 1-1"') == 2)
    DCS.isMultiplayer = nil
    callbacks.onSimulationStop()
end

print(string.format('%d passed, %d failed', passed, failed))
if failed > 0 then error('tests failed') end
