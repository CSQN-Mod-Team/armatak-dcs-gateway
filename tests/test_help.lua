-- The composer's HELP tab (bug reports and updates): what it says for each
-- status.json, and the hook's part against mock DCS and dxgui: one background
-- run per DCS start, the news line, and the commands behind the two buttons.
-- Also the first flight's "ready" message of the same hook.
-- Pure Lua: lua_host.exe or any Lua 5.1.
-- usage: lua_host.exe tests\test_help.lua <repo-dir>
local root = arg[1] or '.'
package.path = root .. '/lua/?.lua;' .. root .. '\\lua\\?.lua;' .. package.path

local passed, failed = 0, 0
local function check(name, cond, detail)
    if cond then passed = passed + 1
    else failed = failed + 1; print('FAIL ' .. name .. (detail ~= nil and (': ' .. tostring(detail)) or '')) end
end
local function has(s, sub) return type(s) == 'string' and s:find(sub, 1, true) ~= nil end

local function widget(kind)
    return { new = function(a, b, c, d, e)
        local w = { kind = kind, text = kind == 'Window' and e or a, visible = true, kids = {} }
        return setmetatable(w, { __index = function(_, k)
            if k == 'setText' then return function(s, t) assert(type(t) == 'string'); s.text = t end end
            if k == 'getText' then return function(s) return s.text or '' end end
            if k == 'setVisible' then return function(s, v) s.visible = v end end
            if k == 'setBounds' then return function(s, x, y, wd, h) s.box = { x, y, wd, h } end end
            if k == 'insertWidget' then return function(s, kid) s.kids[#s.kids + 1] = kid end end
            if k == 'addHotKeyCallback' then return function(s, key, fn) s.hotkeys = s.hotkeys or {}; s.hotkeys[key] = fn end end
            if k == 'addChangeCallback' then return function(s, fn) s.click = fn end end
            if type(k) == 'string' and k:match('^%l+%u') then return function() end end
        end })
    end }
end
for _, k in ipairs({ 'Window', 'Panel', 'Static', 'EditBox', 'Button' }) do package.preload[k] = function() return widget(k) end end
package.preload.Skin = function() return setmetatable({}, { __index = function() return function() return {} end end }) end
local U = require('armatak_dl_ui')

-- ---------------------------------------------------------------- texts
local body, tab = U.help_lines(nil)
check('no status', tab == 'HELP' and has(body, 'no news'), body)
body, tab = U.help_lines({ current = '0.9.0', latest = '', checked = 5, auto = true })
check('newest', tab == 'HELP' and has(body, 'gateway 0.9.0') and has(body, 'No newer version'), body)
body, tab = U.help_lines({ current = '0.9.0', latest = '0.10.0', signed = true })
check('new version', tab == 'HELP (!)' and has(body, 'New version: 0.10.0'), body)
body, tab = U.help_lines({ current = '0.9.0', latest = '0.10.0', signed = false })
check('unsigned version', tab == 'HELP (!)' and has(body, 'Do not install') and not has(body, 'New version'), body)
body, tab = U.help_lines({ current = '0.9.0', latest = '', crash = true })
check('crash', tab == 'HELP (!)' and has(body, 'crashed'), body)
body, tab = U.help_lines({ current = '0.9.0', latest = '0.10.0', signed = true, omm = true, auto = true })
check('OMM install', tab == 'HELP' and has(body, 'Open Mod Manager') and not has(body, '0.10.0') and not has(body, 'Start menu'), body)
body, tab = U.help_lines({ current = '0.9.0', omm = true, crash = true })
check('OMM install, crash', tab == 'HELP (!)' and has(body, 'REPORT A BUG'), body)
check('check is off', has(U.help_lines({ auto = false }), 'off'))
check('odd values', pcall(U.help_lines, { current = {}, latest = 5, checked = 'x', crash = 'no' }))

-- ---------------------------------------------------------------- the hook
local files, ran, hidden, logged, now, cb = {}, {}, {}, {}, 10, nil
local realOpen = io.open
local WD = 'X:\\Saved Games\\DCS\\'
local STATUS, TOOLS = WD .. 'ArmaTAK-Gateway\\status.json', WD .. 'Mods\\tech\\ArmaTAK-SADL\\Gateway-Tools.ps1'
io.open = function(p, m)
    if tostring(p):sub(1, 3) ~= 'X:\\' then return realOpen(p, m) end
    local s = files[p]
    if not s then return nil, p .. ': No such file' end
    return { read = function() return s end, close = function() end }
end
os.execute = function(c) ran[#ran + 1] = c; return 0 end
os.rename = function(a, b) files[b], files[a] = files[a], nil; return true end
os.remove = function(p) files[p] = nil; return true end
package.preload.lfs = function() return { writedir = function() return WD end } end
package.preload.log = function() return { ERROR = 'E', INFO = 'I', WARNING = 'W', write = function(_, l, m) logged[#logged + 1] = l .. ' ' .. m end } end
package.preload.mul_chat = function() return {} end
DCS = { getRealTime = function() return now end, setUserCallbacks = function(c) cb = c end }
net = {}
local shared = { gateway = { run_hidden = function(c) hidden[#hidden + 1] = c; return 1 end } }
package.loaded.armatak_dl_shared = shared
files[STATUS] = '{"current":"0.8.0","latest":"0.9.0","signed":true}'     -- from the run before
files[TOOLS] = 'x'
local function load() assert(loadfile(root .. '/lua/armatak_dl_composer_hook.lua'))(); cb.onSimulationStart(); cb.onSimulationFrame() end
load()
local ui = shared.composer.ui()
check('one background run, no console', #hidden == 1 and #ran == 0 and has(hidden[1], '-WindowStyle Hidden') and has(hidden[1], '"' .. TOOLS .. '" -Background'), hidden[1])
now = 16; cb.onSimulationFrame()
check('an old status is not shown', has(ui.helpBox.text, 'no news') and files[STATUS .. '.seen'] ~= nil, ui.helpBox.text)
files[STATUS] = '{"current":"0.9.0","latest":"0.10.0","signed":true,"crash":false}'
now = 20; cb.onSimulationFrame()
check('news shown', has(ui.helpBox.text, 'New version: 0.10.0') and ui.tabHelp.text == 'HELP (!)' and has(ui.lines[1], '0.10.0 is out'), ui.helpBox.text)
local n = #ui.lines
now = 30; cb.onSimulationFrame()
check('news said once', #ui.lines == n)
load()
check('a later mission asks nothing and keeps the news', #hidden == 1 and has(shared.composer.ui().helpBox.text, '0.10.0'))

ui = shared.composer.ui()
ui.show(); ui.tabHelp.click()
check('tab', ui.helpPanel.visible and not ui.panel.visible and not ui.manPanel.visible and not ui.tgpPanel.visible and ui.tabHelp.text == '> HELP (!)')
ui.helpBug.click()
check('report button', ran[1] == 'start "" /min powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' .. TOOLS .. '" -Page report', ran[1])
check('note', has(ui.helpNote.text, 'outside DCS'), ui.helpNote.text)
ui.helpUpdates.click()
check('updates button', #ran == 2 and has(ran[2], '-Page updates'))
files[TOOLS] = nil
ui.helpBug.click()
check('tools missing', #ran == 2 and has(ui.helpNote.text, 'install the gateway again'))
ui.tabTgp.click()
-- the KLV button: the choice goes to the gateway and the button says it
local klvOn = false
shared.gateway.tgp_status = function() return { enabled = true, on = false, klv = { on = klvOn } } end
shared.gateway.tgp_klv = function(v) klvOn = v; return true end
ui.tabTgp.click()
check('KLV button off', ui.tgpKlv.text == 'KLV MARKER: OFF', ui.tgpKlv.text)
ui.tgpKlv.click()
check('KLV button on', klvOn == true and ui.tgpKlv.text == 'KLV MARKER: ON' and has(ui.tgpBox.text, 'KLV marker: on.'), ui.tgpKlv.text)
ui.tgpKlv.click()
check('KLV button off again', klvOn == false and ui.tgpKlv.text == 'KLV MARKER: OFF')
shared.gateway.tgp_status, shared.gateway.tgp_klv = nil, nil
check('other tab hides it', not ui.helpPanel.visible)
ui.tabHelp.click(); ui.hide()
check('hidden with the window', not ui.helpPanel.visible)

-- an older gateway DLL, or none: no run, no error, buttons still work
shared.gateway, shared.help_checked, shared.help_status = nil, nil, nil
load()
check('without the gateway', #hidden == 1 and has(shared.composer.ui().helpBox.text, 'no news'))
for _, l in ipairs(logged) do check('no errors logged', l:sub(1, 1) ~= 'E', l) end

-- ---------------------------------------------------------------- the first flight's message
local due = { enabled = true, gateway = true, in_aircraft = true }
check('welcome: due', U.welcome_due(due))
for k, v in pairs({ enabled = false, shown = true, gateway = false, in_aircraft = false, window_open = true }) do
    local s = { enabled = true, gateway = true, in_aircraft = true }
    s[k] = v
    check('welcome: not due, ' .. k, not U.welcome_due(s))
end
local l1, l2 = U.welcome_lines('Ctrl+Shift+G')
check('welcome: text', l1 == 'DCS Data Gateway is ready' and l2 == 'Press Ctrl+Shift+G to open it', l2)

local NOTE, CONFIG = WD .. 'Config\\ArmaTAK-SADL-welcome.txt', WD .. 'Config\\ArmaTAK-SADL.lua'
local canWrite, unit, category = true, nil, 'plane'
local mockOpen = io.open
io.open = function(p, m)
    if m ~= 'w' then return mockOpen(p, m) end
    if not canWrite then return nil, p .. ': denied' end
    return { write = function(_, s) files[p] = s end, close = function() end }
end
package.preload.dxgui = function() return { GetWindowSize = function() return 2560, 1440 end } end
DCS.UNIT_GROUPCATEGORY = 'category'
DCS.getPlayerUnit = function() return unit end
DCS.getUnitProperty = function(_, what) if what == 'category' then return category end end
local function step(t) now = t; cb.onSimulationFrame() end
local function fresh(gateway)
    shared.welcomed, shared.welcome = nil, nil
    shared.gateway = gateway and {} or nil
    files[NOTE], files[CONFIG] = nil, nil
    canWrite, unit, category = true, nil, 'plane'
    now = 100
    load()
end

fresh(true)
check('welcome: not before a slot', shared.welcome == nil and files[NOTE] == nil)
unit, category = '7', 'vehicle'
step(102)
check('welcome: not in a vehicle', shared.welcome == nil)
category = 'helicopter'
step(104)
local note = shared.welcome
check('welcome: shown in an aircraft, and noted', note and note.shown and note.window.visible and files[NOTE] ~= nil)
check('welcome: the configured hotkey', note.lines[2] == 'Press Ctrl+Shift+D to open it', note.lines[2])
check('welcome: takes no keys', note.window.hotkeys == nil)
step(118)
check('welcome: still there after 14 s', note.shown)
step(119.5)
check('welcome: gone after 15 s', not note.shown and note.window.visible == false)
shared.welcome = nil
step(130)
load(); step(140)
check('welcome: not on the next mission', shared.welcome == nil)
shared.welcomed = nil
load(); step(150)
check('welcome: not in the next DCS session either', shared.welcome == nil)

fresh(false)
unit = '7'
step(102)
check('welcome: never without the gateway', shared.welcome == nil and files[NOTE] == nil)
shared.gateway = {}
step(104)
check('welcome: once the gateway is there', shared.welcome and shared.welcome.shown)
shared.composer.ui().window.hotkeys['Ctrl+Shift+D']()
check('welcome: opening the window hides it', not shared.welcome.shown)

fresh(true)
unit = '7'
step(102)
cb.onSimulationStop()
check('welcome: mission stop hides it', shared.welcome and not shared.welcome.shown)

fresh(true)
files[CONFIG] = 'composer = { welcome = false }'
load(); unit = '7'; step(102)
check('welcome: turned off', shared.welcome == nil and files[NOTE] == nil)

fresh(true)
canWrite, unit = false, '7'
step(102)
check('welcome: shown though the note cannot be written', shared.welcome and shared.welcome.shown and files[NOTE] == nil)
step(120); shared.welcome = nil
load(); step(130)
check('welcome: once per DCS session without the note', shared.welcome == nil)

fresh(true)
local realWelcome = U.welcome
U.welcome = function() error('boom') end
unit = '7'
check('welcome: a failure breaks nothing', pcall(step, 102) and pcall(step, 104) and pcall(cb.onSimulationStop))
U.welcome = realWelcome

for _, p in ipairs({ ui.helpPanel, ui.tabs }) do
    for i, a in ipairs(p.kids) do
        local A = a.box
        check('inside', A[1] >= 0 and A[1] + A[3] <= 560 and A[2] + A[4] <= p.box[4], a.text)
        for j = i + 1, #p.kids do
            local B = p.kids[j].box
            check('no overlap', A[1] + A[3] <= B[1] or B[1] + B[3] <= A[1] or A[2] + A[4] <= B[2] or B[2] + B[4] <= A[2], a.text)
        end
    end
end

print(string.format('%d passed, %d failed', passed, failed))
if failed > 0 then error('tests failed') end
