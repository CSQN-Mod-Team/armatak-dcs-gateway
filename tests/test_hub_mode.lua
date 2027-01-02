-- Drives lua\armatak_sadl_hook.lua in hub mode with mocked DCS, net and
-- native module (including a fake ws_* transport): pairing from the server's
-- hidden chat line, hello/welcome, tasking delivered by the hub, replies and
-- outputs going back to the hub with the hub's ref, direct inputs closed.
-- usage: lua_host.exe tests\test_hub_mode.lua <repo-dir>
local root = arg[1] or '.'
package.path = root .. '\\lua\\?.lua;' .. package.path
local F = require('armatak_sadl_format')

local passed, failed = 0, 0
local function check(name, cond, detail)
    if cond then passed = passed + 1
    else failed = failed + 1; print('FAIL ' .. name .. (detail and (': ' .. tostring(detail)) or '')) end
end

-- ---------------------------------------------------------------- mocks
local clock = 0
local callbacks
DCS = {
    getRealTime = function() return clock end,
    getPlayerUnit = function() return '16777472' end,
    getUnitProperty = function(id, p) if p == 4 then return 'Hog11' end return 'Hog 1-1' end,
    UNIT_NAME = 3, UNIT_CALLSIGN = 4,
    setUserCallbacks = function(t) callbacks = t end,
    getUnitType = function() return 'A-10C_2' end,
    getCurrentMission = function() return { mission = { theatre = 'Caucasus' } } end,
}
local chats = {}
net = {
    get_my_player_id = function() return 2 end,
    get_player_info = function(id, k) local n = ({ [1] = 'Server', [2] = 'Rob', [3] = 'Griefer' })[id]; if k then return n end return { name = n } end,
    get_player_list = function() return { 1, 2, 3 } end,
    get_chat_history = function() return {}, 0 end,
    send_chat_to = function(l, id) chats[#chats + 1] = { l, id } end,
    dostring_in = function(env)
        if env == 'export' then return '42.1|42.5|1000.0|0.5|100|0||Hog 1-1' end
        return ''
    end,
}
package.preload['lfs'] = function()
    return { writedir = function() return root .. '\\tests\\fake_writedir\\' end, currentdir = function() return 'I:\\DCS' end,
             attributes = function() return nil end, dir = function() return function() return nil end end }
end
package.preload['log'] = function() return { INFO = 1, ERROR = 2, write = function() end } end

local native = { procs = {}, queue = {}, sent = {}, injected = {}, events = {}, out = {}, logs = {}, unlistened = 0 }
local ws = { opened = {}, sent = {}, inbox = {}, state = 'closed', closes = 0 }
package.preload['armatak_sadl'] = function()
    return {
        open_log = function() return true end,
        log = function(s) native.logs[#native.logs + 1] = s end,
        version = function() return 'armatak_sadl mock' end,
        start = function() return true end,
        poll = function() local q = native.queue; native.queue = {}; return q end,
        send = function(h, p, d) native.sent[#native.sent + 1] = { host = h, port = p, msg = F.json_decode(d) }; return true end,
        find_sadl = function() return true end,
        state = function() return { joined = true, own_tn = '0101', wilco_available = false } end,
        inject = function(raw) native.injected[#native.injected + 1] = raw; return true end,
        hook_wilco = function() return true end,
        wilco_events = function() local e = native.events; native.events = {}; return e end,
        listen = function() return true, 'mock' end,
        unlisten = function() native.unlistened = native.unlistened + 1 end,
        send_to = function(h, p, d) native.out[#native.out + 1] = { host = h, port = p, data = d }; return 1 end,
        takproto_decode = function() return nil, 'mock' end,
        send_from = function() return nil, 'no listener' end,
        release = function() end,
        spi = function() return nil, 'no SPI (mock)' end,
        ws_open = function(url, pin) ws.opened[#ws.opened + 1] = { url = url, pin = pin }; ws.state = 'connecting'; return true end,
        ws_send = function(s) ws.sent[#ws.sent + 1] = F.json_decode(s); return true end,
        ws_poll = function() local q = ws.inbox; ws.inbox = {}; return q, ws.state, nil end,
        ws_close = function() ws.closes = ws.closes + 1; ws.state = 'closed' end,
        proc_start = function(cmd) native.procs[#native.procs + 1] = cmd; return #native.procs, 4000 end,
        proc_alive = function() return true end,
        proc_stop = function() return true end,
        display_outputs = function() return { { idx = 0, x = 0, y = 0, w = 1920, h = 1080 } } end,
    }
end
package.preload['armatak_links_addon'] = function() error('not installed') end

local function hubSays(t) ws.inbox[#ws.inbox + 1] = F.json_encode(t) end
local function sentOfType(typ)
    local out = {}
    for _, m in ipairs(ws.sent) do if m.type == typ then out[#out + 1] = m end end
    return out
end
local function hasLog(pat)
    for _, l in ipairs(native.logs) do if l:find(pat, 1, true) then return true end end
    return false
end

dofile(root .. '\\lua\\armatak_sadl_hook.lua')
check('callbacks registered', callbacks and callbacks.onSimulationFrame ~= nil)
local function frame(dt) clock = clock + (dt or 0.25); callbacks.onSimulationFrame() end
callbacks.onSimulationStart()
frame()
check('no hub without pairing', #ws.opened == 0)

-- 1. a pairing line from another player is ignored
local line = '~SH1|wss://hub.example:17300/sadl|PINPIN|code-1|Hog 1-1'
callbacks.onChatMessage(line, 3)
frame()
check('pairing from a player ignored', #ws.opened == 0 and hasLog('pairing line from player 3 ignored'))

-- 2. from the server: connect with the pin, hello with the code
callbacks.onChatMessage(line, 1)
frame()
check('connects to the hub', ws.opened[1] and ws.opened[1].url == 'wss://hub.example:17300/sadl' and ws.opened[1].pin == 'PINPIN')
ws.state = 'open'
frame()
local hello = sentOfType('hello')[1]
check('hello', hello and hello.code == 'code-1' and hello.unit == 'Hog 1-1' and hello.dll == 'armatak_sadl mock', hello and F.json_encode(hello))
hubSays({ type = 'welcome', unit = 'Hog 1-1', hub = '0.1.0', side = 2, video_lease = true })
frame()
check('direct inputs closed', native.unlistened == 1 and hasLog('direct CoT inputs and multicast outputs off'))

-- 3. a cas_request through the hub: injected, delivered reply carries the ref
hubSays({ type = 'deliver', ref = 'Habc', msg = { type = 'cas_request', version = 1, id = 'R-1', recipient = { dcs_unit = 'Hog 1-1' },
    nineline = { lat = '42.1666667', lon = '42.5', hae = '100', heading = '90', distance = '9260', ip_name = 'Hammer',
                 description = 'BTR', mark_type = '2', laser_code = '1688', egress_name = 'Home', sender = 'JTAC-1' } } })
frame()
check('injected J28.2 + J12.0', #native.injected == 2, #native.injected)
local st = sentOfType('cas_status')[1]
check('delivered to hub with ref', st and st.ref == 'Habc' and st.status == 'delivered' and st.id == 'R-1', st and F.json_encode(st))
check('no UDP reply in hub mode', #native.sent == 0 or native.sent[1].msg.type ~= 'cas_status')
native.events = { 'WILCO' }
frame(3)
local rsp = sentOfType('cas_response')[1]
check('WILCO to hub with ref', rsp and rsp.ref == 'Habc' and rsp.response == 'WILCO', rsp and F.json_encode(rsp))

-- 3b. #49: a tasking is dated on the hub's clock only
local function hubCas(id, hub_ms, received_ms)
    return { type = 'deliver', ref = 'H' .. id, hub_ms = hub_ms, msg = { type = 'cas_request', version = 1, id = id,
        received_ms = received_ms, recipient = { dcs_unit = 'Hog 1-1' },
        nineline = { lat = '42.1666667', lon = '42.5', hae = '100', sender = 'JTAC-1' } } }
end
local hubNow = os.time() + 900   -- the hub's clock is 15 minutes ahead of this PC's
hubSays({ type = 'pong', time_ms = hubNow * 1000 })
frame()
local nBefore, sentBefore = #native.injected, #ws.sent
hubSays(hubCas('Rskew', hubNow * 1000, (hubNow - 4000) * 1000))
frame()
check('hub-timed 9-line delivered whatever the clocks say', #native.injected == nBefore + 2, #native.injected - nBefore)
hubSays(hubCas('Rlate', (hubNow - 600) * 1000, hubNow * 1000))
frame()
local lastSt = sentOfType('cas_status')
lastSt = lastSt[#lastSt]
check('one the hub sent ten minutes ago is refused', #native.injected == nBefore + 2 and lastSt.id == 'Rlate' and lastSt.status == 'rejected'
    and lastSt.reason:find('between the hub and this jet', 1, true), F.json_encode(lastSt))
for i = #native.injected, nBefore + 1, -1 do native.injected[i] = nil end   -- later checks count from here
for i = #ws.sent, sentBefore + 1, -1 do ws.sent[i] = nil end

-- 4. CoT 9-line through the hub, with the IP point as context
local t = '2026-12-08T21:00:00Z'
local ip = '<event version="2.0" uid="IP-9" type="b-m-p-w" how="h-g-i-g-o" time="' .. t .. '" start="' .. t .. '" stale="' .. t .. '">'
    .. '<point lat="42.0" lon="42.3" hae="0" ce="9" le="9"/><detail><contact callsign="HAMMER"/></detail></event>'
local nl = '<event version="2.0" uid="NL-9" type="b-m-p-s-p-i" how="h-g-i-g-o" time="' .. t .. '" start="' .. t .. '" stale="' .. t .. '">'
    .. '<point lat="42.2" lon="42.6" hae="50" ce="9" le="9"/><detail><contact callsign="TGT 9"/>'
    .. '<nineline line_1="HAMMER" line_1_uid="IP-9" line_2="090" line_3="5.0" line_5_description="2 BTR" line_7="WP" line_9="HOME" cas_toc="2"/>'
    .. '</detail></event>'
hubSays({ type = 'cot', ref = 'Hcot', xml = nl, context = { ip } })
frame()
check('CoT 9-line injected', #native.injected == 4, #native.injected)
check('line 3 after a point IP is NM', tostring(native.injected[3].text or native.injected[3]):find('3: DIST:5.0//', 1, true) ~= nil,
    tostring(native.injected[3].text or native.injected[3]))
local st2 = sentOfType('cas_status')[2]
check('CoT delivered with ref', st2 and st2.ref == 'Hcot' and st2.status == 'delivered' and st2.id == 'NL-9', st2 and F.json_encode(st2))
hubSays({ type = 'cot', ref = 'Hcot2', xml = nl, context = {} })
frame()
local st3 = sentOfType('cas_status')[3]
check('repeat rejected to hub', st3 and st3.ref == 'Hcot2' and st3.status == 'rejected', st3 and F.json_encode(st3))

-- 5. outputs: PPLI as cot_out to the hub, no multicast
native.out = {}
frame(1.5)
local co = sentOfType('cot_out')
check('PPLI to hub', #co >= 1 and co[#co].xml:find('uid="DCS-Hog_1-1"', 1, true) ~= nil, #co)
check('no multicast while linked', #native.out == 0, #native.out)

-- 6. a tasking for another jet (should never come from the hub) is refused
hubSays({ type = 'deliver', ref = 'Hx', msg = { type = 'dl_message', id = 'T-1', kind = 'text', recipient = { dcs_unit = 'Hog 1-2' }, lines = { 'X' } } })
frame()
check('other unit not injected', #native.injected == 4)

-- 6b. TGP video: START STREAM asks the hub for a CloudTAK lease and streams on its address
local gw = ARMATAK_SADL_GATEWAY
check('hub lease offered', hasLog('the hub offers video leases') and gw.tgp_status().lease and gw.tgp_status().lease.via == 'hub')
frame()
check('no lease request before START', #sentOfType('video_lease') == 0)
gw.tgp_set(true)
frame()
check('START asks the hub', #sentOfType('video_lease') == 1 and gw.tgp_status().lease.state == 'busy')
frame()
check('asks once', #sentOfType('video_lease') == 1)
hubSays({ type = 'video_lease', ok = true, name = 'DCS TGP Hog11', expires = os.time() + 86400,
          mediamtx = { host = 'map.example.com', path = '0f8fad5b-d9cb-469f-a165-70867728950e', srt_port = 8890, rtsp_port = 8554 } })
frame()
frame()
local tst = gw.tgp_status()
check('lease from the hub', tst.lease.state == 'ready' and tst.lease.name == 'DCS TGP Hog11' and math.abs(tst.lease.hours_left - 24) < 0.1,
    tst.lease.state)
check('address is the lease', tst.url == 'rtsp://map.example.com:8554/0f8fad5b-d9cb-469f-a165-70867728950e', tst.url)
gw.tgp_set(false)

-- 7. mission stop drops the link; the next mission starts unpaired, direct again
callbacks.onSimulationStop()
check('link closed on stop', ws.closes >= 1)
callbacks.onSimulationStart()
native.out = {}
frame(1.5)
check('direct multicast back after stop', #native.out >= 1)

-- 8. the chat history names a sender only by player name, which anyone can
-- copy: a pairing line there counts only while the server alone has the name
local opened = #ws.opened
local names = { [1] = 'Server', [2] = 'Rob', [3] = 'Server' }      -- the griefer copied the name
net.get_player_info = function(id, k) if k then return names[id] end return { name = names[id] } end
local evil = '~SH1|wss://evil.example:17300/sadl|EVILPIN|code-x|Hog 1-1'
local hist = { { 0, 0, 'Server', evil } }
net.get_chat_history = function() local h = hist; hist = {}; return h, 1 end
frame()
check('history pairing ignored while the name is shared', #ws.opened == opened and hasLog('not provably the server'))
names[3] = 'Griefer'
hist = { { 0, 0, 'Griefer', evil } }
frame()
check('history pairing from a player ignored', #ws.opened == opened)
hist = { { 0, 0, 'Server', (line:gsub('code%-1', 'code-2')) } }
frame()
frame()
check('history pairing from the server accepted', #ws.opened == opened + 1 and ws.opened[#ws.opened].url == 'wss://hub.example:17300/sadl')

-- 9. linked to the hub in a first seat, then into a second seat (multiplayer
-- slot '<unit>_2', which DCS's unit functions do not know): the hub does not
-- carry second seats, so that seat's CoT goes out directly
local seat, noUnit = '', false     -- noUnit: DCS.getPlayerUnit() answers nothing, only the slot says where
local aircraft                     -- this PC's LoGetSelfData()
local function jet()
    return { Name = 'AH-64D_BLK_II', LatLongAlt = { Lat = 42.1, Long = 42.5, Alt = 1000 }, Heading = 0.5, UnitName = 'PilotBob' }
end
DCS.getPlayerUnit = function() return noUnit and '' or ('16777472' .. seat) end
DCS.getUnitProperty = function(id, p) if id ~= '16777472' then return '' end return p == 4 and 'Uzi11' or 'Uzi 1-1' end
DCS.getUnitType = function(id) return id == '16777472' and 'AH-64D_BLK_II' or '' end
net.get_player_info = function(id, k)
    if k == 'slot' then return '16777472' .. seat end
    local n = ({ [1] = 'Server', [2] = 'PilotBob', [3] = 'Griefer' })[id]
    if k then return n end
    return { name = n }
end
Export = { LoGetSelfData = function() return aircraft end,
           LoGetVectorVelocity = function() return { x = 100, y = 0, z = 0 } end }
local function direct() return (native.out[#native.out] or {}).data or '' end
callbacks.onSimulationStop()
callbacks.onSimulationStart()
aircraft = jet()
callbacks.onChatMessage(line, 1)
frame()
ws.state = 'open'
frame()
hubSays({ type = 'welcome', unit = 'Uzi 1-1', hub = '0.1.0', side = 2 })
frame()
native.out = {}
frame(1.5)
check('first seat linked to the hub: nothing direct', #native.out == 0, #native.out)
seat = '_2'
native.out = {}
frame(1.5)
check('second seat: its CoT goes out directly', direct():find('uid="DCS-Uzi_1-1.s2"', 1, true), #native.out)
hubSays({ type = 'bye', reason = 'pilot left slot' })     -- the hub drops a player who leaves the first seat
frame()
native.out = {}
frame(1.5)
check('second seat: and once the hub has closed the link', direct():find('uid="DCS-Uzi_1-1.s2"', 1, true), #native.out)
seat = ''
native.out = {}
frame(1.5)
check('first seat again: direct outputs stay off until the mission stops', #native.out == 0, #native.out)

-- 10. DCS.getPlayerUnit() empty (before the cockpit loads, after a death): the
-- second seat's slot alone counts only while this PC has an aircraft
callbacks.onSimulationStop()
callbacks.onSimulationStart()
seat, noUnit, aircraft = '_2', true, nil
frame(1.5)
local tgt = ARMATAK_SADL_GATEWAY.tgp_status()
check('slot alone, no aircraft: not in the jet', tgt.aircraft == nil and tgt.seat == nil and not tgt.supported,
    tostring(tgt.aircraft) .. ' ' .. tostring(tgt.seat))
aircraft = jet()
native.out = {}
frame(1.5)
tgt = ARMATAK_SADL_GATEWAY.tgp_status()
check('slot alone with an aircraft: the second seat of it', tgt.aircraft == 'AH-64D_BLK_II' and tgt.seat == 'CPG' and tgt.supported,
    tostring(tgt.aircraft) .. ' ' .. tostring(tgt.seat))
check('and its contact', direct():find('callsign="Uzi 1-1 CPG"', 1, true) and direct():find('device="AH-64D"', 1, true), direct())
aircraft = nil
frame(1.5)
tgt = ARMATAK_SADL_GATEWAY.tgp_status()
check('after a death: out of the jet again', tgt.aircraft == nil and tgt.seat == nil, tostring(tgt.aircraft) .. ' ' .. tostring(tgt.seat))
seat, aircraft = '', jet()
frame(1.5)
check('a first seat slot alone is not in a jet, as before', ARMATAK_SADL_GATEWAY.tgp_status().aircraft == nil)
-- a server that forbids ownship export says nothing either way: the slot counts
seat, aircraft = '_2', nil
Export.LoIsOwnshipExportAllowed = function() return false end
frame(1.5)
tgt = ARMATAK_SADL_GATEWAY.tgp_status()
check('no ownship export: the slot alone is the second seat', tgt.seat == 'CPG' and tgt.supported, tostring(tgt.seat))
Export.LoIsOwnshipExportAllowed = nil
callbacks.onSimulationStop()

print(passed .. ' passed, ' .. failed .. ' failed')
if failed > 0 then os.exit(1) end
