-- armatak_tgp_lease.lua -- gets a CloudTAK video lease for the TGP stream.
--
-- A CloudTAK video lease is one stream path on the server's MediaMTX, valid
-- for a set time. Instead of the pilot creating one by hand and pasting its
-- path into tgp_video.mediamtx, the streamer asks CloudTAK for one when the
-- pilot presses START STREAM:
--   POST <url>/api/video/lease   Authorization: Bearer <the pilot's API token>
--   { name, duration (seconds), ... }  ->  { id, path, expiration, stream_user, ... }
-- The lease is kept in a small file and used again (after asking the server
-- that it still exists) until it has less than renew_min minutes left, so
-- ATAK keeps one address per pilot per day and restarts cost nothing.
--
-- HTTPS is done by curl.exe (part of Windows 10 1803+ and 11) as a hidden
-- child process of the native module's proc_*: nothing blocks DCS's frame.
-- The token goes to curl in a settings file that is deleted when curl ends,
-- never on a command line and never into the log.
--
-- On a server with a gateway hub (docs/hub.md) the hub can do the asking with
-- the host's token instead (M.hub below): the pilot's client sends
-- { type = 'video_lease' } over the hub link and gets back the stream address
-- only. The streamer uses the hub's lease while the hub offers one, else the
-- pilot's own token, else the fixed tgp_video.mediamtx / url.
--
-- Pure Lua, every outside call injected, so it can be tested with mocks.
--   local LS = require('armatak_tgp_lease')
--   local l = LS.new(cfg.tgp_video.cloudtak, { native = N, log = N.log, dir = 'C:\\...\\Saved Games\\DCS\\',
--                                              decode = json_decode, encode = json_encode })
--   local m, why = l:get(now, { player = 'Viper 1' })   -- each frame while a stream is wanted
--   -- m: { host, path, publish_user, publish_pass, read_user, read_pass } (a tgp_video.mediamtx), or nil, why
local M = {}

M.DEFAULTS = {
    url = nil,                  -- the CloudTAK server, e.g. 'https://map.example.com'
    token = nil,                -- the pilot's CloudTAK API token ('etl....'; CloudTAK > Settings > API Tokens)
    hours = 24,                 -- lease length (CloudTAK allows a normal user up to 24)
    name = 'DCS TGP {player}',  -- the lease's name in CloudTAK; {player} = the DCS player name
    secure = false,             -- true: CloudTAK gives the lease separate publish and read logins
    channel = nil,              -- a TAK channel (group) name, with share / publish
    share = false,              -- let the channel's members manage the lease
    publish = false,            -- list the stream in TAK Server's Video Manager for the channel
    recording = false,          -- CloudTAK records the stream
    source_type = 'fixedwing',  -- CloudTAK's icon for the source ('rotor' for a helicopter)
    renew_min = 60,             -- ask for a new lease when the kept one has less than this left
    media_host = nil,           -- the video (MediaMTX) host, when it is not the CloudTAK host
    curl = 'curl.exe',          -- or a full path
    timeout_s = 20,             -- one request
    retry_s = 30,               -- wait after a failed request
    file = nil,                 -- where the lease is kept (default <dir>Config\ArmaTAK-TGP-lease.json)
}

local function trim(s) return (tostring(s or ''):match('^%s*(.-)%s*$')) end

-- A server's value, only if it is a short string that fits the pattern.
local function clean(v, pattern)
    return type(v) == 'string' and v ~= '' and #v <= 128 and v:match(pattern) and v or nil
end
-- what a login may be, so that it fits the stream address
local LOGIN = '^[^%s%c"@:/?&#]+$'
local LOGINS = { 'stream_user', 'stream_pass', 'read_user', 'read_pass' }

-- 'https://map.example.com/' -> 'https://map.example.com', 'map.example.com' | nil, why
function M.server(url)
    url = trim(url):gsub('/+$', '')
    local scheme, host = url:match('^(https?)://([^/%s?#@"\\]+)$')
    if not scheme then return nil, 'cloudtak.url must look like https://map.example.com' end
    return url, (host:gsub(':%d+$', ''))
