-- Two DCS clients in one Lua state: a Combined Arms JTAC and an A-10C II pilot,
-- each running both hooks (composer + SADL gateway) in its own environment,
-- joined by a mocked multiplayer chat. The JTAC drives the composer window
-- (mocked dxgui widgets); the test checks what reaches the pilot's SADL and
-- what comes back to the JTAC's status box.
-- usage: lua_host.exe tests\test_two_clients.lua <repo-dir>
local root = arg[1] or '.'
package.path = root .. '\\lua\\?.lua;' .. package.path
local F = require('armatak_sadl_format')
local K = require('armatak_dl_link')
local U = require('armatak_dl_ui')

local passed, failed = 0, 0
local function check(name, cond, detail)
    if cond then passed = passed + 1
    else failed = failed + 1; print('FAIL ' .. name .. (detail ~= nil and (': ' .. tostring(detail)) or '')) end
end

-- ---------------------------------------------------------------- dxgui mocks
local allButtons = {}
local function widgetClass(kind)
    local cls = {}
    cls.new = function(text)
        local w = { kind = kind, text = text or '', enabled = true, visible = true, children = {}, change = {}, focus = {} }
        return setmetatable(w, { __index = function(t, k)
            local m = ({
                setText = function(self, s) self.text = tostring(s or '') end,
                setBounds = function(self, x, y, w, h) self.box = { x = x, y = y, w = w, h = h } end,
                getText = function(self) return self.text end,
                setEnabled = function(self, e) self.enabled = e end,
                getEnabled = function(self) return self.enabled end,
                setVisible = function(self, v) self.visible = v end,
                insertWidget = function(self, c) self.children[#self.children + 1] = c end,
                addChangeCallback = function(self, f) self.change[#self.change + 1] = f end,
                addFocusCallback = function(self, f) self.focus[#self.focus + 1] = f end,
                getFocused = function(self) return self.focused end,
                setFocused = function(self, f) self.focused = f end,
                addHotKeyCallback = function(self, key, f) self.hotkey = { key = key, fn = f } end,
            })[k]
            return m or function() end
        end })
    end
    return cls
end
local Button = widgetClass('Button')
local origNew = Button.new
Button.new = function(text) local b = origNew(text); allButtons[#allButtons + 1] = b; return b end
package.preload['Window'] = function() return widgetClass('Window') end
package.preload['Panel'] = function() return widgetClass('Panel') end
package.preload['Static'] = function() return widgetClass('Static') end
package.preload['EditBox'] = function() return widgetClass('EditBox') end
package.preload['Button'] = function() return Button end
package.preload['Skin'] = function()
    return setmetatable({}, { __index = function(_, name) return function() return { name = name } end end })
end

-- ---------------------------------------------------------------- mission + net
local units = {
    ['101'] = { type = 'A-10C_2', name = 'Hog 1-1', callsign = 'Hawg11' },
    ['102'] = { type = 'A-10C_2', name = 'Hog 1-2', callsign = 'Hawg12' },
    ['201'] = { type = 'forward_observer', name = 'JTAC Warrior', callsign = '' },
}
local players = {
    [1] = { id = 1, name = 'Warrior', side = 2, slot = '201' },
    [2] = { id = 2, name = 'Amy', side = 2, slot = '101' },
}
local clients = {}
local clock = 0
package.preload['terrain'] = function()
    return { convertMetersToLatLon = function(x, z) return 42 + x / 1e6, 42 + z / 1e6 end }
end

local function deliver(fromId, toId, line)
    for _, id in ipairs({ toId, fromId }) do
        local c = clients[id]
        c.history[#c.history + 1] = { clock, players[fromId].side, players[fromId].name, line }
        if id == toId and c.useCallback then
            for _, cb in ipairs(c.callbacks) do if cb.onChatMessage then cb.onChatMessage(line, fromId) end end
            c.chatModule.onChatMessage(line, fromId)
        end
    end
end

local function newClient(id, useCallback)
    local c = { id = id, callbacks = {}, history = {}, useCallback = useCallback, shown = {} }
    c.native = { queue = {}, injected = {}, events = {}, sent = {} }
    c.chatModule = { onChatMessage = function(m) c.shown[#c.shown + 1] = m end }
    local nat = c.native
    local mods = {
        lfs = { writedir = function() return root .. '\\tests\\fake_writedir\\' end,
                currentdir = function() return 'D:\\DCS World' end,
                attributes = function() return nil end, dir = function() return function() end end },
        log = { INFO = 1, ERROR = 2, write = function(_, lvl, m) if lvl == 2 then print('client ' .. id .. ' log error: ' .. m) end end },
        mul_chat = c.chatModule,
        terrain = {
            convertMetersToLatLon = function(x, z) return 42 + x / 1e6, 42 + z / 1e6 end,
            convertLatLonToMeters = function(lat, lon) return (lat - 42) * 1e6, (lon - 42) * 1e6 end,
            GetHeight = function() return 150 end,
            GetMGRScoordinates = function() return '38 T KM 12345 67890' end,
            convertMGRStoMeters = function(s) c.mgrs = s; return 100000, 200000 end,
        },
        Input = { getDeviceKeys = function() return { 'k' } end, getKeyboardDeviceName = function() return 'Keyboard' end },
        armatak_sadl = {
            open_log = function() return true end, log = function(s) c.lastlog = s end, version = function() return 'mock' end,
            start = function() return true end,
            poll = function() local q = nat.queue; nat.queue = {}; return q end,
            send = function(h, p, d) nat.sent[#nat.sent + 1] = d; return true end,
            find_sadl = function()
                if units[players[id].slot].type == 'A-10C_2' then return true end
                return nil, 'no cockpit context'
            end,
            state = function() return { joined = true, own_tn = '0101' } end,
            inject = function(raw) nat.injected[#nat.injected + 1] = { t = clock, text = raw }; return true end,
            hook_wilco = function() return true end,
            wilco_events = function() local e = nat.events; nat.events = {}; return e end,
            listen = function() return true, 'mock' end, unlisten = function() end, send_to = function() return 1 end,
            takproto_decode = function() return nil, 'mock' end, send_from = function() return nil, 'no listener' end,
            spi = function()
                if not c.spiRaw then return nil, 'no SPI' end
                return c.spiRaw
            end,
            release = function() end,
            -- TGP video (DLL 0.7.0)
            proc_start = function(cmd)
                if cmd:find('-Background', 1, true) then nat.checks = (nat.checks or 0) + 1; return 99, 99 end   -- update check
                nat.procs = nat.procs or {}
                nat.procs[#nat.procs + 1] = { cmd = cmd, alive = true }
                return #nat.procs, 5000 + #nat.procs
            end,
            proc_alive = function(pid) local p = nat.procs and nat.procs[pid]; return p ~= nil and p.alive end,
            proc_stop = function(pid) local p = nat.procs and nat.procs[pid]; if p then p.alive = false end; return true end,
            display_outputs = function()
                return { { adapter = 0, idx = 0, x = 0, y = 0, w = 2560, h = 1440, name = '\\\\.\\DISPLAY1' },
                         { adapter = 0, idx = 1, x = 2560, y = 0, w = 1920, h = 1080, name = '\\\\.\\DISPLAY10' } }
            end,
        },
    }
    local env = setmetatable({}, { __index = _G })
    env._G = env
    -- Per client: its own package.loaded on top of the shared one (each DCS
    -- client is its own process); package.path etc. fall through.
    c.pkg = setmetatable({ loaded = setmetatable({}, { __index = package.loaded }) }, { __index = package })
    env.package = c.pkg
    env.require = function(name)
        if mods[name] then return mods[name] end
        return require(name)
    end
    env.DCS = {
        getRealTime = function() return clock end,
        getPlayerUnit = function() return players[id].slot end,
        getUnitType = function(slot) return units[slot] and units[slot].type end,
        getUnitProperty = function(slot, p)
            local u = units[slot]
            if not u then return nil end
            if p == 'name' then return u.name elseif p == 'callsign' then return u.callsign end
        end,
        UNIT_NAME = 'name', UNIT_CALLSIGN = 'callsign',
        setUserCallbacks = function(t) c.callbacks[#c.callbacks + 1] = t end,
        lockKeyboardInput = function() c.locked = true end,
        unlockKeyboardInput = function() c.locked = false end,
    }
    env.net = {
        get_my_player_id = function() return id end,
        get_player_list = function() return { 1, 2 } end,
        get_player_info = function(pid, attr)
            local p = players[pid]
            if not p then return nil end
            if attr then return p[attr] end
            return p
        end,
        send_chat_to = function(line, toId) deliver(id, toId, line) end,
        get_chat_history = function(from)
            local out = {}
            for i = from + 1, #c.history do out[#out + 1] = c.history[i] end
            return out, #c.history
        end,
    }
    env.Export = { LoGetCameraPosition = function() return { p = { x = 100000, y = 3000, z = 500000 } } end }
    for _, hook in ipairs({ 'armatak_dl_composer_hook.lua', 'armatak_sadl_hook.lua' }) do
        local chunk = assert(loadfile(root .. '\\lua\\' .. hook))
        -- Like DCS: every hook file gets its own globals.
        setfenv(chunk, setmetatable({}, { __index = env }))
        chunk()
    end
    c.env = env
    c.dll = mods.armatak_sadl
    clients[id] = c
    return c
end

-- The hooks' package.path points at the installed mod dir; the test path above
-- already finds the modules.
local jtac = newClient(1, true)     -- chat arrives by callback
local pilot = newClient(2, false)   -- chat arrives only through history polling

local function each(fn) for _, c in pairs(clients) do for _, cb in ipairs(c.callbacks) do if cb[fn] then cb[fn]() end end end end
local function frames(n, dt) for _ = 1, n or 4 do clock = clock + (dt or 0.3); each('onSimulationFrame') end end

check('both hooks registered (jtac)', #jtac.callbacks == 2, #jtac.callbacks)
check('both hooks registered (pilot)', #pilot.callbacks == 2, #pilot.callbacks)
check('gateway API shared via package.loaded', jtac.pkg.loaded.armatak_dl_shared and jtac.pkg.loaded.armatak_dl_shared.gateway ~= nil
    and pilot.pkg.loaded.armatak_dl_shared ~= jtac.pkg.loaded.armatak_dl_shared and rawget(_G, 'ARMATAK_SADL_GATEWAY') == nil)
each('onSimulationStart')
frames(2)

-- Locate each client's widgets by walking allButtons (created in order: jtac
-- frame first, then pilot).
local per = #allButtons / 2
check('two windows built', per == math.floor(per) and per > 10, #allButtons)
local function btn(clientIdx, text)
    for i = (clientIdx - 1) * per + 1, clientIdx * per do
        local b = allButtons[i]
        if b.text == text or b.text == '> ' .. text then return b end
    end
end
local function press(b) assert(b, 'button missing'); for _, f in ipairs(b.change) do f() end end

-- Drive the UI through debug.getupvalue on the composer callbacks.
local function uiOf(c)
    local cb = c.callbacks[1]
    for i = 1, 60 do
        local name, val = debug.getupvalue(cb.onSimulationFrame, i)
        if not name then break end
        if name == 'ui' then return val end
    end
end
local jui, pui = uiOf(jtac), uiOf(pilot)
check('jtac window', jui ~= nil and jui.hidden == true)
check('pilot window', pui ~= nil)
check('hotkey registered', jui and jui.window.hotkey and jui.window.hotkey.key == 'Ctrl+Shift+D')

-- open the window with the hotkey -> recipients refreshed
jui.window.hotkey.fn()
check('window shown', jui.hidden == false)
check('jtac sees one hog', #jui.recipients == 1 and jui.recipients[1].unit_name == 'Hog 1-1', #jui.recipients)
check('label', jui.rcptLabel.text:find('Hawg11 (Amy)', 1, true) ~= nil, jui.rcptLabel.text)

-- typing locks the keyboard
jui.edits.description.focused = true; jui.edits.description.focus[1]()
check('keyboard locked while typing', jtac.locked == true)
jui.edits.description.focused = false; jui.edits.description.focus[1]()
check('keyboard released', jtac.locked == false)

-- 1. 9-line from the JTAC, target from the map centre
local E = jui.edits
press(jui.mapBtn)
check('map centre fills target', E.coords.text == F.ddm(42.1, 42.5) and E.elev.text == '150', E.coords.text)
E.ip.text, E.heading.text, E.distance.text = 'Hammer', '135', '7.2'
E.description.text, E.laser.text, E.friendly.text, E.egress.text = '2 BTR in treeline', '1688', 'W 800', 'Home 270'
press(btn(1, 'SEND'))
check('send status', jui.lines[1]:find('SENT 9-LINE 2 BTR in treeline -> Hog 1-1', 1, true) ~= nil, jui.lines[1])
frames(4)
local inj = pilot.native.injected
check('pilot got J28.2 + J12.0', #inj == 2 and inj[1].text:sub(1, 6) == 'J28.2,' and inj[2].text:sub(1, 6) == 'J12.0,', #inj)
check('9-line text', inj[1] and inj[1].text:find('1: IP:HAMMER//2: HDG:135//3: DIST:7.2//4: ELEV:492//5: DESC:2 BTR IN TREELINE//6: N42 06.000 E042 30.000//7: MARK:LASER 1688', 1, true) ~= nil, inj[1] and inj[1].text)
check('jtac not injected', #jtac.native.injected == 0)
check('delivered shown to jtac', jui.lines[1]:find('DELIVERED', 1, true) ~= nil, jui.lines[1])
check('no envelopes in pilot chat window', #pilot.shown == 0)
check('no envelopes in jtac chat window', #jtac.shown == 0)

pilot.native.events = { 'WILCO' }
frames(3)
check('WILCO back at jtac', jui.lines[1]:find(': WILCO (', 1, true) ~= nil, jui.lines[1])

-- 2. free text
jui.set_kind('text')
E.text.text = 'cleared hot/push'
press(btn(1, 'SEND'))
frames(3)
check('text injected', inj[3] and inj[3].text:match('^J28%.2,%d+,0101,CLEARED HOT//PUSH//$') ~= nil, inj[3] and inj[3].text)
check('text delivered', jui.lines[1]:find('TEXT "cleared hot" -> Hog 1-1: DELIVERED', 1, true) ~= nil, jui.lines[1])

-- 3. target / mission assignment with typed MGRS, CANTCO
jui.set_kind('mission')
E.coords.text, E.elev.text, E.text.text = '38T KM 12345 67890', '', 'SA-8'
press(btn(1, 'SEND'))
check('MGRS converted', jtac.mgrs == '38 T KM 12345 67890', jtac.mgrs)
check('elevation from terrain', E.elev.text == '150', E.elev.text)
frames(3)
check('mission injected', #inj == 5 and inj[5].text:sub(1, 6) == 'J12.0,', #inj)
pilot.native.events = { 'CANTCO' }
frames(3)
check('CANTCO back', jui.lines[1]:find('MSN ASSIGN -> Hog 1-1: CANTCO', 1, true) ~= nil, jui.lines[1])

-- 4. point, refreshed until dropped
jui.set_kind('point')
E.coords.text, E.elev.text, E.point_id.text, E.text.text = 'N42 05.000 E042 40.000', '200', 'T1', 'ZSU-23'
press(btn(1, 'SEND'))
frames(3)
local n0 = #inj
check('point label + J3.5', inj[n0 - 1].text:sub(1, 6) == 'J28.2,' and inj[n0].text:sub(1, 5) == 'J3.5,', inj[n0].text)
frames(40, 0.3)   -- 12 s
check('point refreshed', #inj == n0 + 1 and inj[#inj].text == inj[n0].text, #inj - n0)
jui.set_kind('drop')
E.point_id.text = 'T1'
press(btn(1, 'SEND'))
frames(3)
check('drop delivered', jui.lines[1]:find('DROP T1 -> Hog 1-1: DELIVERED - 1 point(s) dropped', 1, true) ~= nil, jui.lines[1])
local n1 = #inj
frames(40, 0.3)
check('no refresh after drop', #inj == n1)

-- 5. errors are shown, nothing sent
jui.set_kind('nine_line')
E.coords.text = 'nowhere'
press(btn(1, 'SEND'))
check('bad coordinates reported', jui.lines[1]:find('TARGET: cannot read coordinates', 1, true) ~= nil, jui.lines[1])

-- 6. a message for another jet is ignored by this pilot
local other = F.json_encode({ type = 'dl_message', version = 1, id = 'X1', kind = 'text', lines = { 'HI' }, from = 'W', recipient = { dcs_unit = 'Hog 1-2' } })
for _, line in ipairs(K.chunks(other, 'q1', 'Hog 1-2')) do deliver(1, 2, line) end
frames(3)
check('other jet ignored', #inj == n1)

-- 6b. M6: a composer on the other side cannot task this jet
players[1].side = 1
local xs = F.json_encode({ type = 'dl_message', version = 1, id = 'X2', kind = 'text', lines = { 'RED SAYS HI' }, from = 'W', recipient = { dcs_unit = 'Hog 1-1' } })
for _, line in ipairs(K.chunks(xs, 'q2', 'Hog 1-1')) do deliver(1, 2, line) end
frames(10)  -- 3 s: keeps the 1 s board refresh in step with the checks below
check('other side refused', #inj == n1 and tostring(pilot.lastlog):find('refused: other side', 1, true) ~= nil, pilot.lastlog)
players[1].side = 2

-- 7. the pilot composes to their own jet (no chat, in-process)
pui.window.hotkey.fn()
check('pilot sees own jet first', pui.recipients[1] and pui.recipients[1].loopback == true, #pui.recipients)
pui.set_kind('text')
pui.edits.text.text = 'self test'
local histBefore = #pilot.history
press(btn(2, 'SEND'))
frames(2)
check('own jet injected', inj[#inj].text:find('SELF TEST//', 1, true) ~= nil, inj[#inj].text)
check('own jet: no chat used', #pilot.history == histBefore)
check('own jet delivered', pui.lines[1]:find('(own jet)', 1, true) ~= nil or pui.lines[1]:find('DELIVERED', 1, true) ~= nil, pui.lines[1])
check('own jet delivered status', pui.lines[1]:find('DELIVERED', 1, true) ~= nil, pui.lines[1])

-- 9. JTAC client: the pilot's SPI comes back to the JTAC (subscribed at start)
pilot.spiRaw = { x = 75000, y = 300, z = 680000, source_device = 11, broadcast_set = true, broadcast_on = true }
frames(12)
local jc = jtac.callbacks[1]
local function up(fn, name)
    for i = 1, 80 do local n, v = debug.getupvalue(fn, i); if not n then break end; if n == name then return v end end
end
local jspis = up(jc.onSimulationStart, 'spis')
check('JTAC got pilot SPI', jspis and jspis['Hog 1-1'] ~= nil and math.abs(jspis['Hog 1-1'].lat - 42.075) < 1e-6
    and jspis['Hog 1-1'].source == 'TGP', jspis and jspis['Hog 1-1'] and jspis['Hog 1-1'].lat)
check('SPI on the board', jui.edits.board.text:find('Hog 1-1  TGP   N42 04.500 E042 40.800', 1, true) ~= nil, jui.edits.board.text)
check('SPI in PICK', jui.picks[1] and jui.picks[1].kind == 'spi' and jui.pickLabel.text:find('SPI Hog 1-1 TGP', 1, true) ~= nil, jui.pickLabel.text)
press(jui.useBtn)
check('USE fills target from SPI', E.coords.text == 'N42 04.500 E042 40.800' and E.elev.text == '300', E.coords.text .. ' ' .. E.elev.text)
local histN = #jtac.history
frames(4)  -- SPI unchanged: refreshes every 5 s, chat at most every 5 s
pilot.spiRaw = nil
frames(8)
check('SPI stop clears it', jspis['Hog 1-1'] == nil)
check('board after stop', jui.edits.board.text:find('SPIs\n  none', 1, true) ~= nil, jui.edits.board.text)

-- 10. board shows tasks and their answers
check('board lists WILCO task', jui.edits.board.text:find('9-LINE 2 BTR in treeline', 1, true) ~= nil
    and jui.edits.board.text:find('WILCO', 1, true) ~= nil, jui.edits.board.text)
check('board lists CANTCO task', jui.edits.board.text:find('MSN ASSIGN', 1, true) ~= nil and jui.edits.board.text:find('CANTCO', 1, true) ~= nil)

-- 11. F10 mark relay (mission scripting on the server) -> PICK -> USE
local handler
local menv = setmetatable({
    world = { event = { S_EVENT_MARK_ADDED = 25, S_EVENT_MARK_CHANGE = 26, S_EVENT_MARK_REMOVED = 27 },
              addEventHandler = function(h) handler = h end },
    coord = { LOtoLL = function(p) return 42 + p.x / 1e6, 42 + p.z / 1e6 end },
    land = { getHeight = function() return 210 end },
    env = { info = function() end },
    net = {
        get_player_list = function() return { 1, 2 } end,
        get_player_info = function(pid, a) return players[pid][a] end,
        send_chat_to = function(line, pid) deliver(pid == 1 and 2 or 1, pid, line) end,
    },
}, { __index = _G })
local mchunk = assert(loadfile(root .. '\\lua\\armatak_jtac_marks.lua'))
setfenv(mchunk, menv); mchunk()
check('mark relay registered', handler ~= nil)
handler:onEvent({ id = 25, idx = 7, text = 'TGT ZSU, treeline "east"', coalition = 2, pos = { x = 50000, y = 0, z = 650000 } })
handler:onEvent({ id = 25, idx = 8, text = 'red mark', coalition = 1, pos = { x = 1, y = 0, z = 1 } })
frames(5)
local jmarks = up(jc.onSimulationStart, 'marks')
check('blue mark at JTAC', jmarks and jmarks[7] and jmarks[7].text == 'TGT ZSU, treeline "east"', jmarks and jmarks[7] and jmarks[7].text)
check('red mark not sent to blue', jmarks and jmarks[8] == nil)
check('mark in PICK', jui.picks[1] and jui.picks[1].kind == 'mark' and jui.pickLabel.text:find('MARK TGT ZSU', 1, true) ~= nil, jui.pickLabel.text)
press(jui.useBtn)
check('USE fills target from mark', E.coords.text == F.ddm(42.05, 42.65) and E.elev.text == '210', E.coords.text)
check('no mark lines in chat window', #jtac.shown == 0 and #pilot.shown == 0)
handler:onEvent({ id = 27, idx = 7, coalition = 2 })
frames(3)
check('removed mark gone', jmarks[7] == nil and #jui.picks == 0, #jui.picks)

-- 12. J12.0 lab: column overrides reach the jet
jui.set_kind('mission')
E.coords.text, E.elev.text, E.text.text, E.j12.text = 'N42 05.000 E042 40.000', '100', '', '8=69 14=3 17=ADA'
press(btn(1, 'SEND'))
frames(3)
check('J12.0 lab columns', inj[#inj].text:match('^J12%.0,%d+,0101,41,0,,42%.08333,42%.66667,69,0,,325,325,0,3,,,ADA,') ~= nil, inj[#inj].text)

-- 13. pilot: TGP VIDEO tab starts / stops the pod stream
pui.window.hotkey.fn()   -- hide
check('pilot window opened on the TGP tab', pui.tab == 'tgp', pui.tab)
pui.window.hotkey.fn()   -- show again
check('TGP tab idle', pui.tgpShown and pui.tgpShown.state == 'OFF' and pui.tgpShown.button == 'START STREAM'
    and pui.tgpShown.body:find('Aircraft: A-10C II', 1, true) ~= nil, pui.tgpShown and pui.tgpShown.body)
check('TGP tab: no monitor setup yet', pui.tgpShown.body:find('MFCD: not set up', 1, true) ~= nil, pui.tgpShown.body)
press(pui.tgpBtn)
frames(4)
check('START without monitor setup fails clearly', pui.tgpShown.state == 'FAILED' and pui.tgpShown.body:find('Problem:', 1, true) ~= nil
    and pilot.native.procs == nil, pui.tgpShown.state .. ' | ' .. pui.tgpShown.body)
press(pui.tgpBtn)   -- stop
frames(4)
check('STOP', pui.tgpShown.state == 'OFF', pui.tgpShown.state)
-- give the gateway's streamer a region on the hidden screen (as the monitor setup would)
local gw = pilot.pkg.loaded.armatak_dl_shared.gateway
local tgpObj = up(gw.tgp_status, 'tgp')
tgpObj.o.region = { x = 2560, y = 0, w = 600, h = 600 }
press(pui.tgpBtn)
frames(4)
check('one update check per DCS', pilot.native.checks == 1, pilot.native.checks)
check('START streams', pilot.native.procs and #pilot.native.procs == 1 and pilot.native.procs[1].alive
    and pilot.native.procs[1].cmd:find('output_idx=1', 1, true) ~= nil, pilot.native.procs and pilot.native.procs[1].cmd)
check('tab shows streaming', pui.tgpShown.state:match('^STREAMING') ~= nil and pui.tgpShown.button == 'STOP STREAM'
    and pui.tgpShown.body:find('a hidden screen (good)', 1, true) ~= nil, pui.tgpShown.state .. ' | ' .. pui.tgpShown.body)
press(pui.tgpBtn)
frames(2)
check('STOP stops ffmpeg', not pilot.native.procs[1].alive)
-- the pilot pastes a lease address into the tab
-- The note for SAVE ADDRESS and CLEAR. A Static shows one line and cuts off what
-- does not fit (seen in DCS: 'Saved. It is used from now on, and after a re'),
-- so the note has two lines of its own, as wide as the address box.
-- ui.tgpAddrNote still takes the whole note, as the one-line label did.
local noteLines = type(pui.tgpAddrNote) == 'table' and rawget(pui.tgpAddrNote, 'lines')
if type(noteLines) ~= 'table' then noteLines = {} end
local noLine = { text = '', box = { x = -1, y = -1, w = -1, h = -1 } }
local n1, n2 = noteLines[1] or noLine, noteLines[2] or noLine
check('the note has two lines', #noteLines == 2 and n1.kind == 'Static' and n2.kind == 'Static', tostring(#noteLines))
check('the note is empty until a button answers', #noteLines == 2 and n1.text == '' and n2.text == '', n1.text .. ' | ' .. n2.text)
-- what the note was handed, read back as the one-line label could be read
local function noteText()
    local n = pui.tgpAddrNote
    return type(n) == 'table' and type(n.getText) == 'function' and n:getText() or nil
end
pui.tgpAddr:setText('rtsp://map.example.com/a b')
press(pui.tgpSave)
check('bad address refused in the tab', n1.text:find('Not saved:', 1, true) ~= nil and pui.tgpAddr.text ~= '' and tgpObj.ui_address == nil,
    n1.text)
check('both note lines are as wide as the address box', n1.box.x == pui.tgpAddr.box.x and n1.box.w == pui.tgpAddr.box.w
    and n2.box.x == pui.tgpAddr.box.x and n2.box.w == pui.tgpAddr.box.w,
    n1.box.x .. '+' .. n1.box.w .. ' | ' .. n2.box.x .. '+' .. n2.box.w .. ' | box ' .. pui.tgpAddr.box.x .. '+' .. pui.tgpAddr.box.w)
check('the note is under the buttons', n1.box.y >= pui.tgpSave.box.y + pui.tgpSave.box.h and n1.box.y >= pui.tgpClear.box.y + pui.tgpClear.box.h,
    n1.box.y .. ' against ' .. pui.tgpSave.box.y + pui.tgpSave.box.h)
check('the second line is under the first, and each is as high as the line above the address box',
    n2.box.y >= n1.box.y + n1.box.h and n1.box.h >= 20 and n2.box.h >= 20,
    n1.box.y .. '+' .. n1.box.h .. ' | ' .. n2.box.y .. '+' .. n2.box.h)
local function childOf(w, p) for _, c in ipairs(p.children) do if c == w then return true end end return false end
check('both note lines are in the TGP panel', childOf(n1, pui.tgpPanel) and childOf(n2, pui.tgpPanel))
check('both note lines can be seen', n1.visible ~= false and n2.visible ~= false)
-- The status box moved down with the note and lost no room: the panel is free below it.
check('the status box starts under the note, is as big as it was and ends inside the panel', pui.tgpBox.box.y >= n2.box.y + n2.box.h
    and pui.tgpBox.box.h == 360 and pui.tgpBox.box.y + pui.tgpBox.box.h <= pui.tgpPanel.box.h - 8
    and pui.tgpBox.box.x == pui.tgpAddr.box.x and pui.tgpBox.box.w == pui.tgpAddr.box.w,
    pui.tgpBox.box.x .. ',' .. pui.tgpBox.box.y .. ' ' .. pui.tgpBox.box.w .. 'x' .. pui.tgpBox.box.h .. ' in a panel ' .. tostring(pui.tgpPanel.box.h) .. ' high')
for _, c in ipairs({
    { 'http://video.example.com/lease', '',
      'Not saved: the address must start with rtsp:// (or srt://), as CloudTAK shows', 'it for the lease.' },
    { 'rtsp://pi$lot:pw@video.example.com:8554/lease', '',
      'Not saved: the login in the address has characters that cannot be used', '(letters, digits and - _ . ~ ! * + = , only).' },
    { 'rtsp://video.example.com:8554/lease', 'view$er:pw',
      'Not saved: the viewer login has characters that cannot be used (letters,', 'digits and - _ . ~ ! * + = , only).' },
    { '', '', 'Not saved: paste the rtsp:// address of your video lease first.', '' },
}) do
    pui.tgpAddr:setText(c[1]); pui.tgpViewer:setText(c[2])
    press(pui.tgpSave)
    check('whole note shown: ' .. c[3]:sub(12, 44), n1.text == c[3] and n2.text == c[4], n1.text .. ' | ' .. n2.text)
    check('nothing was saved: ' .. c[3]:sub(12, 44), tgpObj.ui_address == nil)
end
-- Every other reason an address can be refused for: none may outgrow the two
-- lines, or its end is cut off as the one-line label cut it.
for _, c in ipairs({
    { 'rtsp://h/' .. string.rep('a', 500), '' }, { 'rtsp://h/a b', '' }, { 'http://h/a', '' }, { 'rtsp:///a', '' },
    { 'rtsp://h:99999/a', '' }, { 'rtsp://user@h/a', '' }, { 'rtsp://us$er:pw@h/a', '' }, { 'srt://h:8890?streamid=read:a', '' },
    { 'srt://h:8890?streamid=publish:a:us$er:pw', '' }, { 'rtsp://h/', '' }, { 'rtsp://h/a..b', '' },
    { 'rtsp://h/a', 'viewer' }, { 'rtsp://h/a', 'view$er:pw' },
}) do
    pui.tgpAddr:setText(c[1]); pui.tgpViewer:setText(c[2])
    press(pui.tgpSave)
    local whole = tostring(noteText())
    check('refused, and the reason fits the two lines: ' .. c[1]:sub(1, 30) .. ' ' .. c[2], tgpObj.ui_address == nil
        and whole:find('^Not saved: ') ~= nil and #n1.text <= 78 and #n2.text <= 78
        and whole == n1.text .. (n2.text ~= '' and (' ' .. n2.text) or ''), #n1.text .. '+' .. #n2.text .. ' ' .. whole)
end
-- The suite's hook (tests\suite\suite_hook.lua, "addr save") and anything else
-- that knew the one-line label hands ui.tgpAddrNote the whole note.
local handed = 'Not saved: the login in the address has characters that cannot be used (letters, digits and - _ . ~ ! * + = , only).'
if type(pui.tgpAddrNote) == 'table' and pui.tgpAddrNote.setText then pui.tgpAddrNote:setText(handed) end
check('a note handed over whole goes over both lines', n1.text == 'Not saved: the login in the address has characters that cannot be used'
    and n2.text == '(letters, digits and - _ . ~ ! * + = , only).', n1.text .. ' | ' .. n2.text)
check('the note gives back what it was handed', noteText() == handed, tostring(noteText()))
if type(pui.tgpAddrNote) == 'table' and pui.tgpAddrNote.setText then pui.tgpAddrNote:setText('') end
check('an empty note clears both lines', #noteLines == 2 and n1.text == '' and n2.text == '' and noteText() == '', n1.text .. ' | ' .. n2.text)
if type(pui.tgpAddrNote) == 'table' and pui.tgpAddrNote.setText then pui.tgpAddrNote:setText(handed) end
local okNone = pcall(function() pui.tgpAddrNote:setText(nil) end)
check('no note at all clears both lines too', okNone and #noteLines == 2 and n1.text == '' and n2.text == '' and noteText() == '',
    tostring(okNone) .. ' ' .. n1.text .. ' | ' .. n2.text)
pui.tgpViewer:setText('')
pui.tgpAddr:setText('rtsp://pub:s3cret@map.example.com:8554/lease-abc')
press(pui.tgpSave)
check('address saved from the tab', tgpObj.ui_address and tgpObj.ui_address.path == 'lease-abc' and n1.text:find('^Saved') ~= nil,
    n1.text)
check('a note that fits clears the second line', n1.text:find('^Saved') ~= nil and #noteLines == 2 and n2.text == '', n1.text .. ' | ' .. n2.text)
check('address box emptied after SAVE', pui.tgpAddr.text == '' and pui.tgpViewer.text == '')
check('tab names the saved address', pui.tgpShown.body:find('Stream address: your own, saved in this window, with a login', 1, true) ~= nil
    and pui.tgpShown.body:find('s3cret', 1, true) == nil and pui.tgpClear.enabled == true, pui.tgpShown.body)
press(pui.tgpBtn)
frames(4)
check('START streams to the pasted address', pilot.native.procs[#pilot.native.procs].alive
    and pilot.native.procs[#pilot.native.procs].cmd:find('srt://map.example.com:8890?streamid=publish:lease-abc:pub:s3cret', 1, true) ~= nil,
    pilot.native.procs[#pilot.native.procs].cmd)
local nLease = #pilot.native.procs
-- a refused address leaves a note on both lines; CLEAR's answer replaces both
pui.tgpAddr:setText('http://video.example.com/lease')
press(pui.tgpSave)
check('a refused address leaves the saved one in use', n2.text == 'it for the lease.'
    and tgpObj.ui_address ~= nil and tgpObj.ui_address.path == 'lease-abc' and pilot.native.procs[nLease].alive, n2.text)
press(pui.tgpClear)
frames(2)
check('CLEAR removes it and stops that stream', tgpObj.ui_address == nil and n1.text == 'Cleared.'
    and pilot.native.procs[nLease].alive == false and pui.tgpClear.enabled == false, n1.text)
check("CLEAR's answer leaves nothing of the note before it", #noteLines == 2 and n2.text == '' and pui.tgpAddr.text == '', n2.text)
press(pui.tgpBtn)
frames(2)

-- The stream must not run in the menus after a mission, although DCS still
-- names the jet there, nor for a spectator on a server.
do
    local function alive()
        local n = 0
        for _, p in ipairs(pilot.native.procs) do if p.alive then n = n + 1 end end
        return n
    end
    local function pilotCall(fn) for _, cb in ipairs(pilot.callbacks) do if cb[fn] then cb[fn]() end end end
    press(pui.tgpBtn)
    frames(4)
    check('streaming again after START', alive() == 1, alive())
    local sent = #pilot.native.procs
    pilotCall('onSimulationStop')
    frames(40)
    check('gateway: no stream after the mission ends', #pilot.native.procs == sent and alive() == 0, #pilot.native.procs - sent)
    pilotCall('onSimulationStart')
    frames(4)
    check('gateway: the next mission streams again', #pilot.native.procs == sent + 1 and alive() == 1, #pilot.native.procs - sent)
    local D, me = pilot.env.DCS, players[2]
    local slot, side, unit = me.slot, me.side, D.getPlayerUnit
    D.isMultiplayer, D.getPlayerUnit = function() return true end, function() return slot end
    me.side, me.slot = 0, ''
    frames(40)
    check('gateway: no stream for a spectator', #pilot.native.procs == sent + 1 and alive() == 0, alive())
    me.side, me.slot = side, slot
    frames(4)
    check('gateway: back in the jet, streaming', alive() == 1, alive())
    D.isMultiplayer, D.getPlayerUnit = nil, unit
    press(pui.tgpBtn)
    frames(2)
end

pui.set_tab('datalink')
check('back to DATALINK', pui.tab == 'datalink')
-- a client without the gateway's TGP support says why
check('jtac TGP tab unavailable text', (select(2, U.tgp_lines({ enabled = false, why = 'x' }))) == 'UNAVAILABLE')

-- 8. hide
jui.window.hotkey.fn()
check('window hidden', jui.hidden == true)

-- P-6: with a clock in the DLL, the pilot's 60 s stats line gives the time of
-- both hooks: the gateway's own tick and the composer window's.
do
    local us, lines = 0, {}
    pilot.dll.now_us = function() us = us + 7; return us end     -- each reading is 7 us after the last
    local log = pilot.dll.log
    pilot.dll.log = function(s) lines[#lines + 1] = s; return log(s) end
    for _, cb in ipairs(pilot.callbacks) do if cb.onSimulationStart then cb.onSimulationStart() end end
    frames(60, 1.0)
    local line
    for _, l in ipairs(lines) do if l:find('tick time', 1, true) then line = l; break end end
    -- the composer's 60th tick is done by the time the gateway's 60th writes the line
    -- the gateway reads the clock around each call into the DLL too, so its own time is some multiple of 7
    check('tick time: gateway and composer', line ~= nil and line:match('^tick time: gateway mean %d+ us, max %d+ us, 59 ticks; composer mean 7 us, max 7 us, 60 ticks$') ~= nil,
        line or table.concat(lines, ' | '):sub(1, 400))
    pilot.dll.now_us, pilot.dll.log = nil, log
end

-- Line 3 is typed in km for an Apache and in nm for a jet. The unit on the label
-- is the unit of the figure sent, also when the recipient changes after typing.
do
    local C = require('armatak_dl_compose')
    local hog = { id = 2, name = 'Amy', side = 2, unit_type = 'A-10C_2', unit_name = 'Hog 1-1' }
    local viper = { id = 3, name = 'Bo', side = 2, unit_type = 'F-16C_50', unit_name = 'Viper 1-1' }
    local apache = { id = 4, name = 'Cy', side = 2, unit_type = 'AH-64D_BLK_II', unit_name = 'Chaos 4-1' }
    local me = { id = 1, side = 2 }
    local function list(...) jui.set_recipients(C.recipients({ ... }, me)) end
    local function pick(name)
        for _ = 1, #jui.recipients do
            if jui.recipient().unit_name == name then return end
            jui.cycle_recipient(1)
        end
    end
    local function expect(name, unit, shown, metres)
        local form = jui.form()
        form.lat, form.lon, form.description = 42, 42.5, '2 BTR'
        local msg = C.build(form, 'D1')
        local sent = msg and msg.nineline.distance
        check(name, jui.distLabel.text == '3 DIST ' .. unit and jui.edits.distance.text == shown
            and sent and math.abs(sent - metres) < 0.01,
            jui.distLabel.text .. ' | ' .. jui.edits.distance.text .. ' | ' .. tostring(sent))
    end
    jui.set_kind('nine_line')
    list(hog, viper, apache)
    pick('Chaos 4-1')
    jui.edits.distance.text = '5'
    expect('Apache: typed in km', 'km', '5', 5000)
    pick('Hog 1-1')
    expect('Apache to A-10C: converted to nm', 'nm', '2.7', 2.7 * 1852)
    pick('Viper 1-1')
    expect('jet to jet: unchanged', 'nm', '2.7', 2.7 * 1852)
    pick('Chaos 4-1')
    expect('back to the Apache: the figure typed', 'km', '5', 5000)
    pick('Hog 1-1')
    jui.edits.distance.text = '10'
    expect('A-10C: typed in nm', 'nm', '10', 18520)
    pick('Chaos 4-1')
    expect('retyped figure is the one converted', 'km', '18.52', 18520)
    list(hog)
    expect('Apache leaves: the next jet gets nm', 'nm', '10', 18520)
    list()
    list(apache)
    expect('jet leaves, Apache joins: km', 'km', '18.52', 18520)
    jui.edits.distance.text = ''
    pick('Chaos 4-1'); list(hog)
    expect('empty stays empty', 'nm', '', 0)
end

print(string.format('%d passed, %d failed', passed, failed))
if failed > 0 then error('tests failed') end
