-- DCS Video Downlink: lua\armatak_tak_server.lua (settings, what goes to the
-- server) with a mocked native module and files.
-- usage: lua_host.exe tests\test_tak_stream.lua <repo-dir>
local root = arg[1] or '.'
package.path = root .. '/lua/?.lua;' .. root .. '\\lua\\?.lua;' .. package.path
loadstring = loadstring or load

local passed, failed = 0, 0
local function check(name, cond, detail)
    if cond then passed = passed + 1
    else failed = failed + 1; print('FAIL ' .. name .. (detail ~= nil and (': ' .. tostring(detail)) or '')) end
end

local files = {}
io.open = function(path)
    local s = files[path]
    if not s then return nil end
    return { read = function() return s end, close = function() end }
end
local M = require('armatak_tak_server')

local WD = 'W\\'
local SERVER, DIR = WD .. 'Config\\ArmaTAK-TAK-server.lua', WD .. 'Config\\ArmaTAK-TAK\\'
local function load_with(server, extra)
    files = { [DIR .. 'client.p12'] = 'x', [DIR .. 'truststore.p12'] = 'x', [SERVER] = server }
    for k, v in pairs(extra or {}) do files[k] = v end
    return M.load(WD)
end

local c, why = load_with(nil)
check('no file: off, no complaint', c == nil and why == nil)
c, why = load_with("tak_server = { host = '' }")
check('empty host: off', c == nil and why == nil)
local fh = io.lines
check('example file is off', (function()
    local lines = {}
    for l in fh(root .. '/lua/ArmaTAK-TAK-server.example.lua') do lines[#lines + 1] = l end
    local ec, ew = load_with(table.concat(lines, '\n'))
    return ec == nil and ew == nil
end)())
c = load_with("tak_server = { host = 'tak.example.com' }")
check('defaults', c and c.port == 8089 and c.server_name == 'tak.example.com' and c.cert == DIR .. 'client.p12'
    and c.ca == DIR .. 'truststore.p12' and c.cert_password == 'atakatak' and c.send_viewer_login)
c = load_with("\239\187\191tak_server = { host = 'tak.example.com', check_name = false }",
    { [DIR .. 'password.txt'] = 'se cret\r\n' })
check('password file, BOM, no name check', c and c.cert_password == 'se cret' and c.server_name == '')
c, why = load_with("tak_server = { host = 'https://tak.example.com:8089' }")
check('a URL is refused without quoting it', c == nil and why and not why:find('example', 1, true), why)
c, why = load_with("tak_server = { host = 'tak.example.com', ca_password = 'hunter2' ")
check('typing mistake: nothing quoted', c == nil and why and not why:find('hunter2', 1, true), why)
c, why = load_with("tak_server = { host = 'tak.example.com', cert = 'other.p12' }")
check('missing certificate named', c == nil and why and why:find('other.p12', 1, true), why)
c, why = load_with("tak_server = { host = 'tak.example.com', cert = [[D:\\keys\\mine.p12]] }")
check('missing certificate elsewhere named in full', c == nil and why and why:find('D:\\keys\\mine.p12', 1, true), why)
c = load_with("tak_server = { host = 'tak.example.com', server_name = '  ' }")
check('a blank server_name keeps the name check', c and c.server_name == 'tak.example.com', c and c.server_name)
c, why = load_with("tak_server = { host = 'tak.example.com' }", { [DIR .. 'password.txt'] = '\255\254s\0' })
check('a UTF-16 password file is said to be one', c == nil and why and why:find('UTF-16', 1, true), why)

-- what the server gets
local function ev(url) return '<event><contact callsign="pub-1"/><__video uid="u" url="' .. url
    .. '"><ConnectionEntry address="video.example.com"/></__video></event>' end
local read = ev('rtsp://viewer:watch@video.example.com:8554/abc')
check('viewer login goes by default', M.for_server(read, true, { 'pub-pass' }) == read)
local bare = M.for_server(read, false, {})
check('viewer login can be kept out', bare:find('url="rtsp://video.example.com:8554/abc"', 1, true)
    and not bare:find('watch', 1, true), bare)
bare = M.for_server((read:gsub('address="', 'address="viewer:watch@')), false, {})
check('and out of the address', bare:find('address="video.example.com"', 1, true) and not bare:find('watch', 1, true), bare)
local own = ev('rtsp://pilot:s3c&amp;ret@video.example.com/abc')
local out = M.for_server(own, true, { 's3c&ret' })
check('publish password never sent', not out:find('s3c', 1, true) and out:find('__video', 1, true), out)
out = M.for_server(ev('rtsp://video.example.com/abc?pw=zzz9'), true, { 'zzz9' })
check('password elsewhere in the link: no link', not out:find('__video', 1, true) and out:find('callsign="pub-1"', 1, true), out)
out = M.for_server(ev('srt://video.example.com:8890?streamid=publish:abc'), true, {})
check('a publish address is not a watch link', not out:find('publish:', 1, true), out)
check('short password in a callsign is harmless', M.for_server(read, true, { 'pub' }):find('callsign="pub-1"', 1, true))

-- logins in the other forms a hand-written address can take
local function sent(url, viewer, secrets) return M.for_server(ev(url), viewer, secrets) end
local bq = sent('srt://video.example.com:8890?streamid=read:live/pod:viewer:watch&amp;latency=1', false, {})
check('viewer login in a streamid kept out',
    bq:find('url="srt://video.example.com:8890?streamid=read:live/pod&amp;latency=1"', 1, true)
    and not bq:find('watch', 1, true), bq)
bq = sent('http://video.example.com/pod.m3u8?user=viewer&amp;pass=watch&amp;x=1', false, {})
check('viewer login in the query kept out', bq:find('url="http://video.example.com/pod.m3u8?x=1"', 1, true), bq)
bq = sent('srt://video.example.com:8890?streamid=%23!::m=request,r=live/pod,u=viewer,s=watch', false, {})
check('a streamid that cannot be cleaned: no link', not bq:find('__video', 1, true) and bq:find('callsign', 1, true), bq)
bq = sent('rtsp://video.example.com/abc?mail=me@example.com', false, {})
check('a link that cannot be read for sure: no link', not bq:find('__video', 1, true), bq)
bq = sent('rtsp://viewer:wa/tch@video.example.com/abc', false, {})
check('a login with a slash in it: no link', not bq:find('__video', 1, true) and not bq:find('wa/', 1, true), bq)
out = sent('rtsp://pilot:PUB%40X@video.example.com/abc', true, { 'PUB@X' })
check('publish password found however it is written', not out:find('PUB', 1, true) and out:find('__video', 1, true), out)
out = sent('rtsp://pilot:PUB@X@video.example.com/abc', true, { 'PUB%40X' })
check('and the other way round', not out:find('PUB', 1, true) and out:find('__video', 1, true), out)
out = sent('srt://video.example.com:8890?streamid=publish%3Aabc', true, {})
check('a publish address is not a watch link, encoded or not', not out:find('__video', 1, true), out)

-- the publish passwords read out of a publishing address
local function reads(url, want)
    for _, p in ipairs(M.passwords(url)) do if p == want then return true end end
    return false
end
check('password of user:pass@', reads('rtsp://me:s3c@video.example.com/x', 's3c'))
check('password in a streamid', reads('srt://video.example.com:8890?streamid=publish:live/pod:me:s3c&latency=1', 's3c'))
check('password in an encoded streamid', reads('srt://video.example.com:8890?streamid=publish%3Alive%2Fpod%3Ame%3As3c', 's3c'))
check('password in a standard streamid', reads('srt://video.example.com:8890?streamid=%23!::m=publish,r=live/pod,u=me,s=s3c', 's3c'))
check('password in the query', reads('rtmp://video.example.com/live/x?user=me&pass=s3c', 's3c'))
check('the SRT passphrase', reads('srt://video.example.com:8890?passphrase=s3cretphrase&streamid=publish:abc', 's3cretphrase'))
check('no password, nothing to leave out', #M.passwords('srt://video.example.com:8890?streamid=publish:abc') == 0
    and #M.passwords('udp://239.255.17.40:17400') == 0)

-- the sender
local calls, state, logs = {}, { 'connecting', '' }, {}
local N = {
    tak_start = function(...) calls[#calls + 1] = { 'start', ... }; return true end,
    tak_send = function(x) calls[#calls + 1] = { 'send', x }; return true end,
    tak_state = function() return state[1], state[2] end,
    tak_stop = function() calls[#calls + 1] = { 'stop' } end,
}
c = load_with("tak_server = { host = 'tak.example.com' }", { [DIR .. 'password.txt'] = 'hunter2' })
local s = M.new(c, N, function(l) logs[#logs + 1] = l end)
s:stop()
check('nothing before a stream', #calls == 0 and s:status() == 'connects when you stream')
s:send(read); s:send(read)
check('one start, two sends', #calls == 3 and calls[1][1] == 'start' and calls[2][2] == read)
state = { 'open', '' }; s:send(read); s:send(read)
state = { 'retrying', 'cannot reach the server' }; s:send(read)
check('status', s:status():find('cannot reach', 1, true))
check('each change logged once', #logs == 2, #logs)
for _, l in ipairs(logs) do
    check('log has no address or password', not l:find('example', 1, true) and not l:find('hunter2', 1, true), l)
end
state = { 'off', 'wrong password?' }; s:stop()
check('stopped, and why it failed is kept', calls[#calls][1] == 'stop' and s:status():find('wrong password', 1, true))

print(string.format('%d passed, %d failed', passed, failed))
os.exit(failed == 0 and 0 or 1)