end

-- Days from 1970-01-01 for a civil date (proleptic Gregorian).
local function days(y, m, d)
    if m <= 2 then y = y - 1 end
    local era = math.floor(y / 400)
    local yoe = y - era * 400
    local doy = math.floor((153 * (m + (m > 2 and -3 or 9)) + 2) / 5) + d - 1
    local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
    return era * 146097 + doe - 719468
end

-- '2026-12-23T02:10:00.123Z', '2026-12-23 02:10:00+00', '...-04:00' -> Unix seconds | nil
function M.parse_time(s)
    if type(s) ~= 'string' then return nil end
    local y, mo, d, h, mi, sec, rest = s:match('^%s*(%d%d%d%d)-(%d%d)-(%d%d)[T ](%d%d):(%d%d):(%d%d)(.*)$')
    if not y then return nil end
    local t = days(tonumber(y), tonumber(mo), tonumber(d)) * 86400 + tonumber(h) * 3600 + tonumber(mi) * 60 + tonumber(sec)
    rest = rest:gsub('^%.%d+', '')
    local sign, oh, om = rest:match('^%s*([+-])(%d%d):?(%d?%d?)%s*$')
    if sign then
        local off = tonumber(oh) * 3600 + (tonumber(om) or 0) * 60
        t = t - (sign == '+' and off or -off)
    elseif not rest:match('^%s*[Zz]?%s*$') then
        return nil
    end
    return t
end

-- One value of a curl settings file (-K): quoted, \ and " escaped.
local function kq(s)
    return '"' .. tostring(s):gsub('\\', '\\\\'):gsub('"', '\\"'):gsub('[\r\n\t]', ' ') .. '"'
end

