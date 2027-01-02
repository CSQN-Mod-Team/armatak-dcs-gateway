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

-- The event as the server gets it. secrets: publish passwords, which must never
-- go there. send_viewer_login false: no login in the video link either.
function M.for_server(xml, send_viewer_login, secrets)
    local leak = false
    local function holds(x)
        for _, s in ipairs(secrets or {}) do
            if type(s) == 'string' and s ~= '' and x:find(escaped(s), 1, true) then return true end
        end
        return false
    end
    -- only the video link is looked at: a short password may well be in a callsign
    return (xml:gsub('<__video.-</__video>', function(v)
        leak = holds(v) or v:find('streamid=publish', 1, true) ~= nil
        if leak or not send_viewer_login then
            v = v:gsub('(url="%a[%w+.-]*://)[^"]*@', '%1'):gsub('( address=")[^"]*@', '%1')
        end
        if holds(v) or v:find('streamid=publish', 1, true) then return '' end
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
