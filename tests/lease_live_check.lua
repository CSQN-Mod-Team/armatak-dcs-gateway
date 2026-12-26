-- Live check of the CloudTAK lease request (armatak_tgp_lease.lua) with the
-- real armatak_sadl.dll and the real curl.exe, outside DCS.
-- usage: lua_host.exe tests\lease_live_check.lua <repo-dir> <https://cloudtak-server> [token-file]
-- Without a token file it sends a made-up token and passes when the server
-- refuses it (that proves curl, TLS, the request and the answer handling).
-- With one (a text file holding an API token) it passes when a lease is
-- granted, then asks again and passes when the kept lease is used.
-- It writes under <repo-dir>\out\lease-check\ only.
local root, url, tokenFile = arg[1] or '.', arg[2], arg[3]
if not url then print('usage: lease_live_check.lua <repo-dir> <https://cloudtak-server> [token-file]'); os.exit(2) end
package.path = root .. '\\lua\\?.lua;' .. package.path
package.cpath = root .. '\\out\\?.dll;' .. package.cpath
local N = require('armatak_sadl')
local LS = require('armatak_tgp_lease')
local F = require('armatak_sadl_format')

local token = 'etl.not-a-real-token'
if tokenFile then
    local f = assert(io.open(tokenFile, 'rb'))
    token = f:read('*a'):gsub('^\239\187\191', ''):match('^%s*(.-)%s*$')
    f:close()
end
local dir = root .. '\\out\\lease-check\\'
os.execute('mkdir "' .. dir .. 'Config" "' .. dir .. 'Logs" >nul 2>nul')
local function sleep(ms) local t = os.clock() + ms / 1000; while os.clock() < t do end end
local function run(label)
    local l = LS.new({ url = url, token = token, name = 'DCS TGP lease check' },
                     { native = N, log = function(s) print('  log: ' .. s) end, dir = dir, decode = F.json_decode, encode = F.json_encode })
    local t0 = os.clock()
    while os.clock() - t0 < 40 do
        local m, why = l:get(os.clock(), { player = 'check' })
        if m then
            print(label .. ': lease on ' .. m.host .. ', path ' .. m.path:sub(1, 8) .. '..., ' .. string.format('%.1f', l:status().hours_left or -1) .. ' h left')
            return true, l
        end
        if l.state == 'failed' or l.bad then print(label .. ': ' .. tostring(why)); return false, l, why end
        sleep(100)
    end
    print(label .. ': timed out')
    return false, l, 'timed out'
end

local ok, l, why = run('first')
if not tokenFile then
    local good = (not ok) and tostring(why):find('refused the API token', 1, true) ~= nil
    print(good and 'PASS: the server refused the made-up token' or 'FAIL: expected a refused token')
    os.exit(good and 0 or 1)
end
if not ok then print('FAIL: no lease'); os.exit(1) end
local first = l.lease.path
local ok2, l2 = run('again')
local good = ok2 and l2.lease.path == first
print(good and 'PASS: lease granted and the kept lease used again' or 'FAIL: the kept lease was not used')
os.exit(good and 0 or 1)
