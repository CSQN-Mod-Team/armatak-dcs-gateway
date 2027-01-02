-- CloudTAK video lease for the TGP stream (armatak_tgp_lease.lua): the curl
-- request, the answer handling, keeping / checking / renewing the lease and
-- the streamer waiting for it, against a mocked native module, file system
-- and clock. Pure Lua: runs under lua_host.exe or any Lua 5.1.
-- usage: lua_host.exe tests\test_tgp_lease.lua <repo-dir>
local root = arg[1] or '.'
package.path = root .. '/lua/?.lua;' .. root .. '\\lua\\?.lua;' .. package.path
local LS = require('armatak_tgp_lease')
local TV = require('armatak_tgp_video')
local F = require('armatak_sadl_format')
local U = require('armatak_dl_ui')

local passed, failed = 0, 0
local function check(name, cond, detail)
    if cond then passed = passed + 1
    else failed = failed + 1; print('FAIL ' .. name .. (detail ~= nil and (': ' .. tostring(detail)) or '')) end
end
local function has(s, sub) return type(s) == 'string' and s:find(sub, 1, true) ~= nil end

-- ---------------------------------------------------------------- helpers
check('server ok', select(1, LS.server('https://map.example.com/')) == 'https://map.example.com'
    and select(2, LS.server('https://map.example.com:8443')) == 'map.example.com')
check('server bad', LS.server('map.example.com') == nil and LS.server('https://a b') == nil and LS.server(nil) == nil
    and LS.server('https://h/api') == nil and LS.server('https://u@h') == nil)
check('time Z', LS.parse_time('1970-01-02T00:00:00.000Z') == 86400)
check('time 2026', LS.parse_time('2026-12-23T02:10:00.123Z') == 1797991800, LS.parse_time('2026-12-23T02:10:00.123Z'))
check('time postgres', LS.parse_time('2026-12-23 02:10:00.5+00') == 1797991800)
check('time offset', LS.parse_time('2026-12-22T22:10:00-04:00') == 1797991800 and LS.parse_time('2026-12-23T04:10:00+0200') == 1797991800)
check('time leap day', LS.parse_time('2028-02-29T00:00:00Z') == LS.parse_time('2028-03-01T00:00:00Z') - 86400)
check('time junk', LS.parse_time('soon') == nil and LS.parse_time(nil) == nil and LS.parse_time('2026-12-23T02:10:00 nope') == nil)

local cc = LS.curl_config({ method = 'POST', url = 'https://h/api/video/lease', token = 'etl.abc', body = '{"name":"a \\"b\\""}',
                            out = 'C:\\Users\\x y\\reply.json', timeout_s = 20 })
check('curl url', has(cc, 'url = "https://h/api/video/lease"\n') and has(cc, 'request = "POST"\n'))
check('curl bearer', has(cc, 'header = "Authorization: Bearer etl.abc"\n'))
check('curl body escaped', has(cc, 'data = "{\\"name\\":\\"a \\\\\\"b\\\\\\"\\"}"\n'), cc)
check('curl out escaped', has(cc, 'output = "C:\\\\Users\\\\x y\\\\reply.json"\n'), cc)
check('curl code', has(cc, 'write-out = "\\nHTTP %{http_code}\\n"') and has(cc, 'max-time = 20\n') and has(cc, 'silent\n'))
check('curl GET has no body', not has(LS.curl_config({ url = 'https://h/x', token = 't', out = 'o' }), 'data ='))

