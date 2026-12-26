-- DCS Data Gateway hub: DCS SERVER hook  (install to Saved Games\DCS\Scripts\Hooks
-- on the DCS server, dedicated or player-hosted)
--
-- Links the DCS server to the gateway hub, on this machine or another: reports the roster,
-- sends each player their pairing line, shows tasking for jets without the
-- mod as F10 marks and group text. Does nothing on a client, or until
-- Saved Games\DCS\Config\ArmaTAK-SADL-hub.lua sets admin_token. See docs/hub.md.
local lfs = require('lfs')
local log = require('log')
local WD = lfs.writedir()
local MODDIR = WD .. 'Mods\\tech\\ArmaTAK-SADL\\'
local function L(level, msg) log.write('ARMATAK_SADL_HUB', level, msg) end

local cfg = {
    enabled = true,
    host = '127.0.0.1',     -- the hub's server_hook port, with the hub on this machine
    port = 17302,
    url = nil,              -- the hub on another machine: its public_url ('wss://...'), used instead of host and port
    pin = nil,              -- with url: the hub's certificate pin (sadl_hub.py --pin)
    admin_token = nil,      -- hub.admin_token from sadl-hub.toml; required
    roster_s = 10,          -- full roster at least this often
    retry_s = 5,            -- reconnect to the hub this often while it is down
    server_name = nil,      -- shown in the hub's log
}
do
    -- not loadfile: it rejects a UTF-8 byte-order mark (Notepad adds one)
    local path = WD .. 'Config\\ArmaTAK-SADL-hub.lua'
    local chunk, lerr
    local fh = io.open(path, 'rb')
    if fh then
        local src = fh:read('*a')
        fh:close()
        if src:sub(1, 3) == '\239\187\191' then src = src:sub(4) end
        chunk, lerr = loadstring(src, '@' .. path)
        if not chunk then L(log.ERROR, 'config not loaded: ' .. tostring(lerr)) end
    end
    if chunk then
        local env = setmetatable({}, { __index = { math = math, string = string, tonumber = tonumber } })
        setfenv(chunk, env)
        local ok, err = pcall(chunk)
        if ok then for k, v in pairs(env) do cfg[k] = v end
        else L(log.ERROR, 'config error: ' .. tostring(err)) end
    end
end
if not cfg.enabled or not cfg.admin_token or cfg.admin_token == '' then
    L(log.INFO, 'hub server hook idle (no Config\\ArmaTAK-SADL-hub.lua admin_token)')
    return
end

package.path = package.path .. ';' .. MODDIR .. 'lua\\?.lua;.\\LuaSocket\\?.lua'
package.cpath = package.cpath .. ';.\\LuaSocket\\?.dll;' .. MODDIR .. 'bin\\?.dll'
local okS, socket = pcall(require, 'socket')
local okF, F = pcall(require, 'armatak_sadl_format')
local okH, HS = pcall(require, 'armatak_hub_server')
if not okS or not okF or not okH then
    L(log.ERROR, 'load failed: ' .. tostring((not okS and socket) or (not okF and F) or HS))
    return
end

pcall(F.rotate_log, WD .. 'Logs\\ArmaTAK-SADL-hub.log')    -- over 5 MB: kept as .log.1
local logFile = io.open(WD .. 'Logs\\ArmaTAK-SADL-hub.log', 'a')
local function hlog(s)
    L(log.INFO, s)
    if logFile then logFile:write(os.date('%H:%M:%S ') .. s .. '\n'); logFile:flush() end
end

-- The host's own pairing (player-hosted server) goes to the client hook in
-- this Lua state; the hooks meet in package.loaded.armatak_dl_shared.
local function localPair(line)
    local shared = package.loaded.armatak_dl_shared
    if shared and shared.hub_pair then shared.hub_pair(line) end
end

-- TLS to a hub on another machine, by the gateway's DLL. Connection 1: on a
-- server that is also flown on, the pilot's own link is connection 0.
local transport = nil
if cfg.url then
    local okN, N = pcall(require, 'armatak_sadl')
    if okN and N.ws_open then
        transport = { open = function(url, pin) return N.ws_open(url, pin, 1) end, send = function(s) return N.ws_send(s, 1) end,
                      poll = function() return N.ws_poll(1) end, close = function() N.ws_close(1) end }
    else hlog('armatak_sadl.dll: ' .. tostring(okN and 'too old' or N)) end
end

local srv = nil
local function isServer()
    local ok, s = pcall(function() return DCS.isServer() end)
    return ok and s
end

local cb = {}
function cb.onSimulationStart()
    if not isServer() then return end
    srv = srv or HS.new{ socket = socket, transport = transport, net = net, DCS = DCS, encode = F.json_encode, decode = F.json_decode,
                         log = hlog, local_pair = localPair, cfg = cfg }
    srv:roster_changed()
    hlog('server mission start')
end
function cb.onSimulationStop()
    if srv then srv:send({ type = 'roster', players = {} }); srv:close(); srv = nil end
end
function cb.onPlayerConnect() if srv then srv:roster_changed() end end
function cb.onPlayerDisconnect() if srv then srv:roster_changed() end end
function cb.onPlayerChangeSlot() if srv then srv:roster_changed() end end
local nextTick = 0
function cb.onSimulationFrame()
    if not srv then return end
    local now = DCS.getRealTime()
    if now < nextTick then return end
    nextTick = now + 0.2
    local ok, err = pcall(srv.tick, srv, now)
    if not ok then hlog('tick error: ' .. tostring(err)) end
end

DCS.setUserCallbacks(cb)
L(log.INFO, 'hub server hook armed (hub ' .. (cfg.url or (cfg.host .. ':' .. cfg.port)) .. ')')