-- The curl settings file for one request. req = { method, url, token, body, out, timeout_s }
function M.curl_config(req)
    local l = {
        'url = ' .. kq(req.url),
        'request = ' .. kq(req.method or 'GET'),
        'header = ' .. kq('Authorization: Bearer ' .. tostring(req.token)),
        'header = "Accept: application/json"',
        'output = ' .. kq(req.out),
        'silent', 'show-error',
        'max-time = ' .. math.max(1, math.floor(tonumber(req.timeout_s) or 20)),
        'proto = "=https,http"',
        'write-out = "\\nHTTP %{http_code}\\n"',
    }
    if req.body then
        l[#l + 1] = 'header = "Content-Type: application/json"'
        l[#l + 1] = 'data = ' .. kq(req.body)
    end
    return table.concat(l, '\n') .. '\n'
end

local function q(s)
    s = tostring(s)
    if s ~= '' and not s:find('[%s"]') then return s end
    return '"' .. s:gsub('"', '\\"') .. '"'
end

local function readFile(path)
    local f = io.open(path, 'rb')
    if not f then return nil end
    local s = f:read('*a')
    f:close()
    return s
end

local function writeFile(path, s)
    local f, err = io.open(path, 'wb')
    if not f then return false, err end
    f:write(s)
    f:close()
    return true
end

-- ---------------------------------------------------------------- the lease keeper
local L = {}
L.__index = L

-- deps = { native = { proc_start, proc_alive, proc_stop }, log, dir (Saved Games\DCS\),
--          decode, encode (JSON), time = os.time, read, write, remove (files) }
function M.new(user, deps)
    local o = {}
    for k, v in pairs(M.DEFAULTS) do o[k] = v end
    for k, v in pairs(user or {}) do o[k] = v end
    deps = deps or {}
    local dir = deps.dir or ''
    local self = setmetatable({
        o = o, N = deps.native, log = deps.log or function() end,
        decode = deps.decode, encode = deps.encode, time = deps.time or os.time,
        read = deps.read or readFile, write = deps.write or writeFile, remove = deps.remove or os.remove,
        file = o.file or (dir .. 'Config\\ArmaTAK-TGP-lease.json'),
        tmp = dir .. 'Logs\\ArmaTAK-TGP-lease',
        state = 'idle', lease = nil, checked = false, why = nil, next_try = 0,
    }, L)
    -- left by a run that ended while asking (a crash, say): the token and passwords
    for _, ext in ipairs({ '-curl.cfg', '-reply.json', '-status.txt' }) do pcall(self.remove, self.tmp .. ext) end
    self.base, self.host = M.server(o.url)
    if not self.base then self.bad = self.host
    elseif trim(o.token) == '' then self.bad = 'cloudtak.token is not set (CloudTAK > Settings > API Tokens)'
    elseif trim(o.token):find('[%s"\\]') then self.bad = 'cloudtak.token has a space or quote in it'
    elseif not (self.N and self.N.proc_start and self.N.proc_alive) then self.bad = 'the native module cannot start curl'
    elseif not (self.decode and self.encode) then self.bad = 'no JSON module' end
    return self
end

-- Seconds the kept lease still has (nil: none, math.huge: a permanent one).
function L:left()
    local l = self.lease
    if not l then return nil end
    if l.expires == nil then return math.huge end
    return l.expires - self.time()
end

-- Long enough to stream on? renew_min ahead of the end, but never more than half
-- of the hours asked for, and a lease granted in the last ten minutes is kept: a
-- short one, or a wrong PC clock, would otherwise be asked for again at every step.
function L:fresh()
    local left = self:left()
    if left == nil then return false end
    if self.granted and self.time() - self.granted < 600 then return true end
    return left > math.min((tonumber(self.o.renew_min) or 60) * 60, (tonumber(self.o.hours) or 24) * 1800)
end

-- A server's lease record -> what is kept | nil, why
function L:accept(r)
    if type(r) ~= 'table' or type(r.path) ~= 'string' or r.path == '' or r.path:find('[%s?&:#"/\\]') then
        return nil, 'CloudTAK answered without a usable lease path'
    end
    local expires = nil                         -- JSON null: a lease that does not run out
    if type(r.expiration) == 'string' then
        expires = M.parse_time(r.expiration)
        if not expires then return nil, 'CloudTAK answered with an unreadable expiration' end
    end
    local function s(v) return type(v) == 'string' and v ~= '' and v or nil end
    local lease = { server = self.base, id = tonumber(r.id), path = r.path, expires = expires, name = s(r.name) }
    for _, k in ipairs(LOGINS) do
        lease[k] = clean(r[k], LOGIN)
        if not lease[k] and s(r[k]) then
            self.log('video: lease: CloudTAK\'s ' .. k .. ' cannot be used in a stream address, so it is left out')
        end
    end
    return lease
end

function L:load()
    local src = self.read(self.file)
    if not src then return nil end
    local ok, t = pcall(self.decode, src)
    if not ok or type(t) ~= 'table' or t.server ~= self.base or type(t.path) ~= 'string' then return nil end
    if t.path == '' or t.path:find('[%s?&:#"/\\]') then return nil end
    for _, k in ipairs(LOGINS) do t[k] = clean(t[k], LOGIN) end
    t.expires = tonumber(t.expires)
    t.id = tonumber(t.id)
    return t
end

function L:save()
    local ok, json = pcall(self.encode, self.lease)
    if ok then ok = self.write(self.file, json) end
    if not ok then self.log('video: could not keep the lease in ' .. tostring(self.file) .. ' (a new one is asked for next time)') end
end

-- The tgp_video.mediamtx for the kept lease.
function L:mediamtx()
    local l = self.lease
    return { host = trim(self.o.media_host) ~= '' and trim(self.o.media_host) or self.host, path = l.path,
             publish_user = l.stream_user, publish_pass = l.stream_pass,
             read_user = l.read_user, read_pass = l.read_pass }
end

function L:request(kind, method, path, body, now)
    local cfgFile, out, status = self.tmp .. '-curl.cfg', self.tmp .. '-reply.json', self.tmp .. '-status.txt'
    pcall(self.remove, out)
    pcall(self.remove, status)
    local okW, errW = self.write(cfgFile, M.curl_config({ method = method, url = self.base .. path, token = trim(self.o.token),
                                                         body = body, out = out, timeout_s = self.o.timeout_s }))
    if not okW then return self:fail('cannot write ' .. cfgFile .. ' (' .. tostring(errW) .. ')', now) end
    local id, info = self.N.proc_start(q(self.o.curl or 'curl.exe') .. ' -q -K ' .. q(cfgFile), status, 'normal')
    if not id then
        pcall(self.remove, cfgFile)
        return self:fail('curl did not start (' .. tostring(info) .. '): set tgp_video.cloudtak.curl', now)
    end
    self.state, self.kind, self.proc, self.started = 'busy', kind, id, now
    self.files = { cfg = cfgFile, out = out, status = status }
    self.why = kind == 'check' and 'checking the video lease with CloudTAK' or 'asking CloudTAK for a video lease'
    return nil, self.why
end

function L:fail(why, now)
    self.state, self.next_try = 'failed', now + (tonumber(self.o.retry_s) or 30)
    if why ~= self.why then self.log('video: lease: ' .. tostring(why)) end
    self.why = why
    return nil, why
end

function L:create(now, vars)
    local player = trim((vars or {}).player):gsub('[%c"\\]', '')
    local name = trim(tostring(self.o.name or 'DCS TGP {player}'):gsub('{player}', function() return player end))
    if name == '' then name = 'DCS TGP' end
    local hours = tonumber(self.o.hours) or 24
    local body = { name = name, duration = math.max(60, math.floor(hours * 3600 + 0.5)), ephemeral = false,
                   permanent = false, recording = self.o.recording == true, publish = self.o.publish == true,
                   share = self.o.share == true, secure = self.o.secure == true,
                   source_type = self.o.source_type or 'fixedwing', source_model = 'DCS targeting pod' }
    if type(self.o.channel) == 'string' and self.o.channel ~= '' then body.channel = self.o.channel end
    self.asked = { name = name, hours = hours }
    return self:request('create', 'POST', '/api/video/lease', self.encode(body), now)
end

-- curl ended: read what the server said. -> mediamtx | nil, why
function L:finish(code, now, vars)
    local f = self.files
    pcall(self.remove, f.cfg)                    -- it holds the token
    local status, reply = self.read(f.status) or '', self.read(f.out)
    pcall(self.remove, f.status)
    pcall(self.remove, f.out)
    local kind = self.kind
    self.proc, self.files, self.kind = nil, nil, nil
    local http = tonumber(status:match('HTTP (%d%d%d)'))
    if code ~= 0 or not http or http == 0 then
        local err = trim(status:gsub('HTTP %d+', ''):match('curl:[^\r\n]*') or ('curl exit ' .. tostring(code)))
        return self:fail('cannot reach ' .. tostring(self.host) .. ' (' .. err .. ')', now)
    end
    local ok, r = pcall(self.decode, reply or '')
    if not ok then r = nil end
    if http ~= 200 then
        if kind == 'check' and http ~= 401 and http ~= 403 then
            self.log('video: lease: the kept lease is gone from CloudTAK (HTTP ' .. http .. '); asking for a new one')
            self.lease = nil
            return self:create(now, vars)
        end
        local msg = type(r) == 'table' and type(r.message) == 'string' and r.message or ('HTTP ' .. http)
        if http == 401 or http == 403 then msg = 'CloudTAK refused the API token (' .. msg .. '): check tgp_video.cloudtak.token' end
        return self:fail(msg, now)
    end
    local lease, why = self:accept(r)
    if not lease then return self:fail(why, now) end
    self.lease, self.checked = lease, true
    if kind == 'create' then self.granted = self.time() end
    if kind == 'check' and not self:fresh() then return self:create(now, vars) end
    self:save()
    self.state, self.why = 'ready', nil
    local left = self:left()
    self.log(string.format('video: lease %s "%s" (%s), %s', kind == 'check' and 'still good' or 'granted',
        tostring(lease.name or (self.asked or {}).name), tostring(lease.path),
        left == math.huge and 'no expiry' or string.format('%.1f h left', left / 3600)))
    return self:mediamtx()
end

-- Ends a request that is still waiting, and removes its files: one holds the
-- token, the answer holds the stream's passwords.
function L:drop()
    if not self.files then return end
    pcall(self.N.proc_stop, self.proc)
    for _, path in pairs(self.files) do pcall(self.remove, path) end
    self.proc, self.files, self.kind = nil, nil, nil
end

-- STOP or mission end: the request in flight is not waited for.
function L:abandon()
    if self.state ~= 'busy' then return end
    self:drop()
    self.state, self.why = 'idle', nil
end

-- Each frame while a stream is wanted. now: any steady clock in seconds.
-- -> mediamtx table | nil, why (why says whether it is waiting or failed)
function L:get(now, vars)
    if self.bad then return nil, self.bad end
    if self.state == 'busy' then
        local ok, alive, code = pcall(self.N.proc_alive, self.proc)
        if ok and alive then
            if now - self.started > (tonumber(self.o.timeout_s) or 20) + 10 then
                self:drop()
                return self:fail('CloudTAK did not answer', now)
            end
            return nil, self.why
        end
        return self:finish(ok and code or -1, now, vars)
    end
    if self.state == 'failed' then
        if now < self.next_try then return nil, self.why end
        self.state = 'idle'
    end
    if self.state == 'ready' then
        if self:fresh() then return self:mediamtx() end
        self.log('video: lease: the kept lease is about to run out; asking for a new one')
        self.lease, self.state = nil, 'idle'
    end
    -- idle: the kept lease (checked with the server once per DCS run), else a new one
    if not self.lease then self.lease = self:load() end
    if self.lease and self:fresh() then
        if self.checked then self.state = 'ready'; return self:mediamtx() end
        return self:request('check', 'GET', '/api/video/lease/' .. tostring(self.lease.path), nil, now)
    end
    self.lease = nil
    return self:create(now, vars)
end

-- For the TGP tab. -> { state = 'ready'|'busy'|'failed'|'idle'|'off', why, hours_left, name, host, via }
function L:status()
    if self.bad then return { state = 'off', why = self.bad, via = 'token' } end
    local left = self.lease and self.state == 'ready' and self:left() or nil
    return { state = self.state, why = self.why, host = self.host, name = self.lease and self.lease.name or nil,
             hours_left = left and left ~= math.huge and left / 3600 or nil, via = 'token' }
end

-- Mission end / pilot pressed START again: try again at once.
function L:retry()
    if self.state == 'failed' then self.state, self.next_try = 'idle', 0 end
end

-- ---------------------------------------------------------------- a lease from the gateway hub
-- The hub's answer to { type = 'video_lease' }:
--   { type = 'video_lease', ok = true, mediamtx = { host, path, srt_port, rtsp_port, publish_user... },
--     expires = <Unix seconds or null>, name } | { type = 'video_lease', ok = false, reason }
local H = {}
H.__index = H

-- deps = { send = fn(tbl) -> ok (the hub link; false while not linked), log, time = os.time }
-- opts: timeout_s (30), retry_s (30), min_left_s (300)
function M.hub(opts, deps)
    opts, deps = opts or {}, deps or {}
    return setmetatable({ send = deps.send or function() return false end, log = deps.log or function() end,
                          time = deps.time or os.time, timeout_s = tonumber(opts.timeout_s) or 30,
                          retry_s = tonumber(opts.retry_s) or 30, min_left_s = tonumber(opts.min_left_s) or 300,
                          offered = false, state = 'idle', lease = nil, why = nil, next_try = 0 }, H)
end

-- The hub's welcome said whether it hands out video leases (false: link lost
-- or a hub without CloudTAK). A lease already given stays usable.
function H:offer(on)
    on = on and true or false
    if on ~= self.offered then self.log('video: lease: the hub ' .. (on and 'offers video leases' or 'offers no video lease')) end
    self.offered = on
    if not on and self.state ~= 'ready' then self.state, self.why = 'idle', nil end
end

function H:fresh()
    local l = self.lease
    return l ~= nil and (l.expires == nil or l.expires - self.time() > self.min_left_s)
end

-- Use this source? While the hub offers leases, or one it gave is still good.
function H:active() return self.offered or (self.state == 'ready' and self:fresh()) end

function H:on_message(m, now)
    if type(m) ~= 'table' or m.type ~= 'video_lease' or self.state ~= 'busy' then return end
    if m.ok ~= true then
        local why = 'the hub has no lease for you (' .. tostring(type(m.reason) == 'string' and m.reason:sub(1, 200) or 'no reason given') .. ')'
        self.state, self.next_try = 'failed', (now or 0) + self.retry_s
        if why ~= self.why then self.log('video: lease: ' .. why) end
        self.why = why
        return
    end
    local mm = type(m.mediamtx) == 'table' and m.mediamtx or {}
    local host, path = clean(mm.host, '^[%w%.%-]+$'), clean(mm.path, '^[%w%._%-]+$')
    if not host or not path then
        self.state, self.next_try, self.why = 'failed', (now or 0) + self.retry_s, 'the hub sent an unusable stream address'
        self.log('video: lease: ' .. self.why)
        return
    end
    local function port(v) v = tonumber(v); return v and v >= 1 and v <= 65535 and math.floor(v) or nil end
    self.lease = { expires = tonumber(m.expires), name = type(m.name) == 'string' and m.name:sub(1, 80) or nil,
                   mediamtx = { host = host, path = path, srt_port = port(mm.srt_port), rtsp_port = port(mm.rtsp_port),
                                publish_user = clean(mm.publish_user, LOGIN), publish_pass = clean(mm.publish_pass, LOGIN),
                                read_user = clean(mm.read_user, LOGIN), read_pass = clean(mm.read_pass, LOGIN) } }
    self.state, self.why = 'ready', nil
    self.log(string.format('video: lease from the hub "%s", %s', tostring(self.lease.name or '?'),
        self.lease.expires and string.format('%.1f h left', (self.lease.expires - self.time()) / 3600) or 'no expiry'))
end

-- Each frame while a stream is wanted. -> mediamtx | nil, why
function H:get(now, vars)
    if self.state == 'ready' then
        if self:fresh() then return self.lease.mediamtx end
        self.lease, self.state = nil, 'idle'
    end
    if self.state == 'busy' then
        if now - self.asked_at <= self.timeout_s then return nil, self.why end
        self.state, self.next_try, self.why = 'failed', now + self.retry_s, 'the hub did not answer the lease request'
        self.log('video: lease: ' .. self.why)
        return nil, self.why
    end
    if self.state == 'failed' and now < self.next_try then return nil, self.why end
    local ok, sent = pcall(self.send, { type = 'video_lease' })
    if not ok or not sent then
        self.state, self.why = 'idle', 'waiting for the link to the server hub'
        return nil, self.why
    end
    self.state, self.asked_at, self.why = 'busy', now, 'asking the server hub for a video lease'
    return nil, self.why
end

function H:status()
    local left = self.state == 'ready' and self.lease.expires and (self.lease.expires - self.time()) or nil
    return { state = self.state, why = self.why, host = self.lease and self.lease.mediamtx.host or 'the server hub',
             name = self.lease and self.lease.name or nil, hours_left = left and left / 3600 or nil, via = 'hub' }
end

function H:retry()
    if self.state == 'failed' then self.state, self.next_try = 'idle', 0 end
end

return M