-- ---------------------------------------------------------------- mocks
local files, procs, nextId, logs, clock = {}, {}, 1, {}, 1797977400   -- 2026-12-22T22:10:00Z
local server = nil   -- function(cfg text) -> exit code, http, body | nil (curl keeps running)
local function log(s) logs[#logs + 1] = s end
local native = {
    proc_start = function(cmd, logp)
        if procs.fail_start then return nil, 'CreateProcess failed (2)' end
        local id = nextId; nextId = nextId + 1
        local cfgPath = cmd:match('%-K (%S+)$')
        procs[id] = { cmd = cmd, cfg = files[cfgPath], status = logp, alive = true }
        return id, 5000 + id
    end,
    proc_alive = function(id)
        local c = procs[id]
        if c.alive and server then
            local code, http, body = server(c.cfg)
            if code then
                c.alive, c.code = false, code
                local out = c.cfg:match('output = "(.-)"\n'):gsub('\\\\', '\\')
                if body then files[out] = body end
                files[c.status] = (code ~= 0 and 'curl: (6) Could not resolve host: map.example.com\n' or '')
                    .. '\nHTTP ' .. string.format('%03d', http or 0) .. '\n'
            end
        end
        if c.alive then return true end
        return false, c.code
    end,
    proc_stop = function(id) procs[id].alive = false; procs[id].stopped = true; return true end,
}
local deps = { native = native, log = log, dir = 'W\\', decode = F.json_decode, encode = F.json_encode,
               time = function() return clock end, read = function(p) return files[p] end,
               write = function(p, s) files[p] = s; return true end, remove = function(p) files[p] = nil; return true end }
local LEASE = 'W\\Config\\ArmaTAK-TGP-lease.json'
local CFG = 'W\\Logs\\ArmaTAK-TGP-lease-curl.cfg'
local function lease_json(over)
    local t = { id = 41, name = 'DCS TGP Rob', path = '0f8fad5b-d9cb-469f-a165-70867728950e', expiration = '2026-12-23T22:10:00.000Z',
                stream_user = F.null, stream_pass = F.null, read_user = F.null, read_pass = F.null, username = 'rob@example.com' }
    for k, v in pairs(over or {}) do t[k] = v end
    return F.json_encode(t)
end

-- ---------------------------------------------------------------- settings problems
local function bad(o) return LS.new(o, deps):get(0, {}) end
check('needs url', has(select(2, bad({ token = 'etl.x' })), 'cloudtak.url'))
check('needs token', has(select(2, bad({ url = 'https://map.example.com' })), 'cloudtak.token'))
check('token with a quote', has(select(2, bad({ url = 'https://map.example.com', token = 'a"b' })), 'space or quote'))
check('bad settings start nothing', nextId == 1)
check('bad settings status', LS.new({ token = 'x' }, deps):status().state == 'off')

-- ---------------------------------------------------------------- a new lease
local l = LS.new({ url = 'https://map.example.com/', token = ' etl.SECRET ' }, deps)
check('status idle', l:status().state == 'idle' and l:status().host == 'map.example.com')
local m, why = l:get(10, { player = 'Rob "Hog"' })
check('asks', m == nil and has(why, 'asking CloudTAK') and l:status().state == 'busy', why)
local p1 = procs[1]
check('curl command', p1 and p1.cmd == 'curl.exe -q -K ' .. CFG and p1.status == 'W\\Logs\\ArmaTAK-TGP-lease-status.txt', p1 and p1.cmd)
check('POST lease', has(p1.cfg, 'url = "https://map.example.com/api/video/lease"') and has(p1.cfg, 'request = "POST"'))
check('token trimmed, in the file only', has(p1.cfg, 'Bearer etl.SECRET"') and not has(p1.cmd, 'SECRET'))
local sent = F.json_decode((p1.cfg:match('data = "(.-)"\n'):gsub('\\(.)', '%1')))
check('24 h', sent.duration == 86400 and sent.permanent == false and sent.ephemeral == false, sent.duration)
check('name from player', sent.name == 'DCS TGP Rob Hog', sent.name)
check('plain lease', sent.secure == false and sent.share == false and sent.publish == false and sent.channel == nil
    and sent.source_type == 'fixedwing')
m, why = l:get(11, {})
check('still waiting', m == nil and has(why, 'asking CloudTAK') and nextId == 2)
server = function() return 0, 200, lease_json() end
m, why = l:get(12, {})
check('granted', m and m.host == 'map.example.com' and m.path == '0f8fad5b-d9cb-469f-a165-70867728950e', why)
check('no logins on a plain lease', m and m.publish_user == nil and m.read_user == nil)
check('token file removed', files[CFG] == nil and files['W\\Logs\\ArmaTAK-TGP-lease-reply.json'] == nil
    and files['W\\Logs\\ArmaTAK-TGP-lease-status.txt'] == nil)
check('lease kept', has(files[LEASE], '0f8fad5b') and has(files[LEASE], '"server":"https://map.example.com"'), files[LEASE])
check('token not kept or logged', not has(files[LEASE], 'SECRET') and not has(table.concat(logs, '\n'), 'SECRET'))
check('status ready', l:status().state == 'ready' and math.abs(l:status().hours_left - 24) < 0.01 and l:status().name == 'DCS TGP Rob')
check('logged', has(logs[#logs], 'lease granted') and has(logs[#logs], '24.0 h left'), logs[#logs])
m = l:get(13, {})
check('ready: no more requests', m and nextId == 2)

-- ---------------------------------------------------------------- next DCS run: kept lease, checked once
clock = clock + 3600
local l2 = LS.new({ url = 'https://map.example.com', token = 'etl.SECRET' }, deps)
server = nil
m, why = l2:get(0, {})
check('checks the kept lease', m == nil and has(why, 'checking') and has(procs[2].cfg, 'request = "GET"')
    and has(procs[2].cfg, 'url = "https://map.example.com/api/video/lease/0f8fad5b-d9cb-469f-a165-70867728950e"'), procs[2] and procs[2].cfg)
server = function() return 0, 200, lease_json({ read_user = 'r', read_pass = 'rp', stream_user = 'w', stream_pass = 'wp' }) end
m = l2:get(1, {})
check('kept lease used', m and m.path == '0f8fad5b-d9cb-469f-a165-70867728950e' and nextId == 3)
check('logins from the server', m and m.publish_user == 'w' and m.publish_pass == 'wp' and m.read_user == 'r' and m.read_pass == 'rp')
check('about 23 h left', math.abs(l2:status().hours_left - 23) < 0.01, l2:status().hours_left)

-- deleted on the server -> a new one
local l3 = LS.new({ url = 'https://map.example.com', token = 'etl.SECRET', hours = 12, name = 'Pod', secure = true,
                    channel = 'Blue', share = true }, deps)
server = function(cfg)
    if has(cfg, 'request = "GET"') then return 0, 404, '{"status":404,"message":"video_lease not found"}' end
    return 0, 200, lease_json({ id = 42, path = 'aaaaaaaa-0000-4000-8000-000000000001', name = 'Pod', expiration = '2026-12-23T11:10:00Z' })
end
m = l3:get(0, {})
m, why = l3:get(1, {})
check('gone: asks for a new one', m == nil and has(why, 'asking') and has(procs[nextId - 1].cfg, 'request = "POST"'), why)
sent = F.json_decode((procs[nextId - 1].cfg:match('data = "(.-)"\n'):gsub('\\(.)', '%1')))
check('options sent', sent.duration == 43200 and sent.name == 'Pod' and sent.secure == true and sent.channel == 'Blue' and sent.share == true)
m = l3:get(2, {})
check('new lease replaces the kept one', m and m.path == 'aaaaaaaa-0000-4000-8000-000000000001' and has(files[LEASE], 'aaaaaaaa'))

-- another server's kept lease is not used
local l4 = LS.new({ url = 'https://other.example.com', token = 't' }, deps)
server = nil
l4:get(0, {})
check('other server: new lease', has(procs[nextId - 1].cfg, 'url = "https://other.example.com/api/video/lease"')
    and has(procs[nextId - 1].cfg, 'request = "POST"'))

-- ---------------------------------------------------------------- running out
files[LEASE] = F.json_encode({ server = 'https://map.example.com', id = 7, path = 'bbbbbbbb-0000-4000-8000-000000000002', expires = clock + 1800 })
local l5 = LS.new({ url = 'https://map.example.com', token = 't' }, deps)
l5:get(0, {})
check('under renew_min: new lease, no check', has(procs[nextId - 1].cfg, 'request = "POST"'))
server = function() return 0, 200, lease_json({ expiration = '2026-12-23T23:10:00Z' }) end
check('renewed', l5:get(1, {}) ~= nil)
clock = clock + 23.5 * 3600
local before = nextId
m, why = l5:get(2, {})
check('ready lease runs low: asks again', m == nil and nextId == before + 1 and has(why, 'asking'), why)
clock = clock - 23.5 * 3600
-- a permanent lease (an admin's) never runs out
files[LEASE] = nil
local l6 = LS.new({ url = 'https://map.example.com', token = 't' }, deps)
server = function() return 0, 200, lease_json({ expiration = F.null }) end
l6:get(0, {})
m = l6:get(1, {})
check('permanent lease', m and l6:status().hours_left == nil and has(logs[#logs], 'no expiry'), logs[#logs])

-- a lease no longer than renew_min (hours = 1) was asked for again at once, over and over:
-- 120 of them in a minute. Nor one that looks past already (a wrong PC clock).
do
    local function iso(t) return os.date('!%Y-%m-%dT%H:%M:%SZ', t) end
    local function asks(opts, expires)
        files[LEASE] = nil
        server = function() return 0, 200, lease_json({ expiration = iso(expires) }) end
        local ls = LS.new(opts, deps)
        ls:get(0, {})
        ls:get(1, {})
        local n, got = nextId, nil
        for i = 2, 30 do got = ls:get(i, {}) end
        return nextId - n, got, ls
    end
    local extra, got = asks({ url = 'https://map.example.com', token = 't', hours = 1 }, clock + 3600)
    check('a one hour lease is used, not asked for again', extra == 0 and got, extra)
    local ls
    extra, got, ls = asks({ url = 'https://map.example.com', token = 't' }, clock - 60)
    check('nor one that looks expired already', extra == 0 and got, extra)
    clock = clock + 601
    server = nil
    local n = nextId
    ls:get(31, {})
    check('ten minutes on, it is asked for again', nextId == n + 1, nextId - n)
    clock = clock - 601
    ls:abandon()
end

-- ---------------------------------------------------------------- failures
files[LEASE] = nil
local l7 = LS.new({ url = 'https://map.example.com', token = 'etl.BAD', retry_s = 30 }, deps)
server = function() return 0, 401, '{"status":401,"message":"Invalid Token"}' end
l7:get(0, {})
m, why = l7:get(1, {})
check('401 names the token setting', m == nil and has(why, 'refused the API token') and has(why, 'Invalid Token')
    and not has(why, 'etl.BAD') and l7:status().state == 'failed', why)
before = nextId
l7:get(20, {})
check('waits before retrying', nextId == before)
l7:get(32, {})
check('retries after retry_s', nextId == before + 1)
server = function() return 0, 400, '{"status":400,"message":"Only Administrators can request a lease > 24 hours"}' end
m, why = l7:get(33, {})
check('server message shown', has(why, 'Only Administrators'), why)
l7:retry()
before = nextId
l7:get(34, {})
check('retry() tries at once', nextId == before + 1)
server = function() return 6, 0, nil end
m, why = l7:get(35, {})
check('no network', has(why, 'cannot reach map.example.com') and has(why, 'Could not resolve host'), why)
check('token file removed after a failure', files[CFG] == nil)
l7:retry()
server = function() return 0, 200, '<html>proxy</html>' end
l7:get(36, {})
m, why = l7:get(37, {})
check('not JSON', has(why, 'without a usable lease path'), why)
l7:retry()
server = function() return 0, 200, lease_json({ path = 'a/b?c' }) end
l7:get(38, {})
m, why = l7:get(39, {})
check('odd path refused', m == nil and has(why, 'usable lease path'), why)
l7:retry()
server = nil
l7:get(40, {})
local hung = nextId - 1
m, why = l7:get(60, {})
check('slow answer: still waiting', m == nil and procs[hung].alive)
m, why = l7:get(71, {})
check('hung curl stopped', has(why, 'did not answer') and procs[hung].stopped and files[CFG] == nil, why)
l7:retry()
procs.fail_start = true
m, why = l7:get(72, {})
check('curl missing', has(why, 'curl did not start') and files[CFG] == nil, why)
procs.fail_start = nil

-- ---------------------------------------------------------------- files that hold secrets
do
    local OUT, ST = 'W\\Logs\\ArmaTAK-TGP-lease-reply.json', 'W\\Logs\\ArmaTAK-TGP-lease-status.txt'
    files[CFG], files[OUT], files[ST] = 'token', 'passwords', 'HTTP 200'
    local la = LS.new({ url = 'https://map.example.com', token = 'etl.x' }, deps)
    check('left by an ended run: removed at load', files[CFG] == nil and files[OUT] == nil and files[ST] == nil)
    server, files[LEASE] = nil, nil
    la:get(80, {})
    local busy = nextId - 1
    files[OUT] = 'half an answer'
    la:abandon()
    check('abandon: curl stopped, files gone', procs[busy].stopped and files[CFG] == nil and files[OUT] == nil
        and la:status().state == 'idle')
    la:abandon()
    la:get(81, {})
    check('and it asks again later', nextId == busy + 2 and la:status().state == 'busy')
    la:abandon()
end
hung = nextId - 1

-- ---------------------------------------------------------------- the streamer waits for the lease
files[LEASE] = nil
server = nil
local dirs = { writedir = 'W\\', time = deps.time, lease_read = deps.read, lease_write = deps.write, lease_remove = deps.remove,
               player = function() return 'Rob' end,
               outputs = function() return { { idx = 0, x = 0, y = 0, w = 1920, h = 1080 } } end }
local s = TV.new({ region = { x = 0, y = 0, w = 600, h = 600 }, mediamtx = { srt_port = 9000 },
                   cloudtak = { url = 'https://map.example.com', token = 'etl.SECRET' } }, native, log, dirs)
check('streamer has a lease keeper', s.lease ~= nil)
s:tick(0, 'A-10C_2', 'Hog11')
check('nothing before START', nextId == hung + 1 and not s:running())
local st = s:status(0, 'A-10C_2', 'Hog11')
check('status before START', st.lease and st.lease.state == 'idle' and st.url == nil, st.url)
check('tab before START', has(select(3, U.tgp_lines(st)), 'asked for from map.example.com when you press START STREAM'), select(3, U.tgp_lines(st)))
s:set_on(true)
s:tick(1, 'A-10C_2', 'Hog11')
local req = procs[nextId - 1]
check('START asks for the lease', has(req.cmd, 'curl.exe') and has(req.cfg, 'request = "POST"') and not s:running(), req.cmd)
check('lease named after the player', has(req.cfg, 'DCS TGP Rob'))
st = s:status(1, 'A-10C_2', 'Hog11')
local btn, state, body = U.tgp_lines(st)
check('tab while asking', btn == 'STOP STREAM' and state == 'GETTING LEASE' and has(body, 'asking CloudTAK for a video lease'), state .. ' / ' .. body)
check('not dead while asking', not s.dead)
s:set_on(false)
check('STOP while asking drops the request', procs[nextId - 1].stopped and files[CFG] == nil and s.lease:status().state == 'idle')
s:set_on(true)
s:tick(1, 'A-10C_2', 'Hog11')
req = procs[nextId - 1]
s:tick(1.5, 'F-5E-3', 'Tiger1')
check('a jet without a pod drops it too', req.stopped and files[CFG] == nil)
s:tick(1.6, 'A-10C_2', 'Hog11')
req = procs[nextId - 1]
server = function() return 0, 200, lease_json() end
s:tick(2, 'A-10C_2', 'Hog11')
check('stream starts on the lease', s:running() and has(procs[s.id].cmd,
    'srt://map.example.com:9000?streamid=publish:0f8fad5b-d9cb-469f-a165-70867728950e&'), s.id and procs[s.id].cmd)
st = s:status(4, 'A-10C_2', 'Hog11')
btn, state, body = U.tgp_lines(st)
check('tab while streaming', has(state, 'STREAMING') and has(body, 'rtsp://map.example.com:8554/0f8fad5b-d9cb-469f-a165-70867728950e')
    and has(body, 'CloudTAK lease: "DCS TGP Rob", 23.0 h left on map.example.com.'), body)
check('detail advertises the lease', has(s:detail({ unit = 'Hog11', lat = 42, lon = 42, alt_m = 3000 }, nil),
    'url="rtsp://map.example.com:8554/0f8fad5b-d9cb-469f-a165-70867728950e"'))
-- STOP / START again: same lease, no new request
before = nextId
s:set_on(false); s:set_on(true)
s:tick(5, 'A-10C_2', 'Hog11')
check('START again reuses the lease', s:running() and nextId == before + 1 and has(procs[s.id].cmd, '0f8fad5b'))
s:stop('x')
-- a refused token shows in the tab and START retries
files[LEASE] = nil
local s2 = TV.new({ region = { x = 0, y = 0, w = 600, h = 600 }, autostart = true,
                    cloudtak = { url = 'https://map.example.com', token = 'etl.BAD' } }, native, log, dirs)
server = function() return 0, 401, '{"status":401,"message":"Invalid Token"}' end
s2:tick(0, 'A-10C_2', 'Hog11')
s2:tick(1, 'A-10C_2', 'Hog11')
btn, state, body = U.tgp_lines(s2:status(1, 'A-10C_2', 'Hog11'))
check('tab on a refused token', state == 'NO VIDEO LEASE' and has(body, 'CloudTAK lease problem: CloudTAK refused the API token'), state .. ' / ' .. body)
before = nextId
s2:tick(2, 'A-10C_2', 'Hog11')
check('no hammering', nextId == before)
server = function() return 0, 200, lease_json() end
s2:set_on(false); s2:set_on(true)
s2:tick(3, 'A-10C_2', 'Hog11')
s2:tick(4, 'A-10C_2', 'Hog11')
check('START again retries at once', s2:running())
s2:stop('x')
-- settings without a token: the tab says so, nothing starts
local s3 = TV.new({ region = { x = 0, y = 0, w = 600, h = 600 }, autostart = true, cloudtak = { url = 'https://map.example.com' } }, native, log, dirs)
before = nextId
s3:tick(0, 'A-10C_2', 'Hog11')
btn, state, body = U.tgp_lines(s3:status(0, 'A-10C_2', 'Hog11'))
check('tab without a token', nextId == before and state == 'NO VIDEO LEASE' and has(body, 'cloudtak.token is not set'), state .. ' / ' .. body)
-- no cloudtak: as before
local s4 = TV.new({ region = { x = 0, y = 0, w = 600, h = 600 }, autostart = true, mediamtx = { host = 'm.example.com', path = 'p' } }, native, log, dirs)
s4:tick(0, 'A-10C_2', 'Hog11')
check('manual mediamtx unchanged', s4.lease == nil and s4:running() and has(procs[s4.id].cmd, 'publish:p&'))

-- ---------------------------------------------------------------- a lease from the SADL hub
local hubSent, hubUp = {}, false
local function hub_send(t) if not hubUp then return false end hubSent[#hubSent + 1] = t; return true end
local h = LS.hub({}, { send = hub_send, log = log, time = deps.time })
check('hub: not active until offered', not h:active())
h:offer(true)
check('hub: active when offered', h:active() and has(logs[#logs], 'the hub offers video leases'))
m, why = h:get(0, {})
check('hub: waits for the link', m == nil and has(why, 'waiting for the link') and #hubSent == 0, why)
hubUp = true
m, why = h:get(1, {})
check('hub: asks', m == nil and has(why, 'asking the server hub') and #hubSent == 1 and hubSent[1].type == 'video_lease', why)
h:get(2, {})
check('hub: asks once', #hubSent == 1)
h:on_message({ type = 'video_lease', ok = true, name = 'DCS TGP Hog 11', expires = clock + 86400,
               mediamtx = { host = 'video.example.com', path = 'cccccccc-0000-4000-8000-000000000003', srt_port = 9000,
                            rtsp_port = 9554, publish_user = 'w', publish_pass = 'wp', read_user = 'r', read_pass = 'rp' } }, 3)
m = h:get(4, {})
check('hub: lease', m and m.host == 'video.example.com' and m.path == 'cccccccc-0000-4000-8000-000000000003' and m.srt_port == 9000
    and m.rtsp_port == 9554 and m.publish_user == 'w' and m.read_pass == 'rp')
local hs = h:status()
check('hub: status', hs.state == 'ready' and hs.via == 'hub' and math.abs(hs.hours_left - 24) < 0.01 and hs.name == 'DCS TGP Hog 11')
h:offer(false)
check('hub: a given lease outlives the link', h:active() and h:get(5, {}) ~= nil)
clock = clock + 86400 - 200
check('hub: stale lease dropped', h:get(6, {}) == nil and not h:active())
clock = clock - 86400 + 200
-- refusals, junk, silence
local h2 = LS.hub({ retry_s = 30, timeout_s = 30 }, { send = hub_send, log = log, time = deps.time })
h2:offer(true)
h2:on_message({ type = 'video_lease', ok = true, mediamtx = { host = 'x', path = 'y' } }, 0)
check('hub: unasked answer ignored', h2.state == 'idle')
h2:get(0, {})
h2:on_message({ type = 'video_lease', ok = false, reason = "CloudTAK refused the hub's API token" }, 1)
m, why = h2:get(2, {})
check('hub: refusal shown', m == nil and has(why, "the hub has no lease for you (CloudTAK refused the hub's API token)"), why)
local n = #hubSent
h2:get(20, {})
check('hub: waits before asking again', #hubSent == n)
h2:get(32, {})
check('hub: asks again after retry_s', #hubSent == n + 1)
for _, junk in ipairs({ { host = 'a b', path = 'p' }, { host = 'h.example.com', path = 'a/b' }, { host = 'h.example.com', path = 'p"x' },
                        { host = 'h.example.com' }, { host = 'h;rm', path = 'p' } }) do
    h2.state = 'busy'
    h2:on_message({ type = 'video_lease', ok = true, mediamtx = junk }, 33)
    check('hub: junk address refused (' .. tostring(junk.host) .. ' ' .. tostring(junk.path) .. ')', h2.state == 'failed' and h2.lease == nil)
end
h2:retry()
h2:get(40, {})
h2:on_message({ type = 'video_lease', ok = true, mediamtx = { host = 'h.example.com', path = 'p', publish_user = 'a b', read_pass = 'x@y', srt_port = 99999 } }, 41)
m = h2:get(42, {})
check('hub: odd logins and ports dropped', m and m.publish_user == nil and m.read_pass == nil and m.srt_port == nil and h2:status().hours_left == nil)
local h3 = LS.hub({}, { send = hub_send, log = log, time = deps.time })
h3:offer(true)
h3:get(0, {})
m, why = h3:get(31, {})
check('hub: silence times out', m == nil and has(why, 'did not answer') and h3.state == 'failed', why)
h3:retry()
n = #hubSent
h3:get(32, {})
check('hub: retry() asks at once', #hubSent == n + 1)

-- ---------------------------------------------------------------- the streamer: hub first, own token otherwise
files[LEASE] = nil
hubSent, hubUp = {}, true
server = function() return 0, 200, lease_json() end
dirs.hub_send = hub_send
local sb = TV.new({ region = { x = 0, y = 0, w = 600, h = 600 }, autostart = true,
                    cloudtak = { url = 'https://map.example.com', token = 'etl.SECRET' } }, native, log, dirs)
check('both sources', sb.lease ~= nil and sb.hub_lease ~= nil and sb:lease_source() == sb.lease)
sb:hub_offer(true)
check('hub offer wins', sb:lease_source() == sb.hub_lease)
before = nextId
sb:tick(0, 'A-10C_2', 'Hog11')
check('asks the hub, not CloudTAK', #hubSent == 1 and nextId == before and not sb:running())
check('tab: asking the hub', has(select(3, U.tgp_lines(sb:status(0, 'A-10C_2', 'Hog11'))), 'CloudTAK lease: asking the server hub for a video lease...'),
    select(3, U.tgp_lines(sb:status(0, 'A-10C_2', 'Hog11'))))
sb:hub_message({ type = 'video_lease', ok = true, name = 'DCS TGP Hog11', expires = clock + 86400,
                 mediamtx = { host = 'map.example.com', path = 'dddddddd-0000-4000-8000-000000000004', srt_port = 8890, rtsp_port = 8554 } }, 1)
sb:tick(1, 'A-10C_2', 'Hog11')
check('streams on the hub lease', sb:running() and has(procs[sb.id].cmd, 'publish:dddddddd-0000-4000-8000-000000000004&'), sb.id and procs[sb.id].cmd)
check('tab: from the hub', has(select(3, U.tgp_lines(sb:status(2, 'A-10C_2', 'Hog11'))), 'h left on map.example.com (from the server hub).'))
sb:hub_offer(false)
check('link lost: the stream keeps its lease', sb:running() and sb:lease_source() == sb.hub_lease)
sb:stop('x')
-- the hub offers nothing: the pilot's own token
local sc2 = TV.new({ region = { x = 0, y = 0, w = 600, h = 600 }, autostart = true,
                     cloudtak = { url = 'https://map.example.com', token = 'etl.SECRET' } }, native, log, dirs)
sc2:hub_offer(false)
hubSent = {}
sc2:tick(0, 'A-10C_2', 'Hog11')
sc2:tick(1, 'A-10C_2', 'Hog11')
check('no hub lease: own token', #hubSent == 0 and sc2:running() and has(procs[sc2.id].cmd, 'publish:0f8fad5b'), sc2.id and procs[sc2.id].cmd)
sc2:stop('x')
-- the pilot's own pasted lease comes first: no hub lease, no token lease
hubSent = {}
before = nextId
local sd = TV.new({ region = { x = 0, y = 0, w = 600, h = 600 }, autostart = true, mediamtx = { host = 'm.example.com', path = 'fixed', latency_ms = 300 },
                    cloudtak = { url = 'https://map.example.com', token = 'etl.SECRET' } }, native, log, dirs)
sd:hub_offer(true)
sd:tick(0, 'A-10C_2', 'Hog11')
check('own lease path wins', sd.own_address and sd:lease_source() == nil and sd:running() and has(procs[sd.id].cmd, 'publish:fixed&latency=300000')
    and #hubSent == 0 and nextId == before + 1 and sd:status(0, 'A-10C_2').lease == nil, sd.id and procs[sd.id].cmd)
sd:stop('x')
local sd2 = TV.new({ region = { x = 0, y = 0, w = 600, h = 600 }, autostart = true, url = 'udp://192.168.1.50:17400' }, native, log, dirs)
sd2:hub_offer(true)
sd2:tick(0, 'A-10C_2', 'Hog11')
check('own url wins', sd2:running() and has(procs[sd2.id].cmd, 'udp://192.168.1.50:17400') and #hubSent == 0)
sd2:stop('x')
-- only mediamtx options set: no address until the hub offers a lease (options kept)
local sf = TV.new({ region = { x = 0, y = 0, w = 600, h = 600 }, autostart = true, mediamtx = { latency_ms = 300 } }, native, log, dirs)
sf:tick(0, 'A-10C_2', 'Hog11')
check('options only: no stream address yet', not sf:running() and sf:lease_source() == nil)
sf:set_on(false)
sf:hub_offer(true)
sf:set_on(true)
sf:tick(1, 'A-10C_2', 'Hog11')
sf:hub_message({ type = 'video_lease', ok = true, mediamtx = { host = 'map.example.com', path = 'eeeeeeee-0000-4000-8000-000000000005' } }, 2)
sf:tick(2, 'A-10C_2', 'Hog11')
check('hub lease keeps mediamtx options', sf:running()
    and has(procs[sf.id].cmd, 'srt://map.example.com:8890?streamid=publish:eeeeeeee-0000-4000-8000-000000000005&latency=300000'), sf.id and procs[sf.id].cmd)
sf:stop('x')
-- hub_lease = false: the pilot opted out
local se = TV.new({ region = { x = 0, y = 0, w = 600, h = 600 }, hub_lease = false }, native, log, dirs)
se:hub_offer(true)
check('hub_lease = false', se.hub_lease == nil and se:lease_source() == nil)

-- ---------------------------------------------------------------- the note under SAVE ADDRESS
-- U.note_lines(text) -> the note's first line, and the rest for its second line.
local function lines(text)
    if not U.note_lines then return 'no note_lines' end
    local a, b = U.note_lines(text)
    return tostring(a) .. '|' .. tostring(b)
end
check('a note that fits stays on one line', lines('Cleared.') == 'Cleared.|', lines('Cleared.'))
check('a line holds 78 characters', lines(string.rep('a', 38) .. ' ' .. string.rep('b', 39)) == string.rep('a', 38) .. ' ' .. string.rep('b', 39) .. '|',
    lines(string.rep('a', 38) .. ' ' .. string.rep('b', 39)))
check('one more goes to the second line', lines(string.rep('a', 38) .. ' ' .. string.rep('b', 40)) == string.rep('a', 38) .. '|' .. string.rep('b', 40),
    lines(string.rep('a', 38) .. ' ' .. string.rep('b', 40)))
check('the break is at a space, not inside a word',
    lines('Not saved: the address must start with rtsp:// (or srt://), as CloudTAK shows it for the lease.')
    == 'Not saved: the address must start with rtsp:// (or srt://), as CloudTAK shows|it for the lease.',
    lines('Not saved: the address must start with rtsp:// (or srt://), as CloudTAK shows it for the lease.'))
check('a note longer than two lines loses nothing', lines(string.rep('word ', 40) .. 'end')
    == string.rep('word ', 14) .. 'word|' .. string.rep('word ', 25) .. 'end', lines(string.rep('word ', 40) .. 'end'))
check('a word longer than a line is kept whole', lines('see ' .. string.rep('x', 90) .. ' there') == 'see|' .. string.rep('x', 90) .. ' there',
    lines('see ' .. string.rep('x', 90) .. ' there'))
check('no note', lines(nil) == '|' and lines('') == '|', lines(nil))
check('runs of spaces do not make empty lines', lines('  Saved.   It  is used. ') == 'Saved. It is used.|', lines('  Saved.   It  is used. '))
check('a tab or a line end counts as a space', lines('Saved.\tIt is\nused.') == 'Saved. It is used.|', lines('Saved.\tIt is\nused.'))
check('a first word longer than a line is kept whole too', lines(string.rep('x', 90) .. ' there') == string.rep('x', 90) .. '|there',
    lines(string.rep('x', 90) .. ' there'))

-- ---------------------------------------------------------------- odd logins
do
    local lo = LS.new({ url = 'https://map.example.com', token = 'etl.SECRET' }, deps)
    local rec = lo:accept({ path = 'p', stream_user = 'w', stream_pass = 'a" b', read_user = 'r', read_pass = 'x@y' })
    check('a login that does not fit an address is left out, not the lease', rec and rec.path == 'p'
        and rec.stream_user == 'w' and rec.stream_pass == nil and rec.read_user == 'r' and rec.read_pass == nil)
    local all = table.concat(logs, '\n')
    check('and it is said, without the value', has(all, 'stream_pass cannot be used') and has(all, 'read_pass cannot be used')
        and not has(all, 'x@y'), logs[#logs])
    files[LEASE] = F.json_encode({ server = 'https://map.example.com', path = 'p', stream_user = 'a:b', stream_pass = 'wp',
                                   read_user = 'r', read_pass = string.rep('z', 129) })
    local kept = lo:load()
    check('the kept lease is read the same way', kept and kept.stream_user == nil and kept.stream_pass == 'wp'
        and kept.read_user == 'r' and kept.read_pass == nil)
    files[LEASE] = nil
end

print(string.format('tgp_lease: %d passed, %d failed', passed, failed))
if failed > 0 then os.exit(1) end
