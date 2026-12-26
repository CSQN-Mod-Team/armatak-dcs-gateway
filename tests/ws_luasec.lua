-- For tests off Windows: the DLL's WebSocket (ws_open / ws_send / ws_poll /
-- ws_close, src/hub_ws.h) on LuaSec, with the same certificate pin check.
-- Needs lua-socket, lua-sec and the openssl command. One connection per new().
local socket = require('socket')
local ssl = require('ssl')
local M = {}

local function pin_of(pem)
    local f = os.tmpname()
    local h = assert(io.open(f, 'w')); h:write(pem); h:close()
    local p = assert(io.popen('openssl x509 -in ' .. f .. ' -outform DER | openssl dgst -sha256 -binary | openssl base64 -A'))
    local s = p:read('*a'); p:close(); os.remove(f)
    return (s:gsub('+', '-'):gsub('/', '_'):gsub('=', ''))
end

local function bytes(n, count)
    local t = {}
    for i = count, 1, -1 do t[i] = string.char(n % 256); n = math.floor(n / 256) end
    return table.concat(t)
end

function M.new()
    local c, buf, state, err = nil, '', 'closed', nil
    local T = {}
    local function fail(why) if c then c:close() end; c, state, err = nil, 'failed', why end
    function T.open(url, pin)
        T.close()
        local host, port = url:match('^wss://([^:/]+):(%d+)')
        local tcp = socket.tcp(); tcp:settimeout(5)
        local ok, e = tcp:connect(host, tonumber(port))
        if not ok then fail(e); return true end
        c = assert(ssl.wrap(tcp, { mode = 'client', protocol = 'any', verify = 'none', options = 'all' }))
        c:settimeout(5)
        ok, e = c:dohandshake()
        if not ok then fail(e); return true end
        if pin_of(c:getpeercertificate():pem()) ~= pin then fail('hub certificate does not match the pin'); return true end
        c:send('GET /sadl HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: AAAAAAAAAAAAAAAAAAAAAA==\r\nSec-WebSocket-Version: 13\r\n\r\n')
        local line = c:receive('*l') or ''
        if not line:find(' 101 ', 1, true) then fail('no WebSocket: ' .. line); return true end
        repeat line = c:receive('*l') until not line or line == ''
        c:settimeout(0); buf, state, err = '', 'open', nil
        return true
    end
    function T.send(s)
        if state ~= 'open' then return nil, state end
        local n = #s     -- a zero mask leaves the text as it is
        local len = n < 126 and string.char(128 + n) or n < 65536 and string.char(254) .. bytes(n, 2) or string.char(255) .. bytes(n, 8)
        c:settimeout(5); local ok, e = c:send(string.char(129) .. len .. '\0\0\0\0' .. s); c:settimeout(0)
        if not ok then fail(e); return nil, e end
        return true
    end
    function T.poll()
        local out = {}
        while c do
            local d, e, part = c:receive(4096)
            buf = buf .. (d or part or '')
            if not d then
                if e == 'closed' then c, state = nil, 'closed' end
                break
            end
        end
        while #buf >= 2 do
            local op, n, at = buf:byte(1) % 16, buf:byte(2), 3
            if n == 126 then if #buf < 4 then break end; n, at = buf:byte(3) * 256 + buf:byte(4), 5
            elseif n == 127 then if #buf < 10 then break end; n = 0; for i = 3, 10 do n = n * 256 + buf:byte(i) end; at = 11 end
            if #buf < at + n - 1 then break end
            local text = buf:sub(at, at + n - 1); buf = buf:sub(at + n)
            if op == 1 then out[#out + 1] = text elseif op == 8 then T.close() end
        end
        return out, state, err
    end
    function T.close() if c then c:close() end; c, state = nil, 'closed' end
    return T
end

return M
