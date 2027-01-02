-- DCS Video Downlink: the jet's CoT, with its video link, to a TAK Server too,
-- so that a JTAC connected to it can tap the jet. Off unless set up: nothing
-- about any server ships with the mod.
--
--   Saved Games\DCS\Config\ArmaTAK-TAK-server.lua     which server (see
--                                                     lua\ArmaTAK-TAK-server.example.lua)
--   Saved Games\DCS\Config\ArmaTAK-TAK\truststore.p12 the server's CA
--   Saved Games\DCS\Config\ArmaTAK-TAK\client.p12     this pilot's certificate
--   Saved Games\DCS\Config\ArmaTAK-TAK\password.txt   its password, one line
--
-- The connection is TLS with the pilot's certificate, out only (src\tak_stream.cpp).
-- Neither the server's address nor a password is ever logged.
local M = {}

local function readAll(path)
    local fh = io.open(path, 'rb')
    if not fh then return nil end
    local s = fh:read('*a')
    fh:close()
    if s and s:sub(1, 3) == '\239\187\191' then s = s:sub(4) end   -- Notepad's mark
    return s
end

-- The server's settings. nil: not set up; nil, why: set up but not usable.
function M.load(writedir)
    local path = writedir .. 'Config\\ArmaTAK-TAK-server.lua'
    local src = readAll(path)
    if not src then return nil end
    local chunk = loadstring(src, '@ArmaTAK-TAK-server.lua')
    -- the message would quote a line of the file, which may hold a password
    if not chunk then return nil, 'Config\\ArmaTAK-TAK-server.lua has a typing mistake' end
    local env = {}
    setfenv(chunk, env)
    if not pcall(chunk) then return nil, 'Config\\ArmaTAK-TAK-server.lua could not be read' end
    local t = env.tak_server
    if type(t) ~= 'table' or t.enabled == false then return nil end
    local host = tostring(t.host or ''):match('^%s*(.-)%s*$')
    if host == '' then return nil end
    local port = tonumber(t.port or 8089)
    if host:find('[%s/:@]') and not host:find('^[%x:]+$') then
        return nil, 'tak_server.host must be a name or an address alone, without https:// or a port'
    end
    if not port or port < 1 or port > 65535 or port % 1 ~= 0 then return nil, 'tak_server.port is not a port' end

    local dir = writedir .. 'Config\\ArmaTAK-TAK\\'
    local function file(v, default)
        v = tostring(v or default)
        return (v:match('^%a:[\\/]') or v:match('^\\\\')) and v or dir .. v
    end
    -- only check_name = false turns the name check off: a blank server_name does not
    local name = tostring(t.server_name or ''):match('^%s*(.-)%s*$')
    local cfg = {
        host = host, port = port,
        server_name = t.check_name == false and '' or (name ~= '' and name or host),
        ca = file(t.ca, 'truststore.p12'), ca_password = tostring(t.ca_password or 'atakatak'),
        cert = file(t.cert, 'client.p12'),
        send_viewer_login = t.send_viewer_login ~= false,
    }
    for _, k in ipairs({ 'cert', 'ca' }) do
        local fh = io.open(cfg[k], 'rb')
        if not fh then
            local shown = cfg[k]:sub(1, #writedir) == writedir and cfg[k]:sub(#writedir + 1) or cfg[k]
            return nil, (k == 'cert' and 'your certificate' or 'the server\'s CA file') .. ' is not there: ' .. shown
        end
        fh:close()
    end
    local pw = readAll(dir .. 'password.txt')
    if pw and (pw:sub(1, 2) == '\255\254' or pw:sub(1, 2) == '\254\255') then
        return nil, 'Config\\ArmaTAK-TAK\\password.txt is saved as UTF-16: save it as UTF-8'
    end
    cfg.cert_password = pw and (pw:match('^([^\r\n]*)') or '') or 'atakatak'   -- TAK's own default
    return cfg
end

local function escaped(s)
    return (s:gsub('&', '&amp;'):gsub('"', '&quot;'):gsub('<', '&lt;'):gsub('>', '&gt;'))
end
local function unescaped(s)
    return (s:gsub('&quot;', '"'):gsub('&apos;', "'"):gsub('&lt;', '<'):gsub('&gt;', '>'):gsub('&amp;', '&'))
end
local function unpct(s)
    return (s:gsub('%%(%x%x)', function(h) return string.char(tonumber(h, 16)) end))
end

-- Names in a query that carry a login. The user names are not passwords.
local LOGIN = { user = true, username = true, pass = true, password = true, passwd = true, pwd = true,
                passphrase = true, token = true, auth = true, key = true }
local NAMES = { user = true, username = true }

-- 'a=1&b=2' -> for each pair: its name (decoded, lower case), value and text
local function params(query)
    local pairs_ = query:gmatch('[^&]+')
    return function()
        local part = pairs_()
        if not part then return nil end
        local name, value = part:match('^([^=]*)=?(.*)$')
        return unpct(name):lower(), value, part
    end
end

-- The passwords in a publishing address, in whichever form it takes them:
-- user:pass@host, ?pass= and the like, or an SRT streamid
-- (publish:path:user:pass, or #!::u=user,s=pass).
function M.passwords(url)
    local out = {}
    local function add(p) if p and p ~= '' then out[#out + 1] = p end end
    if type(url) ~= 'string' then return out end
    add(url:match('://[^/@:]*:([^/]*)@'))
    for name, value in params(url:match('%?(.*)$') or '') do
        if name == 'streamid' then
            local sid = unpct(value)
            add(sid:match('^publish:[^:]*:[^:]*:([^:]*)'))
            if sid:find('#!::', 1, true) then add(sid:match('[:,]s=([^,]*)')) end
        elseif LOGIN[name] and not NAMES[name] then
            add(unpct(value))
        end
    end
    return out
end

-- The address without any login in it, or nil when that cannot be told for sure.
local function without_login(url)
    local scheme, rest = url:match('^(%s*%a[%w+.-]*://)(.*)$')
    if not scheme then return nil end
    local auth, tail = rest:match('^([^/?#]*)(.*)$')
    -- an @ further on: a login with / ? or # in it, or one in the query
    if tail:find('@', 1, true) then return nil end
    local path, query = tail:match('^([^?#]*)%??(.*)$')
    local kept = {}
    for name, value, part in params(query) do
        if name == 'streamid' then
            local sid = unpct(value)
            if sid:find('#!::', 1, true) then
                if sid:find('[:,][us]=') then return nil end
            else
                local action, stream = sid:match('^([^:]*):([^:]*):')
                if action then part = 'streamid=' .. action .. ':' .. stream end
            end
        end
        if not LOGIN[name] then kept[#kept + 1] = part end
    end
    return scheme .. auth:gsub('^.*@', '') .. path .. (#kept > 0 and '?' .. table.concat(kept, '&') or '')
end

-- The event as the server gets it. secrets: publish passwords, which must never
-- go there. send_viewer_login false: no login in the video link either.
function M.for_server(xml, send_viewer_login, secrets)
    -- only the video link is looked at: a short password may well be in a callsign
    return (xml:gsub('<__video.-</__video>', function(v)
        local function must_not_go()
            local raw = unescaped(v)
            local plain = unpct(raw)
            -- an address that publishes is not one to watch
            if plain:find('streamid=publish', 1, true) or (plain:find('#!::', 1, true) and plain:find('m=publish', 1, true)) then
                return true
            end
            for _, s in ipairs(secrets or {}) do
                if type(s) == 'string' and s ~= '' then
                    for _, x in ipairs({ s, unpct(s) }) do
                        if raw:find(x, 1, true) or plain:find(x, 1, true) then return true end
                    end
                end
            end
            return false
        end
        if must_not_go() or not send_viewer_login then
            local sure = true
            v = v:gsub('( url=")([^"]*)(")', function(head, url, quote)
                local clean = without_login(unescaped(url))
                if not clean then sure = false; return head .. quote end
                return head .. escaped(clean) .. quote
            end):gsub('( address=")[^"]*@', '%1')
            if not sure or must_not_go() then return '' end
        end
        return v
    end))
end

local Sender = {}
Sender.__index = Sender

-- native: the video DLL. why: from M.load, shown in the window.
function M.new(cfg, native, log)
    return setmetatable({ cfg = cfg, N = native, log = log or function() end, on = false, said = nil }, Sender)
end

function Sender:send(xml, secrets)
    local c, N = self.cfg, self.N
    if not self.on then
        local ok, err = N.tak_start(c.host, c.port, c.cert, c.cert_password, c.ca, c.ca_password, c.server_name)
        if not ok then self:say('TAK Server: ' .. tostring(err)); return end
        self.on = true
    end
    N.tak_send(M.for_server(xml, c.send_viewer_login, secrets))
    self:status()
end

function Sender:say(line)
    if line ~= self.said then self.said = line; self.log(line) end
end

-- For the window; also logs each change.
function Sender:status()
    if not self.on then return self.failed or 'connects when you stream' end
    local state, why = self.N.tak_state()
    local text
    if state == 'open' then text = 'connected, your jet is on it'
    elseif state == 'connecting' then text = 'connecting'
    elseif state == 'retrying' then text = 'not connected: ' .. tostring(why) .. '. Trying again'
    else text = 'not connected: ' .. tostring(why) end
    if state ~= 'connecting' then self:say('TAK Server: ' .. text) end
    return text
end

function Sender:stop()
    if not self.on then return end
    local state, why = self.N.tak_state()
    self.failed = state == 'off' and why ~= '' and ('last try: ' .. why) or nil
    self.on, self.said = false, nil
    self.N.tak_stop()
end

return M
