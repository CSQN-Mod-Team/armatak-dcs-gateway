-- Tests armatak_l16.lua (marker text and refresh/expiry), plus the real
-- armatak_sadl.dll's l16_* functions failing cleanly outside DCS.
-- usage: lua_host.exe tests\test_l16.lua <repo-dir>
local root = arg[1] or '.'
package.path = root .. '\\lua\\?.lua;' .. package.path
package.cpath = root .. '\\out\\?.dll;' .. package.cpath
local L16 = require('armatak_l16')

local passed, failed = 0, 0
local function check(name, cond, detail)
    if cond then passed = passed + 1
    else failed = failed + 1; print('FAIL ' .. name .. (detail and (': ' .. tostring(detail)) or '')) end
end
local function eq(name, got, want) check(name, got == want, 'got [' .. tostring(got) .. '] want [' .. tostring(want) .. ']') end

-- the exact text that showed on the F/A-18C SA page on 2026-12-08, minus speed/alt
eq('track text', L16.track_text(7001, 41.75, 41.70, 20000),
   'TADIL J,23,7001,20000,0,41.7500000000,41.7000000000,0,0,0,0,0,0')
eq('track text default alt', L16.track_text(7002, -33.5, 151.25),
   'TADIL J,23,7002,0,0,-33.5000000000,151.2500000000,0,0,0,0,0,0')

local mk = L16.markers{ refresh_s = 10, life_s = 60, tn_base = 7000, max = 3 }
eq('first tn', mk:add('a', 1, 2, 100, 0), 7000)
eq('second tn', mk:add('b', 3, 4, 0, 0), 7001)
eq('same id keeps tn', mk:add('a', 1.5, 2.5, 0, 1), 7000)
local d = mk:due(1)
eq('both due at once', #d, 2)
eq('due sorted by tn', d[1].tn, 7000)
check('due text moved', d[1].text:find('1.5000000000,2.5000000000', 1, true) ~= nil, d[1].text)
eq('nothing due before refresh', #mk:due(5), 0)
eq('due after refresh', #mk:due(11.5), 2)
mk:drop('b')
eq('dropped', mk:count(), 1)
eq('expired after life', #mk:due(100), 0)
eq('expired removed', mk:count(), 0)

local mk2 = L16.markers{ tn_base = 10, max = 2 }
mk2:add('x', 0, 0, 0, 0); mk2:add('y', 0, 0, 0, 0)
eq('tn wraps and replaces', mk2:add('z', 0, 0, 0, 0), 10)
check('x replaced by z', mk2.list.x == nil and mk2.list.z ~= nil)
eq('count after wrap', mk2:count(), 2)

local mk3 = L16.markers{ refresh_s = 0 }
mk3:add('once', 0, 0, 0, 0)
eq('refresh 0: sent once', #mk3:due(0), 1)
eq('refresh 0: not again', #mk3:due(100), 0)

check('supported hornet', L16.supported('FA18C.dll'))
check('supported viper', L16.supported('F16C.dll'))
check('not the A-10', not L16.supported('Cockpit_A10C_2.dll'))

-- the real DLL outside DCS: no wRadio.dll, nothing seen
-- a message without an id still gets a marker (list[nil] used to raise)
local mkn = L16.markers{}
local tnn, mrec = mkn:add(nil, 1, 2, 3, 0)
check('marker without id', tnn == 7000 and mrec and mrec.lat == 1 and mkn:count() == 1)
mrec.sent = 5
check('add returns the stored marker', mkn.list['(no id)'].sent == 5)

local okN, N = pcall(require, 'armatak_sadl')
if okN then
    local r, e = N.l16_hook()
    check('l16_hook outside DCS fails cleanly', r == nil and e == 'wRadio.dll not loaded', e)
    eq('l16_state empty', N.l16_state(), nil)
    local ok, err = N.l16_inject('TADIL J,23,1,0,0,1,1,0,0,0,0,0,0')
    check('l16_inject with nothing seen', ok == nil and err == 'no Link 16 communicator seen yet', err)
    N.l16_reset()
else
    print('skip DLL checks: ' .. tostring(N))
end

print(string.format('test_l16: %d passed, %d failed', passed, failed))
if failed > 0 then os.exit(1) end
