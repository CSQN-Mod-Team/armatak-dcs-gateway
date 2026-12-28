-- Tests the real armatak_sadl.dll outside DCS: UDP loopback, queueing, and
-- safe failure of the SADL calls when no A-10C cockpit is loaded.
-- usage: lua_host.exe tests\test_native.lua <repo-dir>
local root = arg[1] or '.'
package.cpath = root .. '\\out\\?.dll;' .. package.cpath
local N = require('armatak_sadl')

local passed, failed = 0, 0
local function check(name, cond, detail)
    if cond then passed = passed + 1
    else failed = failed + 1; print('FAIL ' .. name .. (detail and (': ' .. tostring(detail)) or '')) end
end
local function sleep(ms) local t = os.clock() + ms / 1000; while os.clock() < t do end end

check('open log', N.open_log(root .. '\\out\\test_native.log'))
check('version', N.version():match('^armatak_sadl') ~= nil)

local port = 17299
check('start', N.start('127.0.0.1', port))
check('start twice is ok', N.start('127.0.0.1', port))
check('send 1', N.send('127.0.0.1', port, 'hello'))
check('send 2', N.send('127.0.0.1', port, string.rep('x', 9000)))
local got = {}
for _ = 1, 20 do
    for _, d in ipairs(N.poll()) do got[#got + 1] = d end
    if #got >= 2 then break end
    sleep(50)
end
check('received 2', #got == 2, #got)
check('payload 1', got[1] and got[1].data == 'hello')
check('payload 2 size', got[2] and #got[2].data == 9000)
check('from address', got[1] and got[1].from:match('^127%.0%.0%.1:%d+$') ~= nil, got[1] and got[1].from)
check('queue drained', #N.poll() == 0)

-- queue cap: flood 300, expect at most 256 kept, newest last
for i = 1, 300 do N.send('127.0.0.1', port, tostring(i)) end
sleep(300)
local q = N.poll()
check('queue capped', #q <= 256 and #q > 0, #q)
check('newest kept', q[#q] and q[#q].data == '300', q[#q] and q[#q].data)

-- outside DCS these must fail cleanly, not crash
local ok, why = N.find_sadl()
check('find_sadl fails cleanly', ok == nil and type(why) == 'string', why)
local ok2, why2 = N.inject('J28.2,1,2,x//')
check('inject without SADL fails cleanly', ok2 == nil and why2 == 'no SADL', why2)
check('state nil without SADL', N.state() == nil)
local ok3, why3 = N.hook_wilco()
check('hook_wilco fails cleanly', ok3 == nil and type(why3) == 'string', why3)
check('no wilco events', #N.wilco_events() == 0)
local ok4, why4 = N.send('not-an-ip', 1, 'x')
check('bad address rejected', ok4 == nil, why4)

-- the clock the hook times its own work with: microseconds, steady, fine
local t1 = N.now_us and N.now_us()
check('clock: a number of microseconds', type(t1) == 'number' and t1 > 0, t1)
sleep(50)
local t2 = N.now_us and N.now_us()
check('clock: 50 ms later it reads 50 ms more', t1 and t2 and t2 - t1 >= 45000 and t2 - t1 < 500000, t1 and t2 and (t2 - t1))
local back, step, last = false, math.huge, t2 or 0
for _ = 1, 10000 do
    local t = N.now_us and N.now_us() or 0
    if t < last then back = true end
    if t > last and t - last < step then step = t - last end
    last = t
end
check('clock: never goes backwards', not back)
check('clock: steps well under a millisecond', step < 100, step)

-- proc_quit: presses 'q' in the child, never waits, and ends a child that stays
local function wait_end(id, ms)
    local t = os.clock() + ms / 1000
    while os.clock() < t do
        local alive, code = N.proc_alive(id)
        if not alive then return true, code end
        sleep(20)
    end
    return false
end
local function ms_of(f) local t = N.now_us(); local r = f(); return (N.now_us() - t) / 1000, r end
local kid = N.proc_start('powershell -NoProfile -Command "exit [Console]::In.Read()"', '', 'normal', true)
check('quit: child with keys starts', kid ~= nil)
sleep(300)
check('quit: child waits for a key', kid and N.proc_alive(kid) == true)
local took, asked = ms_of(function() return N.proc_quit(kid, 20000) end)
check('quit: asked, without waiting', asked == true and took < 100, took)
local ended, code = wait_end(kid, 15000)
check("quit: the child read 'q' and ended by itself", ended and code == 113, code)
kid = N.proc_start('ping -n 30 127.0.0.1', '', 'normal', true)
check('quit: a child that ignores keys is asked too', kid and N.proc_quit(kid, 500) == true)
ended, code = wait_end(kid, 5000)
check('quit: and ended after the grace', ended and code == 1000, code)
kid = N.proc_start('ping -n 30 127.0.0.1', '', 'normal')
check('quit: refused without keys', kid and N.proc_quit(kid, 500) == false and N.proc_alive(kid) == true)
check('stop: ends it at once', kid and N.proc_stop(kid) == true and not N.proc_alive(kid))
check('quit: unknown child', N.proc_quit(99999) == false)

N.release()
N.stop()
check('restart after stop', N.start('127.0.0.1', port))
N.stop()

-- KLV's clock and IDs
local us = N.utc_us and N.utc_us() or 0
check('utc_us is the PC clock in microseconds', math.abs(us / 1e6 - os.time()) < 2, us)
local a, b = N.uuid and N.uuid(), N.uuid and N.uuid()
check('uuid: 16 random bytes, version 4', type(a) == 'string' and #a == 16 and a ~= b
    and math.floor(a:byte(7) / 16) == 4 and math.floor(a:byte(9) / 64) == 2)

print(string.format('%d passed, %d failed', passed, failed))
if failed > 0 then error('tests failed') end
