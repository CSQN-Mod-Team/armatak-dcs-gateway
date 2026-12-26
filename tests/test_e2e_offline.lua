-- Offline end-to-end: the real hook + real armatak_sadl.dll, with only DCS's
-- own APIs mocked. Run it, then point tests\fake_bridge.py at 127.0.0.1:17200.
-- Outside DCS there is no A-10C cockpit, so every request must come back as
-- cas_status "rejected" with reason "no SADL: ...".
-- usage: lua_host.exe tests\test_e2e_offline.lua <repo-dir> [seconds]
local root = arg[1] or '.'
local seconds = tonumber(arg[2] or '15')
package.cpath = root .. '\\out\\?.dll;' .. package.cpath
package.path = root .. '\\lua\\?.lua;' .. package.path

local callbacks
local t0 = os.clock()
DCS = {
    getRealTime = function() return os.clock() - t0 end,
    getPlayerUnit = function() return '1' end,
    getUnitProperty = function() return 'Hog 1-1' end,
    UNIT_NAME = 3,
    setUserCallbacks = function(t) callbacks = t end,
}
package.preload['lfs'] = function() return { writedir = function() return root .. '\\tests\\fake_writedir\\' end,
    currentdir = function() return root end, dir = function() return function() end end } end
package.preload['log'] = function() return { INFO = 1, ERROR = 2, write = function(_, _, m) print('log: ' .. m) end } end

dofile(root .. '\\lua\\armatak_sadl_hook.lua')
assert(callbacks, 'hook did not register callbacks')
callbacks.onSimulationStart()
print('gateway running for ' .. seconds .. ' s')
local last = 0
while os.clock() - t0 < seconds do
    local t = os.clock() - t0
    if t - last >= 0.02 then last = t; callbacks.onSimulationFrame() end
end
callbacks.onSimulationStop()
print('gateway stopped')
