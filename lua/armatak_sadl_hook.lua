-- DCS Data Gateway hook  (install to Saved Games\DCS\Scripts\Hooks)
--
-- Receives ArmaTAK's cas_request JSON over UDP and puts the 9-line into the
-- player's A-10C II SADL: J28.2 text on the MSG page and a J12.0 mission
-- assignment on the TAD with WILCO/CANTCO. The pilot's answer goes back as
-- cas_response JSON. See README.md for the wire format and settings.
local lfs = require('lfs')
local log = require('log')
local WD = lfs.writedir()
local MODDIR = WD .. 'Mods\\tech\\ArmaTAK-SADL\\'

local function L(level, msg) log.write('ARMATAK_SADL', level, msg) end

-- ---------------------------------------------------------------- config
local cfg = {
    enabled = true,
    listen_host = '127.0.0.1',  -- where ArmaTAK's "Gateway address" points
    listen_port = 17200,        -- ArmaTAK's "Gateway port"
    reply_host = nil,           -- nil: answer to the sender's address
    reply_port = 17201,         -- cas_status / cas_response go here
    accept_broadcast = false,   -- inject 9-lines that name no aircraft
    match_unit = true,          -- only inject when recipient.dcs_unit is the player's unit
    wilco_hook = true,          -- hook processWilcoCantco to tell WILCO from CANTCO
    sender_tn = nil,            -- fixed 5-digit octal TN for the JTAC (nil: derived per sender)
    poll_interval = 0.2,        -- seconds between queue drains
    pending_timeout_s = 600,    -- tell a tasking's sender 'expired' after this long with no WILCO/CANTCO (0: never)
    pending_max = 8,            -- most unanswered taskings kept per jet; the oldest expires first
    max_age_s = 120,            -- drop a cas_request that waited longer than this to reach the jet (0: never)
    max_skew_s = 3600,          -- and one whose received_ms (the sender's clock) is this far behind (0: never)
    -- Where the Arma terrain sits on the DCS theatre, both ways: the path of
    -- the mission's SRS_A3_Map.hpp (relative to Config\) or a table
    -- { world = 'salkhad', mode = 0, shift = { dlat, dlon } }. Not needed with a hub.
    placement = nil,
    map_coord = nil,            -- function(lat, lon, world) -> lat, lon; wins over placement
    -- Target height on an 'arma' 9-line is the DCS ground at the mapped point.
    -- 'sender' keeps the sender's height in the ELEV text of the 9-line.
    line4_elevation = 'dcs',
    -- Frame of the 9-lines from the datalink inputs (CoT, add-ons): 'wgs84'
    -- when the tablet's map is the DCS theatre, 'arma' or 'arma:<worldName>'
    -- when the tablet is fed by ArmaTAK (placement / map_coord is then applied,
    -- and the CoT and SPI outputs are converted back to the Arma frame).
    link_coord_frame = 'wgs84',
    magvar_correct = true,      -- give 9-line headings in the theatre's variation for the mission date
    geoid_correct = true,       -- convert altitudes between DCS's MSL and CoT's HAE with the EGM96 geoid table
    chat_link = true,           -- accept composer messages from other DCS players over chat
    accept_text = true,         -- composer J28.2 free text
    accept_points = true,       -- composer J3.5 / J12.6 points (experimental)
    point_refresh = 10,         -- seconds between re-sending active points (0: send once)
    j35 = nil,                  -- J3.5 field overrides { d1, d4, d5, i0, i1, i2 }
    j126 = nil,                 -- J12.6 field overrides { a, b, c, d }
    allow_j12_overrides = true, -- composer TGT/MSN "J12.0 lab" column overrides
    -- In-DCS JTAC client: composers that sent this jet anything (or asked with
    -- a 'subscribe') get its SPI over chat while the SADL transmits it.
    spi_to_composers = true,
    spi_chat_min_s = 5,         -- at most one SPI chat message per this many seconds
    subscribe_ttl = 300,        -- seconds a composer stays subscribed without renewing
    -- On the server: load the F10 mark relay (armatak_jtac_marks.lua) into the
    -- mission, so JTAC clients can pick targets from F10 marks. Needs
    -- net.dostring_in (Config\autoexec.cfg, see README); without it, add the
    -- script to the mission with a DO SCRIPT FILE trigger instead.
    mark_relay = true,
    log_file = WD .. 'Logs\\ArmaTAK-SADL.log',
    log_max_bytes = 5 * 1024 * 1024,    -- a bigger log is kept as .log.1 at the next start
    -- Datalink inputs straight from the ATAK plugin (no ArmaTAK needed). A
    -- 9-line received here goes into this client's own jet.
    input_modes = { cot = true },
    cot_input = { group = '239.2.3.1', port = 6969, iface = '' },  -- '' = join on every interface
    -- A CoT 9-line goes into this jet when its <marti><dest> names this jet
    -- (CoT uid DCS-<unit> or its callsign). One sent to everyone goes in only
    -- by this rule: 'single_player' (default: yes in single player, never in
    -- multiplayer, where every pilot would get it), 'always' or 'never'.
    cot_unaddressed = 'single_player',
    -- M6: who may send to each input. Keys: 'gateway' (UDP listen_port) or an
    -- input name ('cot', 'cot_udp', add-on inputs). Each entry is a list of
    -- source addresses; an entry ending in '.' matches a prefix ('192.168.1.').
    -- A missing or empty list accepts anyone, as before.
    input_allow = {},
    -- Composer chat: accept only players on this jet's own side (multiplayer),
    -- and, when chat_allow is non-empty, only these player names.
    chat_same_side = true,
    chat_allow = {},
    -- Optional second CoT input on a plain UDP port, for when another program
    -- (WinTAK) holds 6969 exclusively: point an ATAK UDP output at this PC.
    cot_udp_input = { host = '0.0.0.0', port = nil },              -- port nil: off
    link_retry_s = 5,           -- retry an input that could not bind
    frame_share = 0.05,         -- the most of the game's time the gateway may take: after a slow tick it waits until its
                                -- share is back under this (5 s at most). 0 = never wait
    slow_tick_ms = 50,          -- log a "slow tick" line when one tick of the gateway takes this long (0 = never)
    link_stats_s = 60,          -- log what each input received, and the hooks' tick time, this often
    -- Tell a CoT 9-line's sender (ATAK) the pilot's WILCO / CANTCO, or why it
    -- was rejected, as a direct GeoChat from the jet on the CoT output group.
    cot_reply = true,
    link = { hold_s = 2, match_m = 150, match_s = 600, text_window = 120, repeat_s = 30 },
    -- Datalink outputs: the player's own jet (PPLI) and SPI, once per `interval` s.
    output_modes = { cot = true },
    cot_output = { host = '239.2.3.1', port = 6969, ttl = 1, iface = '', interval = 1, stale_s = 10,
                   type = nil,         -- nil: from the aircraft (armatak_cot_out airframe)
                   callsign = nil },   -- nil: the mission callsign (e.g. 'Hog 1-1')
    -- The jet's SPI, sent as {"type":"spi"} JSON to spi_host:reply_port while
    -- the SADL is transmitting it, and one {"type":"spi_stop"} when it stops.
    -- While it is transmitting it also goes out with the outputs above.
    spi_report = true,
    spi_interval = 1,           -- seconds between SPI reads
    spi_min_move_m = 10,        -- re-send when the SPI moves this far
    spi_refresh_s = 5,          -- and at least this often while transmitting
    spi_host = nil,             -- nil: reply_host, else whoever sends this jet 9-lines (below)
    -- With neither set, the SPI goes to every UDP sender of the last
    -- spi_subscribe_s seconds (a 9-line, or a 'subscribe'), else the last
    -- 9-line sender, else 127.0.0.1.
    spi_subscribe_s = 600,
    -- Optional add-on modules (Lua, in Mods\tech\ArmaTAK-SADL\lua) that add
    -- datalink inputs/outputs through the add-on interface below. One that is
    -- not installed is skipped. See docs/addons.md.
    addons = { 'armatak_links_addon' },
    -- F/A-18C and F-16C (experimental): a 9-line for a jet with no SADL becomes
    -- a stationary Link 16 J3.2 track at the target on the SA / HSD page,
    -- re-sent every l16_refresh_s for l16_life_s. Track numbers from l16_tn_base.
    l16_marker = true,
    l16_refresh_s = 10,
    l16_life_s = 900,
    l16_tn_base = 7000,
    -- JTAC position on the TAD: ATAK self-SA from the CoT inputs becomes a
    -- friendly ground PPLI (K05.01, what DCS's own EPLRS vehicles send).
    -- mode 'inject' puts it into this client's jet; 'proxy' (server, needs
    -- dostring_in) spawns an EPLRS vehicle at the JTAC for every jet; 'both';
    -- 'off'. Other keys: armatak_eplrs.lua / armatak_eplrs_proxy.lua DEFAULTS.
    eplrs = { mode = 'inject' },
    eplrs_proxy = {},
    -- Diagnostics: log the first sadl_tap_per_type messages of each type that
    -- reach the jet's SADL (native datalink traffic). Off by default.
    sadl_tap = false,
    sadl_tap_per_type = 5,
    -- AH-64D (experimental): a 9-line for an Apache becomes IDM free text (the
    -- nine lines over three messages) plus the target as a TG point, rotating
    -- from T(idm_slot_last+1) down to T(idm_slot_first+1). Sender and receiver
    -- IDs come from the mission (TN_IDM_LB of the player and a wingman);
    -- idm_own_id / idm_sender_id are used when the mission has none.
    idm = true,
    idm_slot_first = 40,
    idm_slot_last = 49,
    idm_own_id = '1',
    idm_sender_id = '2',
    -- The IDM subscriber ID the gateway sends as (a 'JTAC'). The Apache accepts a
    -- sender outside its net (tested 2026-12-08 with ID 9). nil: the wingman's ID.
    idm_jtac_id = '9',
    -- On a change of player unit the Apache's IDM is forgotten unless it was
    -- built less than this many seconds ago (then it is the new jet's own).
    idm_fresh_s = 10,
    -- Refuse a Link 16 marker when the jet has not sent its own PPLI for this
    -- long (its communicator may be gone). The jets send one every ~15 s.
    l16_max_age_s = 40,
    -- WAN: link to a gateway hub (docs/hub.md). The server's hub hook sends the
    -- pairing in a hidden chat line when you take a slot; nothing to set. To
    -- pair by hand (testing, or a server without the hub hook) set url, pin
    -- and code. direct_off: while linked, close the direct CoT inputs and stop
    -- the multicast outputs (so WinTAK keeps port 6969 to itself).
    hub = { enabled = true, url = nil, pin = nil, code = nil, direct_off = true,
            pair_from = 1, ping_s = 15, timeout_s = 45 },
    -- Targeting pod video to ATAK (ROVER-style): ffmpeg captures the exported
    -- MFCD that shows the TGP page and streams it; the jet's CoT PPLI tells
    -- ATAK where to watch. The pilot starts it from the TGP tab of the
    -- composer window (Ctrl+Shift+D); enabled = false removes it, autostart
    -- = true streams on every spawn. Every key: armatak_tgp_video.lua
    -- DEFAULTS; set-up: docs/tgp-video.md.
    tgp_video = {},
}

local function loadConfig()
    local path = WD .. 'Config\\ArmaTAK-SADL.lua'
    -- Read it ourselves: Lua 5.1's loadfile rejects a UTF-8 byte-order mark,
    -- which Notepad and PowerShell (-Encoding utf8) add. A file that does not
    -- load used to be skipped silently, leaving every setting at its default.
    local fh = io.open(path, 'rb')
    if not fh then return end
    local src = fh:read('*a')
    fh:close()
    if src:sub(1, 3) == '\239\187\191' then src = src:sub(4) end
    local chunk, lerr = loadstring(src, '@' .. path)
    if not chunk then L(log.ERROR, 'config not loaded: ' .. tostring(lerr)); return end
    local env = setmetatable({}, { __index = { math = math, string = string, tonumber = tonumber } })
    setfenv(chunk, env)
    local ok, err = pcall(chunk)
    if not ok then L(log.ERROR, 'config error: ' .. tostring(err)); return end
    -- Nested settings merge key by key, so `cot_output = { host = '10.0.0.5' }`
    -- keeps the default port; lists (addons) and non-table defaults are replaced.
    local function merge(dst, src)
        for k, v in pairs(src) do
            if type(v) == 'table' and type(dst[k]) == 'table' and v[1] == nil and dst[k][1] == nil then
                merge(dst[k], v)
            else
                dst[k] = v
            end
        end
    end
    merge(cfg, env)
    L(log.INFO, 'config loaded from ' .. path)
end
loadConfig()
do local okG, G = pcall(require, 'armatak_geoid'); if okG then G.enabled = cfg.geoid_correct ~= false end end
if not cfg.enabled then L(log.INFO, 'disabled in config'); return end

-- ---------------------------------------------------------------- modules
package.path = package.path .. ';' .. MODDIR .. 'lua\\?.lua'
package.cpath = package.cpath .. ';' .. MODDIR .. 'bin\\?.dll'
local okF, F = pcall(require, 'armatak_sadl_format')
local okK, K = pcall(require, 'armatak_dl_link')
local okN, N = pcall(require, 'armatak_sadl')
-- Everything here runs on the game's own thread, so a slow call into the DLL
-- is a slow frame. Each native call is timed through this stand-in for the
-- module, and a tick that takes too long names its slowest call in the log
-- (see slowTick). With a DLL that has no clock nothing is timed.
local SLOW = { us = 0, on = false, next = 0, skipped = 0 }
if okN and type(N) == 'table' then
    local raw, made = N, {}
    local function done(k, t, ...)
        local d = raw.now_us() - t
        if d > SLOW.us then SLOW.us, SLOW.name = d, k end
        return ...
    end
    N = setmetatable({}, {
        __index = function(_, k)
            local v = raw[k]
            if type(v) ~= 'function' or k == 'now_us' then return v end
            local w = made[k]
            if not w then
                w = function(...)
                    local f = raw[k]
                    if not (SLOW.on and raw.now_us) then return f(...) end
                    return done(k, raw.now_us(), f(...))
                end
                made[k] = w
            end
            return w
        end,
        __newindex = function(_, k, v) raw[k] = v end,
    })
end
local okI, LI = pcall(require, 'armatak_link_in')
local okC, CO = pcall(require, 'armatak_cot_out')
local okS, SPI = pcall(require, 'armatak_spi')
local okL16, L16 = pcall(require, 'armatak_l16')
if not okL16 then L16 = nil end
local okE, EP = pcall(require, 'armatak_eplrs')
local okX, EPX = pcall(require, 'armatak_eplrs_proxy')
local okTV, TV = pcall(require, 'armatak_tgp_video')
if not okTV then TV = nil end
local okFOV, FOV = pcall(require, 'armatak_pod_fov')
local okIDM, IDM = pcall(require, 'armatak_idm')
if not okIDM then IDM = nil end
local idmSlots = nil   -- rotating TG point slots (armatak_idm.slots)
local idmCm = nil      -- next control-measure slot (50..98)
local idmIds = nil     -- the AH-64D's Point_ID table (false: not readable)
if not okF or not okN or not okK or not okI or not okC or not okS then
    L(log.ERROR, 'load failed: ' .. tostring((not okF and F) or (not okK and K) or (not okI and LI) or (not okC and CO)
        or (not okS and SPI) or N))
    return
end
pcall(F.rotate_log, cfg.log_file, cfg.log_max_bytes)    -- over 5 MB: kept as .log.1
N.open_log(cfg.log_file)
N.log(N.version() .. ' loaded')
-- Map placement (armatak_placement.lua): incoming 'arma' positions go through
-- cfg.map_coord; place.to_arma takes outgoing ones back.
local place = nil
do
    local okP, PL = pcall(require, 'armatak_placement')
    local why = not okP and PL or nil
    if okP then place, why = PL.new({ placement = cfg.placement, map_coord = cfg.map_coord, dir = WD .. 'Config\\' }) end
    if place then cfg.map_coord = place.to_dcs
    elseif cfg.placement or cfg.map_coord then
        N.log('map placement NOT applied: ' .. tostring(why))
        -- a broken placement must not send Arma positions to the jet unshifted
        cfg.map_coord = function() return nil, nil, 'map placement: ' .. tostring(why) end
    end
end

-- A jet position for this client's own outputs: converted back when the
-- tablets work in the Arma frame. -> lat, lon, coord_frame
local function outPos(lat, lon)
    if place and lat and lon and tostring(cfg.link_coord_frame or ''):match('^arma') then
        local a, b = place.to_arma(lat, lon)
        if a then return a, b, place.frame() end
    end
    return lat, lon, 'wgs84'
end
local function outCopy(t)
    if type(t) ~= 'table' or not t.lat then return t, 'wgs84' end
    local c = {}
    for k, v in pairs(t) do c[k] = v end
    local frame
    c.lat, c.lon, frame = outPos(t.lat, t.lon)
    return c, frame
end
-- TGP video streamer (ffmpeg child process; needs DLL 0.7.0's proc_*)
local tgp = nil
local tgpWhy = nil   -- why there is no streamer, for the TGP tab
local tgpHubSend = nil   -- sends to the hub, once the link exists (further down)
local function lfsExists(p) local a = lfs.attributes(p); return a ~= nil and a.mode == 'file' end
local function lfsDir(p)
    local out = {}
    if lfs.attributes(p) == nil then return out end
    for n in lfs.dir(p) do if n ~= '.' and n ~= '..' then out[#out + 1] = n end end
    return out
end
if type(cfg.tgp_video) == 'table' and cfg.tgp_video.enabled == false then
    tgpWhy = 'off in Config\\ArmaTAK-SADL.lua (tgp_video.enabled = false)'
elseif TV and N.proc_start and type(cfg.tgp_video) == 'table' then
    cfg.tgp_video.log_path = cfg.tgp_video.log_path or (WD .. 'Logs\\ArmaTAK-TGP-ffmpeg.log')
    local inst = lfs.currentdir() or ''
    if inst ~= '' and not inst:match('[\\/]$') then inst = inst .. '\\' end
    local page = okFOV and FOV.reader(Export, net, N.log) or nil   -- a cockpit display's text
    tgp = TV.new(cfg.tgp_video, N, N.log, { writedir = WD, installdir = inst ~= '' and inst or nil,
                                         outputs = N.display_outputs,
                                         -- the pod page's text, for its zoom
                                         indication = page,
                                         apache = okFOV and FOV.apache(net, page, N.log) or nil,
                                         player = function() return net.get_player_info(net.get_my_player_id(), 'name') end,
                                         -- a video lease from the server's hub (the link is made further down)
                                         hub_send = function(t) return tgpHubSend ~= nil and tgpHubSend(t) end,
                                         fs = { exists = lfsExists, dir = lfsDir, mod = MODDIR } })
    N.log('video: TGP streaming ready (' .. (tgp.on and 'autostart' or 'start it from the TGP tab') .. '), to ' .. tostring(tgp.ui_address and ('the address saved in the TGP tab (' .. tostring(tgp.ui_address.host) .. ')')
        or tgp.lease and ('a CloudTAK lease from ' .. tostring(tgp.lease.host or tgp.lease.bad))
        or type(tgp.o.mediamtx) == 'table' and ('MediaMTX ' .. tostring(tgp.o.mediamtx.host) .. ' ' .. tostring(tgp.o.mediamtx.path)) or TV.redact(tgp.o.url)))
else
    tgpWhy = TV and 'the installed armatak_sadl.dll is older than 0.7.0 (no proc_start)' or ('module: ' .. tostring(TV))
    N.log('video: TGP streaming off (' .. tgpWhy .. ')')
end
if not okE or not okX then
    N.log('EPLRS off: ' .. tostring((not okE and EP) or EPX))
    EP, EPX = nil, nil
end

-- ---------------------------------------------------------------- state
local sadlReady = false
local nextPoll, nextFind = 0, 0
-- M1: injected taskings awaiting WILCO/CANTCO, oldest first. The jet's answer
-- does not say which mission it is for, so it goes to the newest unanswered
-- tasking (the one the pilot was just shown); older ones stay pending until
-- answered in turn or until pending_timeout_s, when their sender is told.
local pending = {}
local lastWilcoAvail = false
local hooked = false
local points = {}     -- active composer points: id -> { text, next, unit }
local recent = {}     -- 9-lines just handled: id -> { content, t, froms, status, response }
local localQueue = {} -- messages submitted in-process by the composer (loopback)
local spiToComposers  -- defined with pollSpi
local loadMarkRelay   -- defined before the callbacks
local subscribers = {} -- composer player id -> subscription expiry (DCS real time)
local spiChat = { t = -1e9, last = nil }   -- last SPI message sent to composers
local spiSubs, spiLast = {}, nil  -- UDP senders that get the SPI: 'host:port' -> { host, port, exp }
local reasm = K.new_reassembler()
local function newSpiTracker() return SPI.tracker{ min_move_m = cfg.spi_min_move_m, refresh_s = cfg.spi_refresh_s } end
local spiTracker = newSpiTracker()
local spiConv = nil
local nextSpi = 0
local lastSpi, lastSpiWhy = nil, 'not read yet'  -- for ARMATAK_SADL_GATEWAY.spi()
-- Magnetic variation (armatak_wmm.lua). A table: the file is near Lua's limit
-- of upvalues per function.
local MV = {}
do
    local ok, WMM = pcall(require, 'armatak_wmm')
    if ok then MV.wmm = WMM else N.log('magnetic model not loaded: ' .. tostring(WMM)) end
end
-- DCS.getCurrentMission() builds the whole mission as a new Lua table on
-- every call, and a large mission is megabytes of it. What the hook needs
-- from it is read once per mission and kept (the callbacks clear it when a
-- mission starts and stops). A mission that cannot be read yet is asked for
-- again the next time, not remembered as missing.
local missionKept = nil
local function missionInfo()
    if not missionKept then
        local ok, m = pcall(function() return DCS.getCurrentMission().mission end)
        if ok and type(m) == 'table' then missionKept = { date = m.date, theatre = m.theatre, idm = {} } end
    end
    return missionKept
end
-- The mission's map, for the pod video's KLV marking.
if tgp then tgp.dirs.theatre = function() local info = missionInfo(); return info and info.theatre end end
-- AH-64D: its own IDM id and a sender id from the mission's datalink presets,
-- looked up once per aircraft. -> own, sender
local function idmNetIds(unit)
    local info = missionInfo()
    local kept = info and info.idm[unit]
    if kept then return kept.own, kept.sender end
    local mission = nil
    pcall(function() mission = DCS.getCurrentMission().mission end)
    local own, sender = IDM.ids_from_mission(mission, unit, cfg.idm_own_id, cfg.idm_sender_id)
    if info and unit and type(mission) == 'table' then info.idm[unit] = { own = own, sender = sender } end
    return own, sender
end
-- The theatre's variation for the mission date; link.magvar wins.
function MV.theatre(lat, lon)
    if cfg.link and tonumber(cfg.link.magvar) then return tonumber(cfg.link.magvar) end
    if not MV.wmm then return nil end
    local info = missionInfo()
    local year = info and MV.wmm.decimal_year(info.date)
    return year and MV.wmm.declination(lat, lon, year) or nil
end
-- What the sender's tablet used: today's, at the position it shows.
function MV.sender(lat, lon)
    return MV.wmm and MV.wmm.declination(lat, lon, MV.wmm.decimal_year(os.date('!*t'))) or nil
end
function MV.casOpts(own)
    return { own_tn = own, sender_tn = cfg.sender_tn, coord = cfg.map_coord,
             theatre_var = cfg.magvar_correct ~= false and MV.theatre or nil, sender_var = MV.sender }
end

local function newLink()
    local o = {}
    for k, v in pairs(cfg.link or {}) do o[k] = v end
    o.log = function(s) N.log('link: ' .. s) end
    if o.magvar == nil then
        o.magvar = function(lat, lon)
            if cfg.map_coord and tostring(cfg.link_coord_frame or ''):match('^arma') then
                local a, b = cfg.map_coord(lat, lon, tostring(cfg.link_coord_frame):match('^arma:(.+)$'))
                if a and b then lat, lon = a, b end
            end
            local v = MV.theatre(lat, lon)
            if v then return v end
            local info = missionInfo()
            return info and info.theatre and LI.THEATRE_MAGVAR[info.theatre] or 0
        end
    end
    return LI.new(o)
end
local link = newLink()
local function newMarkers()
    return L16 and L16.markers{ refresh_s = cfg.l16_refresh_s, life_s = cfg.l16_life_s, tn_base = cfg.l16_tn_base } or nil
end
local markers = newMarkers()
local l16Hooked = false
if cfg.l16_marker and L16 and N.l16_hook then
    local n, e = N.l16_hook()   -- once per DCS run: it only watches the jets' own Link 16 sends
    l16Hooked = n and true or false
    N.log('L16 marker: send_msg hooks ' .. tostring(n) .. ' ' .. tostring(e or ''))
end
-- The player's Hornet/Viper Link 16 communicator, once the jet has sent its own PPLI.
local function l16Jet()
    if not l16Hooked then return nil, 'Link 16 marker off' end
    local st = N.l16_state()
    if not st then return nil, 'no Link 16 traffic from the jet yet' end
    if not L16.supported(st.module) then return nil, 'Link 16 from ' .. tostring(st.module) .. ' not supported' end
    if type(st.age_s) == 'number' and st.age_s > (cfg.l16_max_age_s or 40) then
        return nil, string.format('Link 16 silent for %.0f s (jet gone or datalink off)', st.age_s)
    end
    return st
end
local eplrs, proxy        -- JTAC PPLI tracker and proxy spawner (new each mission)
local tapped = false
local addons, addonByInput = {}, {}   -- loaded add-ons; input name -> add-on (loadAddons)

-- Hide composer chat lines from the chat window (shared GameGUI state).
pcall(function() if cfg.chat_link then K.install_chat_filter(require('mul_chat')) end end)

local function playerUnitName()
    local ok, name = pcall(function()
        local id = DCS.getPlayerUnit()
        if not id then return nil end
        return DCS.getUnitProperty(id, DCS.UNIT_NAME)
    end)
    return ok and name or nil
end

-- The pod video's view of who the player is: the other crew member of a
-- two-seater sits in slot '<unit>_2', which DCS's unit functions do not know.
-- (One table: this file is near Lua's limit of upvalues per function.)
local CREW = {}
-- The type this PC's own export gives (LoGetSelfData), or nil.
function CREW.own()
    local ok, t = pcall(function()
        if type(Export) == 'table' and Export.LoGetSelfData then return (Export.LoGetSelfData() or {}).Name end
        return net.dostring_in('export', "local s = LoGetSelfData() return s and s.Name or ''")
    end)
    if ok and t ~= '' then return t end
end
-- A server may forbid ownship export: LoGetSelfData then says nothing, in the
-- jet or not.
function CREW.blind()
    local ok, v = pcall(function()
        if type(Export) == 'table' and Export.LoIsOwnshipExportAllowed then return tostring(Export.LoIsOwnshipExportAllowed()) end
        return net.dostring_in('export', "return LoIsOwnshipExportAllowed and tostring(LoIsOwnshipExportAllowed()) or ''")
    end)
    return ok and v == 'false'
end
function CREW.get()
    local okI, id = pcall(DCS.getPlayerUnit)
    local okS, slot = pcall(function() return net.get_player_info(net.get_my_player_id(), 'slot') end)
    id = okI and id or nil
    if not TV then return id, 1 end
    local unit, seat = TV.crew(id, okS and slot or nil)
    -- With no unit id only the slot names the jet, and it does so before the
    -- cockpit loads and after a death too: trust it once this PC has an aircraft.
    if unit and (id or '') == '' and not (CREW.own() or CREW.blind()) then return nil, 1 end
    return unit, seat
end
-- -> unit type, unit name, seat
function CREW.video()
    local id, seat = CREW.get()
    if not id then return nil, nil, seat end
    local function prop(fn, ...) local ok, v = pcall(fn, ...); if ok and v ~= '' then return v end end
    local t = DCS.UNIT_TYPE and prop(DCS.getUnitProperty, id, DCS.UNIT_TYPE) or prop(DCS.getUnitType, id)
    if not t and seat > 1 then t = CREW.own() end
    return t, prop(DCS.getUnitProperty, id, DCS.UNIT_NAME), seat
end

-- The mission's callsign for the player's aircraft ("Hog11" -> "Hog 1-1").
function ARMATAK_FORMAT_CALLSIGN(cs)
    if type(cs) ~= 'string' then return nil end
    cs = cs:match('^%s*(.-)%s*$')
    if cs == '' then return nil end
    local name, a, b = cs:match('^(%a[%a ]-)%s*(%d)%s*%-?%s*(%d)$')
    if name then return name .. ' ' .. a .. '-' .. b end
    return cs
end

local function playerUnitType()
    local ok, t = pcall(function()
        local id = DCS.getPlayerUnit()
        if not id then return nil end
        if DCS.UNIT_TYPE then return DCS.getUnitProperty(id, DCS.UNIT_TYPE) end
        return DCS.getUnitType(id)
    end)
    return ok and t or nil
end

-- own: ask with DCS's own player unit id, which may not name a second seat's jet.
local function missionCallsign(own)
    if not DCS.UNIT_CALLSIGN then return nil end
    local ok, cs = pcall(function()
        local id
        if own then id = DCS.getPlayerUnit() else id = CREW.get() end   -- CREW.get: either seat
        if not id then return nil end
        return DCS.getUnitProperty(id, DCS.UNIT_CALLSIGN)
    end)
    return ok and ARMATAK_FORMAT_CALLSIGN(cs) or nil
end

local function replyAddr(from)
    local host = cfg.reply_host or (from and from:match('^([^:]+)')) or '127.0.0.1'
    return host, cfg.reply_port
end

-- A UDP sender of a 9-line or a 'subscribe' gets this jet's SPI for a while.
-- It listens on reply_port, or on the port it sent from when it says so.
local function spiSubscribe(from, msg, now, isCas)
    if type(from) ~= 'string' then return end
    local host, port = from:match('^([^:]+):(%d+)$')
    if not host then return end
    local sub = { host = host, port = msg.reply_to == 'source' and tonumber(port) or cfg.reply_port,
                  exp = now + (cfg.spi_subscribe_s or 600) }
    local key, n = sub.host .. ':' .. sub.port, 0
    for k, s in pairs(spiSubs) do
        if s.exp < now then spiSubs[k] = nil else n = n + 1 end
    end
    if spiSubs[key] or n < 16 then spiSubs[key] = sub end
    if isCas then spiLast = sub end
end

local function spiTargets(now)
    local set = cfg.spi_host or cfg.reply_host
    if set then return { { host = set, port = cfg.reply_port } } end
    local keys, out = {}, {}
    for k, s in pairs(spiSubs) do if s.exp >= now then keys[#keys + 1] = k end end
    table.sort(keys)
    for _, k in ipairs(keys) do out[#out + 1] = spiSubs[k] end
    if #out == 0 then out[1] = spiLast or { host = '127.0.0.1', port = cfg.reply_port } end
    return out
end

-- What the CoT sender reads for a gateway answer; nil for a plain "delivered".
local function replyText(tbl, who)
    who = who or 'DCS'
    if tbl.type == 'cas_response' and tbl.response then
        return who .. ': ' .. tostring(tbl.response)
            .. (tbl.seconds and string.format(' after %.0f s', tbl.seconds) or '')
    elseif tbl.type == 'cas_status' and tbl.status == 'rejected' then
        return who .. ': 9-line REJECTED, ' .. tostring(tbl.reason or 'no reason given')
    end
    return nil
end

-- `from` is the sender: 'host:port' (UDP), { chat = playerId } (composer on
-- another client) or { fn = function(tbl) } (composer in this client).
local hub = nil         -- link to the gateway hub (armatak_hub_link), created below
local directOff = false -- direct CoT inputs/outputs closed while the hub is linked
local function reply(from, tbl)
    tbl.version = 1
    if type(from) == 'table' and from.hub then
        tbl.ref = from.ref
        local ok, err = false, 'no hub link'
        if hub then ok, err = hub:send(tbl) end
        N.log('reply hub ' .. tostring(from.ref) .. ' ' .. F.json_encode(tbl) .. (ok and '' or (' FAILED ' .. tostring(err))))
        return
    end
    local json = F.json_encode(tbl)
    if type(from) == 'table' and from.link then
        -- Datalink input: log it, and tell a CoT sender in a chat message.
        N.log('reply ' .. from.link .. ' ' .. tostring(from.src) .. ' ' .. json)
        if from.sender_uid and from.sender_uid ~= '' and cfg.cot_reply ~= false and cfg.cot_output then
            local text = replyText(tbl, missionCallsign() or tbl.dcs_unit)
            if text then
                local co = cfg.cot_output
                local pos = ARMATAK_OWNSHIP and outCopy(ARMATAK_OWNSHIP()) or nil
                local two = pos and (pos.seat or 1) > 1   -- a second seat answers as its own contact
                local xml = CO.geochat({ from_uid = two and CO.uid(pos.unit, pos.seat) or CO.uid(tbl.dcs_unit or playerUnitName()),
                    from_callsign = two and CO.callsign(pos) or missionCallsign() or tbl.dcs_unit or 'DCS', to_uid = from.sender_uid,
                    from_type = (CO.airframe(CREW.video() or playerUnitType(), co.type)),
                    to_callsign = from.sender, text = text, lat = pos and pos.lat, lon = pos and pos.lon }, os.time())
                if xml then
                    local ok, err = N.send_to(co.host, co.port, xml, co.iface or '', co.ttl or 1)
                    N.log('reply chat to ' .. from.sender_uid .. ': ' .. tostring(text) .. (ok and '' or (' FAILED ' .. tostring(err))))
                end
            end
        end
        return
    elseif type(from) == 'table' and from.fn then
        local ok, err = pcall(from.fn, tbl)
        N.log('reply local ' .. json .. (ok and '' or (' FAILED ' .. tostring(err))))
        return
    elseif type(from) == 'table' and from.chat then
        local ok, err = pcall(function()
            for _, line in ipairs(K.chunks(json, K.new_id(DCS.getRealTime()), from.unit)) do
                net.send_chat_to(line, from.chat)
            end
        end)
        N.log('reply chat ' .. tostring(from.chat) .. ' ' .. json .. (ok and '' or (' FAILED ' .. tostring(err))))
        return
    end
    local host, port = replyAddr(from)
    local ok, err = N.send(host, port, json)
    N.log('reply ' .. host .. ':' .. port .. ' ' .. json .. (ok and '' or (' FAILED ' .. tostring(err))))
end

local sadlUnit = nil  -- player unit the SADL was found for

-- A death, respawn or slot change in multiplayer builds a new cockpit without
-- a simulation stop and frees the old SADL. Re-find it on every poll tick
-- while one is in use (cheap), so nothing is ever injected into a freed one.
local function revalidateSadl()
    if not sadlReady then return end
    local ok, changed = N.find_sadl()
    local unit = playerUnitName()
    if ok and not changed and unit == sadlUnit then return end
    N.log(ok and ('SADL changed (unit ' .. tostring(sadlUnit) .. ' -> ' .. tostring(unit) .. '): dropping pending 9-line and points')
        or ('SADL gone (' .. tostring(changed) .. '): dropping pending 9-line and points'))
    pending, lastWilcoAvail = {}, false
    points, recent = {}, {}
    pcall(N.wilco_events)   -- answers from the old jet
    sadlReady = ok and true or false
    sadlUnit = unit
end

-- N1: the Hornet/Viper Link 16 and Apache IDM communicators die with the jet
-- just like the SADL. On any change of player unit forget both, and the old
-- jet's Link 16 markers and IDM slots. The new jet's own PPLI finds its Link 16
-- communicator again; an Apache IDM built moments ago is the new jet's and kept.
local dlUnit = false  -- player unit the Link 16 / IDM pointers belong to (false: not seen yet)
local function revalidateDatalinks()
    local unit = playerUnitName()
    if dlUnit == false then dlUnit = unit; return end
    if unit == dlUnit then return end
    N.log('player unit changed (' .. tostring(dlUnit) .. ' -> ' .. tostring(unit) .. '): forgetting Link 16 / IDM communicators')
    dlUnit, recent = unit, {}
    if N.l16_reset then N.l16_reset() end
    if N.idm_reset then N.idm_reset(cfg.idm_fresh_s or 10) end
    markers = newMarkers()
    idmSlots = nil
end

local function ensureSadl(now, force)
    if sadlReady then return true end
    if not force and now < nextFind then return false, 'retrying' end
    nextFind = now + 2
    local ok, why = N.find_sadl()
    if not ok then return false, why end
    sadlReady, sadlUnit = true, playerUnitName()
    local st = N.state() or {}
    N.log('SADL found, joined=' .. tostring(st.joined) .. ' own_tn=' .. tostring(st.own_tn))
    if cfg.wilco_hook and not hooked then
        local h, e = N.hook_wilco()
        hooked = h and true or false
        N.log('WILCO hook: ' .. tostring(h) .. ' ' .. tostring(e))
    end
    return true
end

local function expired(p, why)
    N.log('tasking ' .. tostring(p.id) .. ' expired: ' .. why)
    reply(p.from, { type = 'cas_status', id = p.id, dcs_unit = p.dcs_unit, status = 'expired', reason = why })
end

local function addPending(entry, now)
    for i = #pending, 1, -1 do
        if pending[i].id == entry.id then table.remove(pending, i) end   -- a resend replaces its older copy
    end
    pending[#pending + 1] = entry
    lastWilcoAvail = false
    while #pending > math.max(1, cfg.pending_max or 8) do
        expired(table.remove(pending, 1), 'more than ' .. tostring(cfg.pending_max) .. ' taskings unanswered')
    end
    if #pending > 1 then N.log(#pending .. ' taskings unanswered; the next WILCO/CANTCO goes to ' .. tostring(entry.id)) end
end

local function expirePending(now)
    local limit = cfg.pending_timeout_s or 0
    if limit <= 0 then return end
    local i = 1
    while i <= #pending do
        local p = pending[i]
        if now - p.t > limit then
            table.remove(pending, i)
            expired(p, string.format('no WILCO/CANTCO in %.0f s', now - p.t))
        else i = i + 1 end
    end
end

-- DCS terrain height in metres MSL, or nil when the terrain cannot be asked.
local function groundM(lat, lon)
    local ok, h = pcall(function()
        local T = require('terrain')
        local x, z = T.convertLatLonToMeters(lat, lon)
        return T.GetHeight(x, z)
    end)
    return ok and type(h) == 'number' and h or nil
end

local function casFields(msg, own)
    local o = MV.casOpts(own)
    o.ground, o.line4 = groundM, cfg.line4_elevation
    return F.from_cas_request(msg, o)
end

-- cas_status "delivered" says which height went to the jet.
local function withElevation(f, t)
    t.elevation_ft = math.floor(f.elevation_ft + 0.5)
    t.elevation_source = f.elevation_source
    return t
end

-- Why a 9-line is too old to inject, or nil. `meta.age` is how long it took to
-- get here, measured on one clock: in the gateway's own queue (direct mode) or
-- from the hub (which has then checked the sender's clock itself). received_ms
-- is stamped by the sender's PC, so it only bounds the wildly old.
local skewSeen, skewCount = {}, 0
local function staleReason(msg, meta)
    local maxAge = cfg.max_age_s or 0
    if meta.age and maxAge > 0 and meta.age > maxAge then
        return string.format('stale: waited %.0f s %s', meta.age, meta.hub and 'between the hub and this jet' or 'in the gateway')
    end
    if meta.hub and meta.age then return nil end
    local sent = type(msg.received_ms) == 'number' and msg.received_ms > 1e12 and msg.received_ms / 1000 or nil
    if not sent then return nil end
    local behind = os.time() - sent
    if meta.sender and not skewSeen[meta.sender] then
        if skewCount >= 256 then skewSeen, skewCount = {}, 0 end
        skewSeen[meta.sender], skewCount = true, skewCount + 1
        N.log(string.format("sender %s: its clock is %.0f s %s this PC's", meta.sender, math.abs(behind), behind >= 0 and 'behind' or 'ahead of'))
    end
    local maxSkew = cfg.max_skew_s or 0
    if maxSkew > 0 and behind > maxSkew then
        return string.format("stale: the sender's clock is %.0f s behind this PC's, or the 9-line is that old", behind)
    end
    return nil
end

-- The same 9-line can come from several ArmaTAK clients at once (multicast,
-- chat relay, TAK Server sync). Within repeat_s an identical one is not put in
-- the jet again; its sender hears what the first hears. A changed one is an
-- edit and goes in.
-- nil when `from` sent a repeat (now handled), else the `from` to answer: one
-- that passes each reply on to every sender of this 9-line.
local function oncePerNineLine(msg, from, now)
    local window = (cfg.link and cfg.link.repeat_s) or 30
    for id, e in pairs(recent) do if now - e.t > window then recent[id] = nil end end
    if msg.id == nil or msg.id == F.null or type(msg.nineline) ~= 'table' then return from end
    local id = tostring(msg.id)
    local content = F.json_encode({ msg.nineline, msg.coord_frame })
    local host = replyAddr(from)
    local e = recent[id]
    if e and e.status and e.content == content then
        N.log('9-line ' .. id .. ' from ' .. from .. ' repeats one just handled, not injected again')
        if not e.froms[host] then
            e.froms[host] = from
            for _, tbl in ipairs({ e.status, e.response }) do reply(from, tbl) end
        end
        return nil
    end
    e = { content = content, t = now, froms = { [host] = from } }
    recent[id] = e
    return { fn = function(tbl)
        if tbl.type == 'cas_response' then e.response = tbl
        elseif tbl.type == 'cas_status' then
            e.status = tbl
            -- not delivered: a resend may try again
            if tbl.status == 'rejected' and recent[id] == e then recent[id] = nil end
        end
        for _, f in pairs(e.froms) do reply(f, tbl) end
    end }
end

local function handleCas(msg, from, now, meta)
    local unit = playerUnitName()
    local stale = staleReason(msg, meta or {})
    if stale then
        N.log('ignored 9-line ' .. tostring(msg.id) .. ', ' .. stale)
        reply(from, { type = 'cas_status', id = msg.id, status = 'rejected', reason = stale })
        return
    end
    local want = type(msg.recipient) == 'table' and msg.recipient.dcs_unit or nil
    if want == F.null then want = nil end
    if not want and not cfg.accept_broadcast then
        N.log('ignored broadcast 9-line ' .. tostring(msg.id)); return
    end
    if want and cfg.match_unit and unit and want ~= unit then
        N.log('ignored 9-line for ' .. tostring(want) .. ' (player unit is ' .. tostring(unit) .. ')'); return
    end
    spiSubscribe(from, msg, now, true)
    if type(from) == 'string' then       -- UDP; the hub and the CoT input do their own
        from = oncePerNineLine(msg, from, now)
        if not from then return end
    end
    local okS, why = ensureSadl(now, true)
    if not okS and cfg.idm and IDM and N.idm_state and N.idm_state() then
        -- AH-64D: the 9-line as IDM free text plus a TG point
        local f, err = casFields(msg, '')
        if not f then
            reply(from, { type = 'cas_status', id = msg.id, dcs_unit = want or unit, status = 'rejected', reason = err })
            return
        end
        local own, src = idmNetIds(unit)
        if cfg.idm_jtac_id then src = tostring(cfg.idm_jtac_id) end
        idmSlots = idmSlots or IDM.slots(cfg.idm_slot_first, cfg.idm_slot_last)
        local slot = idmSlots:take()
        local ident = string.format('T%02d', slot + 1)
        local msgs = IDM.nine_line_texts(src, own, f, ident, F.ddm)
        local sym = IDM.threat_symbol and IDM.threat_symbol(f.description) or nil
        msgs[#msgs + 1] = IDM.target_point(src, own, slot, f.lat, f.lon, (f.elevation_ft or 0) / 3.28084, sym)
        local okAll, lastErr = true, nil
        for _, m in ipairs(msgs) do
            local ok, e = N.idm_inject(m)
            if not ok then okAll, lastErr = false, e end
        end
        N.log(string.format('IDM 9-line %s: %s from %s to %s, %d messages -> %s %s', tostring(f.id), ident,
            tostring(src), tostring(own), #msgs, tostring(okAll), tostring(lastErr or '')))
        reply(from, withElevation(f, { type = 'cas_status', id = f.id, dcs_unit = want or unit,
                      status = okAll and 'delivered' or 'rejected', reason = (not okAll) and tostring(lastErr) or nil,
                      link = 'idm', point = ident }))
        return
    end
    if not okS then
        -- Hornet / Viper: the target as a Link 16 track on the SA / HSD page
        local jet, whyL = l16Jet()
        if jet then
            local f, err = casFields(msg, '')
            if not f then
                reply(from, { type = 'cas_status', id = msg.id, dcs_unit = want or unit, status = 'rejected', reason = err })
                return
            end
            local tn, mk = markers:add(f.id, f.lat, f.lon, f.elevation_ft, now)
            local ok, e = N.l16_inject(L16.track_text(tn, f.lat, f.lon, f.elevation_ft))
            N.log(string.format('L16 marker %s: TN %d at %.5f %.5f -> %s %s', tostring(f.id), tn, f.lat, f.lon, tostring(ok), tostring(e or '')))
            if ok then mk.sent = now end
            reply(from, withElevation(f, { type = 'cas_status', id = f.id, dcs_unit = want or unit,
                          status = ok and 'delivered' or 'rejected', reason = (not ok) and tostring(e) or nil,
                          link = 'l16_marker', track_number = tn }))
            return
        end
        reply(from, { type = 'cas_status', id = msg.id, dcs_unit = want or unit, status = 'rejected',
                      reason = 'no SADL: ' .. tostring(why) .. '; no Link 16: ' .. tostring(whyL) })
        return
    end
    local st = N.state() or {}
    local own = st.own_tn or ''
    local f, err = casFields(msg, own)
    if not f then
        reply(from, { type = 'cas_status', id = msg.id, dcs_unit = want or unit, status = 'rejected', reason = err })
        return
    end
    local ok1, e1 = N.inject(F.nine_line_text(f, own))
    local ok2, e2 = N.inject(F.mission_assignment_text(f, own))
    if ok1 and ok2 then
        addPending({ id = f.id, dcs_unit = want or unit, from = from, t = now }, now)
        reply(from, withElevation(f, { type = 'cas_status', id = f.id, dcs_unit = want or unit, status = 'delivered', sender_tn = f.sender_tn, own_tn = own }))
    else
        sadlReady = false
        reply(from, { type = 'cas_status', id = f.id, dcs_unit = want or unit, status = 'rejected', reason = tostring(e1 or e2) })
    end
end

local function answer(response, now)
    local p = table.remove(pending)   -- the newest unanswered tasking
    if not p then N.log(response .. ' with no pending 9-line'); return end
    reply(p.from, { type = 'cas_response', id = p.id, dcs_unit = p.dcs_unit, response = response,
        seconds = math.floor((now - p.t) * 10 + 0.5) / 10 })
    if #pending > 0 then N.log(response .. ' credited to ' .. tostring(p.id) .. '; ' .. #pending .. ' older tasking(s) still unanswered') end
end

-- Composer message (dl_message) from a Combined Arms player or the pilot.
local function handleDl(msg, from, now)
    local unit = playerUnitName()
    local want = type(msg.recipient) == 'table' and msg.recipient.dcs_unit or nil
    if want == F.null then want = nil end
    local function status(st, extra)
        local t = { type = 'dl_status', id = msg.id, kind = msg.kind, dcs_unit = want or unit, status = st }
        for k, v in pairs(extra or {}) do t[k] = v end
        reply(from, t)
    end
    -- ArmaTAK's 'subscribe' names no aircraft: it wants the SPI of whoever hears it
    -- (and, from a hub, the jet list).
    if msg.kind == 'subscribe' and (not want or not unit or want == unit) then spiSubscribe(from, msg, now) end
    if not want then
        if msg.kind ~= 'subscribe' then N.log('ignored composer message with no recipient ' .. tostring(msg.id)) end
        return
    end
    if cfg.match_unit and unit and want ~= unit then
        N.log('ignored composer message for ' .. tostring(want) .. ' (player unit is ' .. tostring(unit) .. ')'); return
    end
    if type(from) == 'table' and from.chat then subscribers[from.chat] = now + (cfg.subscribe_ttl or 300) end
    if msg.kind == 'subscribe' then
        -- A JTAC client watching this jet: answer with the current SPI, if any.
        if cfg.spi_to_composers and spiChat.last and type(from) == 'table' then reply(from, spiChat.last) end
        return
    end
    if msg.kind == 'idm_point' then
        -- AH-64D: { ident = 'EU'|'FU'|'TG'|'ZU'|..., lat, lon, alt_m?, slot? } as a control
        -- measure (C51-C99) or target/threat (T01-T50) on the TSD
        if not (cfg.idm and IDM and N.idm_state and N.idm_state()) then
            return status('rejected', { reason = 'no AH-64D IDM' })
        end
        if idmIds == nil then
            local base = lfs.currentdir() or ''
            if not base:match('[\\/]$') then base = base .. '\\' end
            idmIds = IDM.load_point_ids(base .. 'Mods\\aircraft\\AH-64D\\Cockpit\\Scripts\\Computers\\DTU\\DataTypes.lua') or false
        end
        local kind, code, note = IDM.classify(tostring(msg.ident or 'TG'):upper(), idmIds or nil, msg.as)
        local lat, lon = F.num(msg.lat), F.num(msg.lon)
        if not kind then return status('rejected', { reason = code }) end
        if not lat or not lon or lat < -90 or lat > 90 or lon < -180 or lon > 180 then
            return status('rejected', { reason = 'lat/lon missing or out of range' })
        end
        local slotIn = F.num(msg.slot)
        if msg.slot ~= nil and msg.slot ~= F.null and not slotIn then return status('rejected', { reason = 'bad slot' }) end
        local own, src = idmNetIds(unit)
        if cfg.idm_jtac_id then src = tostring(cfg.idm_jtac_id) end
        if msg.sender_id and msg.sender_id ~= F.null then src = tostring(msg.sender_id) end
        local text, label
        local okT, eT = pcall(function()
            if kind == 'cm' then
                -- from C99 down: missions fill control measures from C51 up
                idmCm = idmCm or 98
                local slot = slotIn or idmCm
                if not slotIn then idmCm = idmCm <= 50 and 98 or idmCm - 1 end
                text, label = IDM.control_measure(src, own, slot, code, lat, lon, F.num(msg.alt_m) or 0), string.format('C%02d', slot + 1)
            else
                idmSlots = idmSlots or IDM.slots(cfg.idm_slot_first, cfg.idm_slot_last)
                local slot = slotIn or idmSlots:take()
                text, label = IDM.target_point(src, own, slot, lat, lon, F.num(msg.alt_m) or 0, code), string.format('T%02d', slot + 1)
            end
        end)
        if not okT then return status('rejected', { reason = tostring(eT) }) end
        local ok, e = N.idm_inject(text)
        N.log('IDM point ' .. tostring(msg.ident) .. ' -> ' .. tostring(label) .. ': ' .. tostring(ok) .. ' ' .. tostring(e or ''))
        return status(ok and 'delivered' or 'rejected', { reason = (not ok) and tostring(e) or nil, point = label, note = note })
    end
    if msg.kind == 'text' and not cfg.accept_text then return status('rejected', { reason = 'text disabled' }) end
    if (msg.kind == 'point' or msg.kind == 'drop') and not cfg.accept_points then
        return status('rejected', { reason = 'points disabled' })
    end
    local okS, why = ensureSadl(now, true)
    if not okS then
        -- Not an A-10C II: the composer's messages take the Apache / Hornet routes.
        local apache = cfg.idm and IDM and N.idm_state and N.idm_state() and true or false
        local jet = (not apache) and l16Jet() or nil
        if msg.kind == 'nine_line' or msg.kind == 'mission' then
            if apache or jet then
                -- the same paths as an ATAK 9-line (handleCas): IDM texts + point, or the J3.2 marker
                local elev = F.num(msg.elev_ft)     -- feet MSL; nil: use the DCS terrain
                local nl = type(msg.nineline) == 'table' and F.msl_nineline(msg.nineline) or {
                    lat = msg.lat, lon = msg.lon, hae = elev and elev / 3.28083989501, alt_ref = 'msl',
                    ip_name = 'N/A', description = (msg.text and msg.text ~= '' and msg.text) or 'TARGET',
                    friendly_text = 'SEE JTAC', sender = msg.from }
                return handleCas({ type = 'cas_request', id = msg.id, recipient = msg.recipient, nineline = nl,
                                   coord_frame = msg.coord_frame or 'wgs84' }, from, now)
            end
        elseif msg.kind == 'text' and apache then
            local own, src = idmNetIds(unit)
            if cfg.idm_jtac_id then src = tostring(cfg.idm_jtac_id) end
            local lines, okAll, lastErr = msg.lines or {}, true, nil
            for i = 1, math.max(1, math.ceil(#lines / IDM.LINES_PER_TEXT)) do
                local chunk = {}
                for j = 1, IDM.LINES_PER_TEXT do chunk[j] = lines[(i - 1) * IDM.LINES_PER_TEXT + j] end
                local ok, e = N.idm_inject(IDM.free_text(src, own, msg.from or 'JTAC', chunk))
                if not ok then okAll, lastErr = false, e end
            end
            return status(okAll and 'delivered' or 'rejected', { reason = (not okAll) and tostring(lastErr) or nil })
        elseif msg.kind == 'point' and apache then
            msg.kind, msg.ident, msg.alt_m = 'idm_point', 'TG', (F.num(msg.elev_ft) or 0) / 3.28083989501
            return handleDl(msg, from, now)
        elseif msg.kind == 'point' and jet then
            local lat, lon, alt = F.num(msg.lat), F.num(msg.lon), F.num(msg.elev_ft) or 0
            if not lat or not lon or lat < -90 or lat > 90 or lon < -180 or lon > 180 then
                return status('rejected', { reason = 'lat/lon missing or out of range' })
            end
            local tn, mk = markers:add(msg.id, lat, lon, alt, now)
            local ok, e = N.l16_inject(L16.track_text(tn, lat, lon, alt))
            if ok then mk.sent = now end
            return status(ok and 'delivered' or 'rejected', { reason = (not ok) and tostring(e) or nil, track_number = tn })
        end
        local what = apache and 'AH-64D' or jet and 'Link 16 jet' or 'jet'
        return status('rejected', { reason = tostring(msg.kind) .. ' not supported for this ' .. what .. ' (no SADL: ' .. tostring(why) .. ')' })
    end
    local own = (N.state() or {}).own_tn or ''
    local r, err = F.from_dl_message(msg, { own_tn = own, sender_tn = cfg.sender_tn, j35 = cfg.j35, j126 = cfg.j126,
        allow_j12_overrides = cfg.allow_j12_overrides, coord = cfg.map_coord })
    if not r then return status('rejected', { reason = err }) end
    if r.drop then
        local n = 0
        for id in pairs(points) do
            if r.drop == '*' or id == r.drop then points[id] = nil; n = n + 1 end
        end
        N.log('dropped ' .. n .. ' point(s) ' .. r.drop)
        return status('delivered', { note = n .. ' point(s) dropped' })
    end
    for _, text in ipairs(r.msgs) do
        local ok, e = N.inject(text)
        N.log('inject ' .. text .. ' -> ' .. tostring(ok) .. (ok and '' or (' ' .. tostring(e))))
        if not ok then sadlReady = false; return status('rejected', { reason = tostring(e) }) end
    end
    if r.point then
        points[r.point.id] = { text = r.point.text, next = now + (cfg.point_refresh or 0), unit = want }
    end
    if r.wants_answer then
        addPending({ id = msg.id, dcs_unit = want, from = from, t = now, kind = msg.kind }, now)
    end
    status('delivered', { sender_tn = r.sender_tn, own_tn = own })
end

local function dispatch(msg, from, now, meta)
    if type(msg) ~= 'table' then return end
    if msg.type == 'cas_request' then handleCas(msg, from, now, meta)
    elseif msg.type == 'dl_message' then handleDl(msg, from, now)
    elseif msg.type ~= 'keepalive' then   -- ArmaTAK's, for a hub behind a router
        N.log('ignored message type ' .. tostring(msg.type))
    end
end

-- In-process API for the composer hook when it targets this client's own jet.
-- Each DCS hook file runs in its own environment, so globals set by one hook
-- are not seen by another (found in game 2026-12-08). The hooks share
-- `package`, so they meet in package.loaded.armatak_dl_shared.
local SHARED = package.loaded.armatak_dl_shared or {}
package.loaded.armatak_dl_shared = SHARED
-- How long the hooks' own work takes inside DCS, for the 60 s stats line. The
-- clock is the DLL's (now_us, microseconds); with a DLL that has none, nothing
-- is measured. The composer window reports its own share with tick_note.
local tickStats, TICK_NAMES = {}, { 'gateway', 'composer' }
local function tickNote(name, us)
    if type(us) ~= 'number' or not (us >= 0) then return end
    local t = tickStats[name]
    if not t then t = { n = 0, sum = 0, max = 0 }; tickStats[name] = t end
    t.n, t.sum = t.n + 1, t.sum + us
    if us > t.max then t.max = us end
end
-- The line for the period that just ended (nil when nothing was measured);
-- the next period starts from nothing.
local function tickLine()
    local parts = {}
    for _, name in ipairs(TICK_NAMES) do
        local t = tickStats[name]
        if t and t.n > 0 then
            parts[#parts + 1] = string.format('%s mean %.0f us, max %.0f us, %.0f ticks', name, t.sum / t.n, t.max, t.n)
            t.n, t.sum, t.max = 0, 0, 0
        end
    end
    if #parts > 0 then return 'tick time: ' .. table.concat(parts, '; ') end
end

ARMATAK_SADL_GATEWAY = {
    -- The DLL's clock in microseconds (nil when the DLL has none), and where
    -- the composer window says how long its own tick took.
    now_us = function() if N.now_us then return N.now_us() end end,
    tick_note = tickNote,
    submit = function(msg, onReply)
        localQueue[#localQueue + 1] = { msg = msg, from = { fn = onReply } }
        return true
    end,
    unit = function() return playerUnitName() end,
    -- Latest SPI snapshot (see armatak_spi.lua), or nil, reason.
    spi = function() if lastSpi then return lastSpi end return nil, lastSpiWhy end,
}
SHARED.gateway = ARMATAK_SADL_GATEWAY
-- TGP video, for the composer window's TGP tab.
ARMATAK_SADL_GATEWAY.tgp_status = function()
    if not tgp then return { enabled = false, why = tgpWhy } end
    local okT, now = pcall(DCS.getRealTime)
    local t, name, seat = CREW.video()
    return tgp:status(okT and now or nil, t, name, seat)
end
ARMATAK_SADL_GATEWAY.tgp_set = function(on)
    if not tgp then return false, tgpWhy end
    tgp:set_on(on)
    return true
end
-- The TGP tab's DISPLAY button. -> ok, why
ARMATAK_SADL_GATEWAY.tgp_display = function()
    if not tgp then return false, tgpWhy end
    local t, _, seat = CREW.video()
    return tgp:next_display(t, seat)
end
-- The TGP tab's own stream address (a pasted CloudTAK lease). -> ok, why
ARMATAK_SADL_GATEWAY.tgp_klv = function(on)
    if not tgp then return false, tgpWhy end
    return tgp:set_klv(on)
end
ARMATAK_SADL_GATEWAY.tgp_address = function(text, viewer)
    if not tgp then return false, tgpWhy end
    return tgp:set_address(text, viewer)
end
ARMATAK_SADL_GATEWAY.tgp_address_clear = function()
    if not tgp then return false, tgpWhy end
    return tgp:clear_address()
end

-- Runs a command without a window or console, e.g. the daily update check
-- (composer hook). It ends with DCS. -> id | nil, why
ARMATAK_SADL_GATEWAY.run_hidden = function(cmd)
    if not N.proc_start then return nil, 'DLL without proc_start' end
    return N.proc_start(cmd, '', 'below_normal')
end

-- ---------------------------------------------------------------- hub link (WAN)
local okHL, HL = pcall(require, 'armatak_hub_link')
local function newHub()
    local h = cfg.hub or {}
    if not h.enabled then return nil end
    if not okHL or not N.ws_open then N.log('hub: not available (' .. tostring(okHL and 'DLL without ws_open' or HL) .. ')'); return nil end
    return HL.new{ transport = { open = N.ws_open, send = N.ws_send, poll = N.ws_poll, close = N.ws_close },
        encode = F.json_encode, decode = F.json_decode, log = function(s) N.log('hub: ' .. s) end,
        hello = function() return { unit = playerUnitName(), mod = 'armatak-sadl', dll = N.version() } end,
        ping_s = h.ping_s, timeout_s = h.timeout_s }
end
hub = newHub()
tgpHubSend = function(t)
    if not hub or not hub:linked() then return false end
    return (hub:send(t)) and true or false
end

local function hubPair(line, how)
    if not hub then return end
    local p = HL.parse_pair(line)
    if not p then N.log('hub: bad pairing line via ' .. how); return end
    local okT, now = pcall(DCS.getRealTime)
    if hub:pair(p, okT and now or 0) then N.log('hub: pairing via ' .. how .. ' for ' .. tostring(p.unit) .. ' at ' .. p.url) end
end
SHARED.hub_pair = function(line) hubPair(line, 'host') end
ARMATAK_SADL_GATEWAY.hub = function() return hub and hub:status() or 'hub off' end

-- ---------------------------------------------------------------- datalink inputs
local function hex(s, max)
    local n = math.min(#s, max or 64)
    return (s:sub(1, n):gsub('.', function(c) return string.format('%02x', c:byte()) end)) .. (#s > n and '..' or '')
end

-- Input listeners. One that cannot bind (e.g. WinTAK holds 6969 with
-- SO_EXCLUSIVEADDRUSE, error 10013) is retried every `link_retry_s`; the log
-- only notes a change of state (failed -> failed with another error, -> open).
local linkFailed = {}     -- name -> last error
local nextLinkRetry = 0
local LINK_INPUTS = { 'cot', 'cot_udp' }   -- add-ons append theirs (loadAddons)

local function bindHint(err)
    err = tostring(err)
    if err:find('10013', 1, true) or err:find('10048', 1, true) then
        return ' - another program holds this port exclusively (WinTAK?). Close it, or set'
            .. ' cot_udp_input.port and point an ATAK UDP output at this PC'
    end
    return ''
end

-- What each input received, logged every `link_stats_s`, so the log shows
-- whether anything arrives at all. Our own CoT (uid DCS-...) comes back over
-- multicast loopback: seeing it but nothing else means the listener works and
-- the tablet's traffic does not reach this PC.
local inStats = {}        -- name -> { n, nl, own, bad, shown, from, silent }
local nextStats = 0
-- M6: is datagram source `from` ('ip:port') allowed on input `name`?
local function senderAllowed(name, from)
    local list = type(cfg.input_allow) == 'table' and cfg.input_allow[name] or nil
    if type(list) ~= 'table' or #list == 0 then return true end
    local ip = tostring(from):match('^([^:]+)') or tostring(from)
    for _, a in ipairs(list) do
        a = tostring(a)
        if ip == a or (a:sub(-1) == '.' and ip:sub(1, #a) == a) then return true end
    end
    return false
end
-- One log line a minute per input and address (not per source port, which
-- changes with every datagram from some senders), and a bounded table.
local refusedLog, refusedCount = {}, 0   -- 'input ip' -> last log time
local function refuse(name, from, now)
    local key = name .. ' ' .. (tostring(from):match('^(.*):%d+$') or tostring(from))
    local t = refusedLog[key]
    if t and now - t < 60 then return end
    if not t then
        if refusedCount >= 256 then refusedLog, refusedCount = {}, 0 end
        refusedCount = refusedCount + 1
    end
    refusedLog[key] = now
    N.log('input ' .. name .. ': datagram from ' .. tostring(from) .. ' refused (not in input_allow)')
end

local function stat(name)
    local s = inStats[name]
    if not s then s = { n = 0, nl = 0, own = 0, bad = 0, shown = 0, from = nil, silent = false }; inStats[name] = s end
    return s
end

local function logStats(now)
    if now < nextStats then return end
    local period = cfg.link_stats_s or 60
    nextStats = now + period
    if period <= 0 then nextStats = math.huge; return end
    local ticks = tickLine()
    if ticks then N.log(ticks) end
    for _, name in ipairs(LINK_INPUTS) do
        local s = inStats[name]
        if s and s.open then
            if s.n > 0 then
                local extra = (name == 'cot' or name == 'cot_udp')
                    and string.format(' (9-lines %d, own echo %d, undecodable %d)', s.nl, s.own, s.bad) or ''
                N.log(string.format('input %s: %d datagrams in %d s%s, last from %s', name, s.n, period, extra, tostring(s.from)))
                s.silent = false
            elseif not s.silent then
                N.log(string.format('input %s: nothing received in %d s', name, period))
                s.silent = true
            end
            s.n, s.nl, s.own, s.bad = 0, 0, 0, 0
        end
    end
end

local function openLink(name)
    local c = cfg[name .. '_input']
    if not c then return end
    if not c.port then return end
    local ok, info = N.listen(name, c.host or '0.0.0.0', c.port, c.group or '', c.iface or '')
    if ok then
        if linkFailed[name] then N.log('input ' .. name .. ': open after retry, ' .. tostring(info))
        else N.log('input ' .. name .. ': ' .. tostring(info)) end
        linkFailed[name] = nil
        stat(name).open = true
    else
        if linkFailed[name] ~= tostring(info) then
            N.log('input ' .. name .. ': FAILED port ' .. tostring(c.port) .. ' ' .. tostring(info) .. bindHint(info)
                .. ' (retrying every ' .. (cfg.link_retry_s or 5) .. ' s)')
        end
        linkFailed[name] = tostring(info)
    end
end

local function startLinks()
    local m = cfg.input_modes or {}
    linkFailed, inStats = {}, {}
    local okT, t = pcall(DCS.getRealTime)
    nextLinkRetry = (okT and t or 0) + (cfg.link_retry_s or 5)
    nextStats = (okT and t or 0) + (cfg.link_stats_s or 60)
    local on = {}
    for _, name in ipairs(LINK_INPUTS) do
        if name ~= 'cot_udp' then on[#on + 1] = name .. '=' .. tostring(m[name] and true or false) end
    end
    N.log('inputs: ' .. table.concat(on, ' '))
    for _, name in ipairs(LINK_INPUTS) do
        if m[name] or (name == 'cot_udp' and m.cot) then openLink(name) end
    end
end

local function retryLinks(now)
    if directOff or not next(linkFailed) or now < nextLinkRetry then return end
    nextLinkRetry = now + (cfg.link_retry_s or 5)
    for name in pairs(linkFailed) do openLink(name) end
end

-- A 9-line built from a datalink input goes to this client's own jet.
local function linkRequest(req, name, now)
    if not req then return end
    req.recipient = { dcs_unit = playerUnitName() }
    req.coord_frame = cfg.link_coord_frame or req.coord_frame
    N.log('link ' .. name .. ' -> cas_request ' .. F.json_encode(req))
    if not req.recipient.dcs_unit then N.log('link ' .. name .. ': no player unit, not injected'); return end
    local nl = type(req.nineline) == 'table' and req.nineline or {}
    dispatch(req, { link = name, src = req.source, sender_uid = nl.sender_uid, sender = nl.sender }, now)
end

local function isMultiplayer()
    local ok, mp = pcall(function() return DCS.isMultiplayer() end)
    return ok and mp == true
end

-- Should a CoT 9-line event `e` go into this client's jet? -> bool, why
local function cotForMe(e)
    local unit = playerUnitName()
    local _, seat = CREW.get()
    -- DCS's own id: a '_2' seat does not answer to the jet's callsign, the first seat does
    local ownCs = (cfg.cot_output and cfg.cot_output.callsign) or missionCallsign(true) or unit
    local to = LI.addressed_to(e, CO.uid(unit), ownCs)
    if to == 'other' and unit and unit ~= ownCs then to = LI.addressed_to(e, nil, unit) end
    -- The other seat of a two-seater has a contact of its own (uid .s2, callsign
    -- plus the seat's name). It is the same jet: the first seat takes those too.
    if to == 'other' and seat == 1 and unit and unit ~= '' then
        local t = CREW.video()
        if TV and TV.SEAT_NAMES[t or ''] then
            local name = ' ' .. TV.seat_name(t, 2)
            for _, cs in ipairs({ ownCs, missionCallsign() or unit, unit }) do
                if LI.addressed_to(e, CO.uid(unit, 2), cs .. name) == 'me' then to = 'me' end
            end
        end
    end
    if to == 'me' then return true, 'addressed to this jet' end
    if to == 'other' then return false, 'addressed to another aircraft' end
    local rule = cfg.cot_unaddressed or 'single_player'
    if rule == 'always' then return true, 'sent to all (cot_unaddressed = always)' end
    if rule == 'single_player' and not isMultiplayer() then return true, 'sent to all (single player)' end
    return false, "sent to all; send it to this jet's contact, or set cot_unaddressed"
end

local function handleCot(d, now)
    local s = stat(d.via)
    local ev, fmt = d.data, 'xml'
    if d.data:sub(1, 3) == '\191\1\191' then
        local t, err = N.takproto_decode(d.data)
        if not t then
            s.bad = s.bad + 1
            if s.shown < 5 then s.shown = s.shown + 1; N.log('cot from ' .. d.from .. ': ' .. tostring(err) .. ' ' .. hex(d.data)) end
            return
        end
        ev, fmt = t, 'takproto'
    end
    local e = LI.event(ev)
    if not e then
        s.bad = s.bad + 1
        if s.shown < 5 then s.shown = s.shown + 1; N.log('cot from ' .. d.from .. ': not a CoT event, ' .. #d.data .. 'B ' .. hex(d.data)) end
        return
    end
    if e.uid:sub(1, 4) == 'DCS-' then s.own = s.own + 1; return end   -- our own PPLI/SPI looped back
    if eplrs then eplrs:cot(ev, now) end
    local has9 = LI.parse_nineline(e) ~= nil
    if has9 then s.nl = s.nl + 1 end
    if has9 or s.shown < 5 then
        if not has9 then s.shown = s.shown + 1 end
        N.log(string.format('cot from %s (%s, %dB): type=%s uid=%s callsign=%s%s', d.from, fmt, #d.data,
            e.type, e.uid, e.callsign, has9 and ' [9-line]' or ''))
    end
    if has9 then
        local mine, why = cotForMe(e)
        if not mine then
            link:remember(e)
            N.log('cot 9-line ' .. e.uid .. ' not injected: ' .. why)
            return
        end
    end
    local req = link:cot(ev, d.from, now)
    if has9 and not req then N.log('cot 9-line ' .. e.uid .. ' not injected (repeat within ' .. tostring(link.repeat_s) .. ' s, or no target point)') end
    linkRequest(req, 'cot', now)
end

local function handleLink(d, now)
    local s = stat(d.via)
    s.n, s.from = s.n + 1, d.from
    if d.via == 'cot' or d.via == 'cot_udp' then
        handleCot(d, now)
    else
        local a = addonByInput[d.via]
        if a and a.on_datagram then a.on_datagram(d, now)
        else N.log('datagram from unknown input ' .. tostring(d.via) .. ' (' .. tostring(d.from) .. ')') end
    end
end

-- ---------------------------------------------------------------- datalink outputs
-- Own-ship sample, shared by every output mode:
--   pos = { unit, callsign, lat, lon, alt_m (MSL), heading_deg (from map north),
--           course_deg (track from map north), true_course_deg (from true north,
--           or nil), map_north, speed_mps (ground), time (epoch s) }
--   spi = nil | { lat, lon, alt_m, source }   (the SADL's SPI, only while transmitting)
local EXPORT_CODE = [[local s = LoGetSelfData() if not s or not s.LatLongAlt then return '' end
local v = LoGetVectorVelocity and LoGetVectorVelocity() or { x = 0, y = 0, z = 0 }
local north, p = '', s.Position
if p and LoCoordinatesToGeoCoordinates then
  pcall(function() local a = LoCoordinatesToGeoCoordinates(p.x, p.z) local b = LoCoordinatesToGeoCoordinates(p.x + 1000, p.z)
    north = string.format('%.9f,%.9f,%.9f,%.9f', a.latitude, a.longitude, b.latitude, b.longitude) end)
end
return string.format('%.9f|%.9f|%.2f|%.6f|%.3f|%.3f|%s|%s', s.LatLongAlt.Lat, s.LatLongAlt.Long,
  s.LatLongAlt.Alt, s.Heading or 0, v.x or 0, v.z or 0, north, s.UnitName or '')]]

-- Two points 1 km apart along the map's north (x) at the jet, as lat, lon:
-- DCS's Heading is from map north, and these give its angle to true north.
local function mapNorth(s)
    local p, convert, out = s.Position, Export.LoCoordinatesToGeoCoordinates, nil
    if p and convert then
        pcall(function()
            local a, b = convert(p.x, p.z), convert(p.x + 1000, p.z)
            out = string.format('%.9f,%.9f,%.9f,%.9f', a.latitude, a.longitude, b.latitude, b.longitude)
        end)
    end
    return out
end

local function exportSelf()
    -- Export.Lo* in the GUI state where available, else the export state.
    if type(Export) == 'table' and Export.LoGetSelfData then
        local s = Export.LoGetSelfData()
        if not s or not s.LatLongAlt then return nil end
        local v = Export.LoGetVectorVelocity and Export.LoGetVectorVelocity() or {}
        return s.LatLongAlt.Lat, s.LatLongAlt.Long, s.LatLongAlt.Alt, s.Heading or 0, v.x or 0, v.z or 0, s.UnitName, mapNorth(s)
    end
    local r = net.dostring_in('export', EXPORT_CODE)
    if type(r) ~= 'string' or r == '' then return nil end
    local la, lo, al, hd, vx, vz, no, un = r:match('^([^|]+)|([^|]+)|([^|]+)|([^|]+)|([^|]+)|([^|]+)|([^|]*)|(.*)$')
    if not la then return nil end
    return tonumber(la), tonumber(lo), tonumber(al), tonumber(hd), tonumber(vx), tonumber(vz), un, no
end

local function playerName()
    local ok, n = pcall(function() return net.get_player_info(net.get_my_player_id(), 'name') end)
    return ok and n or nil
end

local lastCallsign = nil
local northLogged = false
function ARMATAK_OWNSHIP()  -- global so the other link threads/tests can sample too
    local ok, lat, lon, alt, hdg, vx, vz, selfName, north = pcall(exportSelf)
    if not ok or not lat or not lon then return nil end
    -- Identity: `unit` is the mission's unit name (stable: CoT uid, J2.2 TN).
    -- The display callsign is cot_output.callsign, else the mission callsign
    -- of the player's aircraft (DCS.UNIT_CALLSIGN, "Hog 1-1"), else the name
    -- LoGetSelfData reports unless it is the editor's "New callsign", else the
    -- unit name; the player name ("player" in single player) only as a last resort.
    selfName = (selfName and selfName ~= '' and selfName ~= 'New callsign') and selfName or nil
    local unit = playerUnitName() or selfName or 'UNKNOWN'
    local co = cfg.cot_output or {}
    local cs = co.callsign or missionCallsign() or selfName or playerUnitName() or playerName() or unit
    local vType, vName, seat = CREW.video()
    if seat > 1 and vName then unit = vName end
    local who = tostring(cs) .. ' (unit ' .. tostring(unit) .. ')'
    if who ~= lastCallsign then lastCallsign = who; N.log('own-ship callsign: ' .. who) end
    local map_north = north and north ~= '' and { north:match('^([^,]+),([^,]+),([^,]+),([^,]+)$') } or nil
    local course = math.deg(math.atan2(vz or 0, vx or 0)) % 360
    local trueCourse = CO.true_deg(course, map_north)
    if not trueCourse and not northLogged then
        northLogged = true
        N.log('own-ship: map north could not be worked out, so the course sent is from map north')
    end
    return {
        seat = seat, seat_name = TV and TV.seat_name(vType, seat) or nil,
        unit = unit,
        callsign = cs,
        lat = lat, lon = lon, alt_m = alt or 0,
        heading_deg = math.deg(hdg or 0) % 360,
        map_north = map_north,
        course_deg = course,
        true_course_deg = trueCourse,   -- the same from true north; nil when not known
        speed_mps = math.sqrt((vx or 0) ^ 2 + (vz or 0) ^ 2),
        time = os.time(),
    }
end

local nextOut, outErr = 0, nil

-- Source-port-bound send for add-on outputs: through listener `name`'s own
-- socket, or, with that input off, a send-only socket bound to the same port
-- (`<name>_out`, SO_REUSEADDR). Some peers only accept datagrams from the
-- port they send to.
local function sendFrom(name, port, host, dport, frame)
    local ok, err = N.send_from(name, host, dport, frame)
    if ok or err ~= 'no listener' then return ok, err end
    local outName = name .. '_out'
    ok, err = N.send_from(outName, host, dport, frame)
    if ok or err ~= 'no listener' then return ok, err end
    local l, info = N.listen(outName, '0.0.0.0', port)
    N.log('output ' .. name .. ' source socket: ' .. tostring(l and info or ('FAILED ' .. tostring(info))))
    if not l then return nil, info end
    return N.send_from(outName, host, dport, frame)
end

-- ---------------------------------------------------------------- add-ons
-- An add-on is a Lua module (named in cfg.addons) returning a table:
--   name = 'links'                    -- for the log
--   inputs = { 'mylink', ... }        -- listener names; each opens from
--                                     -- cfg[name .. '_input'] when
--                                     -- cfg.input_modes[name] is on
--   init(api) -> true | false, why    -- once, when the hook loads
--   on_datagram(d, now)               -- d = { data, from, via } from one of its inputs
--   on_tick(now), on_output(pos, spi, now), on_start(), on_stop()  -- optional
-- The api it gets (version 1): native (the DLL), cfg, log(s), hex(s [, max]),
-- link() (the current CoT translator: hold(req, lat, lon, prio, name) a
-- request so a CoT 9-line for the same target wins), translator (the
-- armatak_link_in module: envelope, dist_m, bearing, THEATRE_MAGVAR),
-- request(req, name, now) (inject a cas_request into this client's jet now),
-- send_from(name, port, host, dport, data) (send from listener `name`'s
-- source port, opening a send socket on `port` if that input is off).
local ADDON_API_VERSION = 1
local function loadAddons()
    for _, modname in ipairs(cfg.addons or {}) do
        local ok, a = pcall(require, modname)
        if not ok then
            if tostring(a):find("module '" .. modname .. "' not found", 1, true) then N.log('addon ' .. modname .. ': not installed')
            else N.log('addon ' .. modname .. ': load failed: ' .. tostring(a)) end
        elseif type(a) ~= 'table' or type(a.init) ~= 'function' then
            N.log('addon ' .. modname .. ': not an add-on (no init)')
        else
            local name = a.name or modname
            local api = {
                version = ADDON_API_VERSION, native = N, cfg = cfg, hex = hex, translator = LI,
                log = function(s) N.log(name .. ': ' .. tostring(s)) end,
                link = function() return link end,
                request = function(req, input, now) linkRequest(req, input, now) end,
                send_from = sendFrom,
            }
            local okI, res, why = pcall(a.init, api)
            if not okI or res == false then
                N.log('addon ' .. name .. ': init failed: ' .. tostring(okI and why or res))
            else
                a.name = name
                addons[#addons + 1] = a
                for _, inp in ipairs(a.inputs or {}) do
                    LINK_INPUTS[#LINK_INPUTS + 1] = inp
                    addonByInput[inp] = a
                end
                N.log('addon ' .. name .. ' loaded (inputs: ' .. table.concat(a.inputs or {}, ', ') .. ')')
            end
        end
    end
end
loadAddons()

local function eachAddon(fn)
    for _, a in ipairs(addons) do
        if a[fn] then
            local ok, e = pcall(a[fn])
            if not ok then N.log('addon ' .. a.name .. ' ' .. fn .. ': ' .. tostring(e)) end
        end
    end
end

local function outputs(now)
    local m = cfg.output_modes or {}
    if not (m.cot or #addons > 0) then return end
    if now < nextOut then return end
    nextOut = now + ((cfg.cot_output and cfg.cot_output.interval) or 1)
    local pos = ARMATAK_OWNSHIP()
    if not pos then return end
    -- The jet's SPI (pollSpi's latest read), only while the SADL transmits it.
    local spi = nil
    local okSpi, snap = pcall(SHARED.gateway.spi)
    if okSpi and type(snap) == 'table' and snap.transmitting and snap.lat and snap.lon then
        spi = { lat = snap.lat, lon = snap.lon, alt_m = snap.alt_m or 0, source = snap.source }
    end
    if m.cot and cfg.cot_output then
        local co = cfg.cot_output
        local t = os.time()
        local ok, err = pcall(function()
            local extra = ''
            if tgp then
                local okD, d = pcall(tgp.detail, tgp, pos, okSpi and snap or nil)
                extra = okD and d or ''
            end
            local typ, aircraft = CO.airframe(CREW.video() or playerUnitType(), co.type)
            local opts = { type = typ, aircraft = aircraft, stale_s = co.stale_s, extra = extra }
            local xml = CO.ppli(pos, t, opts)
            local sx = spi and CO.spi(pos, spi, t, opts)
            if hub and hub:linked() then   -- theatre positions: the hub converts
                if xml then hub:send({ type = 'cot_out', xml = xml, alt_m = pos.alt_m }) end   -- alt_m: MSL, for the jet list
                if sx then hub:send({ type = 'cot_out', xml = sx }) end
            end
            -- the hub does not carry a second seat: its CoT always goes out directly
            if not directOff or (pos.seat or 1) > 1 then
                local own, frame = outCopy(pos)
                if frame ~= 'wgs84' then
                    local mark = '<_armatak coord_frame="' .. frame .. '"/></detail>'
                    xml = CO.ppli(own, t, opts)
                    sx = spi and CO.spi(own, (outCopy(spi)), t, opts)
                    xml = xml and (xml:gsub('</detail>', mark, 1))
                    sx = sx and (sx:gsub('</detail>', mark, 1))
                end
                if xml then
                    local s, e = N.send_to(co.host, co.port, xml, co.iface or '', co.ttl or 1)
                    if not s then error(e) end
                end
                if sx then N.send_to(co.host, co.port, sx, co.iface or '', co.ttl or 1) end
            end
        end)
        if not ok and outErr ~= 'cot' .. tostring(err) then outErr = 'cot' .. tostring(err); N.log('output cot: ' .. tostring(err)) end
    end
    local addonPos, addonSpi = outCopy(pos), spi and (outCopy(spi))
    for _, a in ipairs(addons) do
        if a.on_output then
            local ok, err = pcall(a.on_output, addonPos, addonSpi, now)
            if not ok and outErr ~= a.name .. tostring(err) then outErr = a.name .. tostring(err); N.log('output ' .. a.name .. ': ' .. tostring(err)) end
        end
    end
end

-- The SPI for JTAC clients (composers) subscribed over chat; at most one
-- message per spi_chat_min_s, and always the stop.
spiToComposers = function(ev, now)
    if not cfg.spi_to_composers then return end
    local m
    if ev.kind == 'spi' then
        m = { type = 'spi', dcs_unit = playerUnitName(), source = ev.source,
              lat = math.floor(ev.lat * 1e6 + 0.5) / 1e6, lon = math.floor(ev.lon * 1e6 + 0.5) / 1e6,
              alt_m = math.floor((ev.alt_m or 0) + 0.5) }
        if now - spiChat.t < (cfg.spi_chat_min_s or 5) then spiChat.last = m; return end
    else
        m = { type = 'spi_stop', dcs_unit = playerUnitName() }
    end
    spiChat.t, spiChat.last = now, (ev.kind == 'spi' and m or nil)
    for id, exp in pairs(subscribers) do
        if now > exp then subscribers[id] = nil else reply({ chat = id }, m) end
    end
end

-- Reads the SPI and reports when its transmission starts, moves or stops.
local function pollSpi(now)
    if not cfg.spi_report or now < nextSpi then return end
    nextSpi = now + (cfg.spi_interval or 1)
    if not ensureSadl(now) then lastSpi, lastSpiWhy = nil, 'no SADL' end
    spiConv = spiConv or SPI.default_converter()
    local snap, why = SPI.read(N, spiConv)
    lastSpi, lastSpiWhy = snap, why or lastSpiWhy
    local ev = spiTracker:update(snap, now)
    if not ev then return end
    local msg = { type = ev.kind, dcs_unit = playerUnitName(), own_tn = (N.state() or {}).own_tn, version = 1 }
    if ev.kind == 'spi' then
        msg.lat, msg.lon, msg.alt_m, msg.source = ev.lat, ev.lon, ev.alt_m, ev.source
        msg.broadcast_set, msg.broadcast_on = ev.broadcast_set, ev.broadcast_on
    else
        msg.reason = why or 'broadcast off'
    end
    msg.coord_frame = 'wgs84'
    if hub and hub:linked() then hub:send(msg) end   -- the hub converts for its JTACs
    local udp, frame = outCopy(msg)
    udp.coord_frame = frame
    local json = F.json_encode(udp)
    for _, to in ipairs(spiTargets(now)) do
        local ok, err = N.send(to.host, to.port, json)
        N.log('spi ' .. to.host .. ':' .. to.port .. ' ' .. json .. (ok and '' or (' FAILED ' .. tostring(err))))
    end
    spiToComposers(ev, now)
end

-- ---------------------------------------------------------------- JTAC PPLI (EPLRS)
-- Mission scripting code through net.dostring_in (server only).
local function runInMission(code)
    local ok, res = pcall(function() return net.dostring_in('mission', 'a_do_script(' .. string.format('%q', code) .. ')') end)
    if ok then return true end
    return nil, res
end

local function isServer()
    local ok, v = pcall(function() return DCS.isServer() end)
    return ok and v
end

local function newEplrs()
    if not EP then return nil, nil end
    local o = cfg.eplrs or {}
    local mode = o.mode or 'inject'
    if mode == 'off' then return nil, nil end
    local opts = { log = N.log }
    for k, v in pairs(o) do opts[k] = v end
    local tr = EP.new(opts)
    local world = tostring(cfg.link_coord_frame or ''):match('^arma:?(.*)$')
    if world and cfg.map_coord then
        tr.map = function(lat, lon) return cfg.map_coord(lat, lon, world ~= '' and world or nil) end
    end
    local px = nil
    if (mode == 'proxy' or mode == 'both') and isServer() then
        px = EPX.new(cfg.eplrs_proxy, runInMission, N.log)
    end
    N.log('EPLRS: mode ' .. mode .. ', source ' .. tr.o.source .. (px and ', proxy on' or ''))
    return tr, px
end

local function pollEplrs(now)
    if not eplrs then return end
    for _, c in ipairs(eplrs:expire(now)) do if proxy then proxy:remove(c) end end
    local mode = eplrs.o.mode
    if proxy then proxy:update(eplrs:list(), now) end
    if mode ~= 'inject' and mode ~= 'both' then return end
    local due = eplrs:due(now)
    if #due > 0 and not ensureSadl(now) then due = {} end
    for _, d in ipairs(due) do
        local c = d.client
        local ok, e = N.inject(d.text)
        c.count = (c.count or 0) + 1
        if not ok or c.first or c.count % 12 == 0 then
            N.log('EPLRS ' .. tostring(c.callsign) .. ': ' .. d.text .. (ok and '' or (' FAILED ' .. tostring(e))))
        end
        if ok and (c.first or c.count % 12 == 0) then c.first = false; c.check = now + 1 end
    end
    -- after the first injection and every 12th: did it become a track and a TAD symbol?
    for _, c in ipairs(eplrs:list()) do
        if c.check and now >= c.check and N.track then
            c.check = nil
            local t, why = N.track(c.tn)
            N.log('EPLRS ' .. tostring(c.callsign) .. ' TN ' .. c.tn .. ': ' .. (t and string.format('in SADL store %s, id %s, on TAD %s%s',
                tostring(t.store), tostring(t.id), tostring(t.tad),
                t.detail and (' (found by ' .. tostring(t.by) .. '; ' .. t.detail .. ')') or '') or ('track check failed: ' .. tostring(why))))
        end
    end
end

local function pollTap()
    if not cfg.sadl_tap or not sadlReady or not N.hook_tap then return end
    if not tapped then
        local ok, e = N.hook_tap(cfg.sadl_tap_per_type or 5)
        tapped = true
        N.log('SADL tap: ' .. tostring(ok) .. ' ' .. tostring(e))
    end
    for _, m in ipairs(N.tap_events()) do N.log('SADL in: ' .. m) end
end

-- Server only: put the F10 mark relay into the mission scripting environment.
loadMarkRelay = function()
    if not cfg.mark_relay then return end
    local okS, isServer = pcall(function() return DCS.isServer() end)
    if not okS or not isServer then return end
    local f = io.open(MODDIR .. 'lua\\armatak_jtac_marks.lua', 'r')
    if not f then N.log('mark relay: script not found'); return end
    local code = f:read('*a'); f:close()
    local tries = {
        { 'mission', 'a_do_script(' .. string.format('%q', code) .. ')' },
        { 'scripting', code },
    }
    for _, t in ipairs(tries) do
        local ok, res = pcall(function() return net.dostring_in(t[1], t[2]) end)
        N.log('mark relay via dostring_in(' .. t[1] .. '): ' .. tostring(ok) .. ' ' .. tostring(res))
        if ok then return end
    end
    N.log('mark relay not loaded: add armatak_jtac_marks.lua to the mission (DO SCRIPT FILE)')
end

-- Messages from the hub: tasking for this jet.
local function hubMessage(m, now)
    if m.type == 'welcome' then
        N.log('hub: ' .. hub:status())
        if (cfg.hub or {}).direct_off ~= false and not directOff then
            directOff = true
            N.unlisten()
            linkFailed = {}
            N.log('hub: direct CoT inputs and multicast outputs off while linked to the hub')
        end
        if tgp then pcall(tgp.hub_offer, tgp, m.video_lease == true) end
    elseif m.type == 'video_lease' then
        if tgp then pcall(tgp.hub_message, tgp, m, now) end
    elseif m.type == 'deliver' and type(m.msg) == 'table' then
        local msg = m.msg
        if msg.type == 'cas_request' or msg.type == 'dl_message' then
            N.log('hub: ' .. tostring(msg.type) .. ' ' .. tostring(msg.id) .. ' (' .. tostring(m.ref) .. ')')
            dispatch(msg, { hub = true, ref = m.ref }, now, { hub = true, age = hub:age(m.hub_ms) })
        end
    elseif m.type == 'cot' and type(m.xml) == 'string' then
        for _, x in ipairs(type(m.context) == 'table' and m.context or {}) do
            if type(x) == 'string' then pcall(link.cot, link, x, 'hub', now) end
        end
        local req = link:cot(m.xml, 'hub', now, playerUnitName())
        if req then
            req.sender_pos = m.sender_pos       -- where it was before the hub's placement moved it
            N.log('hub: CoT 9-line ' .. tostring(req.id) .. ' (' .. tostring(m.ref) .. ')')
            dispatch(req, { hub = true, ref = m.ref }, now, { hub = true, age = hub:age(m.hub_ms) })
        else
            reply({ hub = true, ref = m.ref }, { type = 'cas_status', status = 'rejected',
                reason = 'CoT 9-line not usable (repeat, or no target point)' })
        end
    end
end

-- ---------------------------------------------------------------- callbacks
local cb = {}
local inMission = true   -- false from the end of a mission to the next one
local pollChat, skipChatHistory   -- defined with the chat link below

function cb.onSimulationStart()
    inMission = true
    missionKept = nil
    sadlReady, hooked, pending, nextPoll, nextFind = false, false, {}, 0, 0
    dlUnit, recent = false, {}
    points, localQueue = {}, {}
    link = newLink()
    markers = newMarkers()
    if N.l16_reset then N.l16_reset() end
    spiTracker, lastSpi, lastSpiWhy, nextSpi = newSpiTracker(), nil, 'not read yet', 0
    subscribers, spiChat = {}, { t = -1e9, last = nil }
    spiSubs, spiLast = {}, nil
    loadMarkRelay()
    eplrs, proxy = newEplrs()
    tapped = false
    skipChatHistory()
    -- The gateway socket stays open between missions: whatever arrived while
    -- no mission ran is for an earlier jet, not this one.
    local okQ, old = pcall(N.poll)
    if okQ and type(old) == 'table' and #old > 0 then N.log('dropped ' .. #old .. ' datagram(s) received between missions') end
    local ok, err = N.start(cfg.listen_host, cfg.listen_port)
    N.log('player unit: ' .. tostring(playerUnitName()))
    N.log('simulation start; listen ' .. cfg.listen_host .. ':' .. cfg.listen_port .. ' -> ' .. tostring(ok) .. ' ' .. tostring(err))
    startLinks()
    eachAddon('on_start')
    local h = cfg.hub or {}
    if hub and h.url and h.code then
        hub:pair({ url = h.url, pin = h.pin or '', code = h.code, unit = 'config' }, DCS.getRealTime())
    end
end

function cb.onSimulationStop()
    inMission = false
    missionKept = nil
    if hub then hub:reset('mission stop') end
    if tgp then pcall(tgp.reset, tgp, 'mission stop') end
    directOff = false
    eachAddon('on_stop')
    N.unlisten()
    linkFailed = {}
    N.release()
    if N.l16_reset then N.l16_reset() end
    if N.idm_reset then N.idm_reset() end   -- the Apache's communicator dies with the mission
    markers = newMarkers()
    idmSlots, dlUnit = nil, false
    sadlReady, hooked, pending = false, false, {}
    points, localQueue = {}, {}
    eplrs, proxy, tapped = nil, nil, false
    N.log('simulation stop')
end

-- A tick of `slow_tick_ms` or more is a frame the pilot can see: say how long,
-- which part, and the slowest single call into the DLL. At most one line every
-- 10 s; the next line says how many were left out.
local function slowTick(us, tMain, tSpi, tEnd, t0, now)
    if us < (cfg.slow_tick_ms or 50) * 1000 then return end
    if now < SLOW.next then SLOW.skipped = SLOW.skipped + 1; return end
    SLOW.next = now + 10
    N.log(string.format('slow tick: %.0f ms (messages and links %.0f ms, SPI %.0f ms, video %.0f ms)%s%s',
        us / 1000, (tMain - t0) / 1000, (tSpi - tMain) / 1000, (tEnd - tSpi) / 1000,
        SLOW.name and string.format('; slowest call %s %.0f ms', SLOW.name, SLOW.us / 1000) or '',
        SLOW.skipped > 0 and string.format('; %d more slow ticks since the last line', SLOW.skipped) or ''))
    SLOW.skipped = 0
end

function cb.onSimulationFrame()
    local now = DCS.getRealTime()
    if tgp then   -- before the poll interval: a switch press is short
        local okF, errF = pcall(tgp.frame, tgp, now)
        if not okF then N.log('video frame error: ' .. tostring(errF)) end
    end
    if now < nextPoll then return end
    nextPoll = now + cfg.poll_interval
    SLOW.on = (cfg.slow_tick_ms or 50) > 0
    local t0 = N.now_us and N.now_us()
    local tMain, tSpi
    SLOW.us, SLOW.name = 0, nil

    local okP, err = pcall(function()
        revalidateSadl()
        revalidateDatalinks()
        for _, d in ipairs(N.poll()) do
            local via = d.via or 'gateway'
            if not senderAllowed(via, d.from) then
                refuse(via, d.from, now)
            elseif via ~= 'gateway' then
                local okL, e = pcall(handleLink, d, now)
                if not okL then N.log('link ' .. tostring(via) .. ' error: ' .. tostring(e)) end
            else
                local okJ, msg = pcall(F.json_decode, d.data)
                if not okJ or type(msg) ~= 'table' then
                    N.log('bad datagram from ' .. d.from .. ': ' .. tostring(msg))
                elseif msg.type == 'cas_request' or msg.type == 'dl_message' then
                    -- one bad message must not lose the rest of this batch
                    local okD, e = pcall(dispatch, msg, d.from, now, { age = d.age_s, sender = d.from:match('^([^:]+)') })
                    if not okD then N.log('message ' .. tostring(msg.id) .. ' from ' .. d.from .. ' error: ' .. tostring(e)) end
                else
                    N.log('ignored message type ' .. tostring(msg.type) .. ' from ' .. d.from)
                end
            end
        end
        if hub then
            for _, m in ipairs(hub:tick(now)) do
                local okH, eH = pcall(hubMessage, m, now)
                if not okH then N.log('hub message error: ' .. tostring(eH)) end
            end
            if tgp and not hub:linked() then pcall(tgp.hub_offer, tgp, false) end
        end
        retryLinks(now)
        logStats(now)
        local held, names = link:tick(now)
        for i, req in ipairs(held) do
            local okR, e = pcall(linkRequest, req, names[i], now)
            if not okR then N.log('link ' .. tostring(names[i]) .. ' request error: ' .. tostring(e)) end
        end
        for _, a in ipairs(addons) do
            if a.on_tick then
                local ok, e = pcall(a.on_tick, now)
                if not ok then N.log('addon ' .. a.name .. ' tick: ' .. tostring(e)) end
            end
        end
        outputs(now)
        pollEplrs(now)
        if cfg.sadl_tap then ensureSadl(now) end
        pollTap()
        if cfg.chat_link then pollChat(now) end
        local q = localQueue
        localQueue = {}
        for _, item in ipairs(q) do
            local okD, e = pcall(dispatch, item.msg, item.from, now)
            if not okD then N.log('local message ' .. tostring(type(item.msg) == 'table' and item.msg.id) .. ' error: ' .. tostring(e)) end
        end

        if markers and l16Hooked and markers:count() > 0 then
            for _, d in ipairs(markers:due(now)) do
                local ok, e = N.l16_inject(d.text)
                if not ok then N.log('L16 marker ' .. tostring(d.id) .. ' refresh failed: ' .. tostring(e)) end
            end
        end

        if sadlReady and (cfg.point_refresh or 0) > 0 then
            for id, p in pairs(points) do
                if now >= p.next then
                    p.next = now + cfg.point_refresh
                    local ok, e = N.inject(p.text)
                    if not ok then N.log('point ' .. id .. ' refresh failed: ' .. tostring(e)) end
                end
            end
        end

        if sadlReady then
            for _, ev in ipairs(N.wilco_events()) do answer(ev, now) end
        end
        expirePending(now)
        if sadlReady and #pending > 0 then
            if not hooked then
                -- Fallback without the hook: WILCO/CANTCO available -> cleared.
                local st = N.state()
                local avail = st and st.wilco_available or false
                if lastWilcoAvail and not avail then answer('ACKNOWLEDGED', now) end
                lastWilcoAvail = avail
            end
        end
    end)
    if not okP then N.log('frame error: ' .. tostring(err)) end
    if t0 and SLOW.on then tMain = N.now_us() end
    local okS2, errS = pcall(pollSpi, now)
    if not okS2 then N.log('spi error: ' .. tostring(errS)) end
    if tMain then tSpi = N.now_us() end
    if tgp then
        local okV, errV = pcall(function()
            -- out of the jet, tick is given no aircraft, so the stream stops
            if TV.flying(DCS, net, inMission) then tgp:tick(now, CREW.video())
            else tgp:tick(now) end
        end)
        if not okV then N.log('video error: ' .. tostring(errV)) end
        local okK, errK = pcall(function()
            if not tgp:klv_due(now) then return end
            local pos = ARMATAK_OWNSHIP()
            if not pos then return end
            local okSpi, snap = pcall(SHARED.gateway.spi)
            local spi = okSpi and type(snap) == 'table' and snap or nil   -- as for the CoT <sensor>
            -- the same map frame as the jet's CoT, so the marker lands beside it
            tgp:klv_update(now, (outCopy(pos)), spi and (outCopy(spi)))
        end)
        if not okK then N.log('video klv error: ' .. tostring(errK)) end
    end
    if t0 then
        local tEnd = N.now_us()
        tickNote('gateway', tEnd - t0)
        if tSpi then slowTick(tEnd - t0, tMain, tSpi, tEnd, t0, now) end
        -- The game waits for this function, so a gateway that got slow takes its
        -- time back: the next tick comes late enough that the gateway's share of
        -- the game's time stays under frame_share (a 100 ms tick: 2 s later).
        local share = cfg.frame_share or 0.05
        if share > 0 then
            local wait = math.min((tEnd - t0) / 1e6 / share, 5)
            if now + wait > nextPoll then nextPoll = now + wait end
        end
    end
    SLOW.on = false
end

-- Composer messages from other players arrive as chat lines (armatak_dl_link).
-- Both the chat callback and a poll of the chat history feed the reassembler,
-- which drops repeats, so either one is enough.
local function netcall(fn, ...) return net[fn](...) end

local function playerIdByName(name)
    local ok, list = pcall(netcall, 'get_player_list')
    if not ok or type(list) ~= 'table' then return nil end
    for _, id in ipairs(list) do
        if net.get_player_info(id, 'name') == name then return id end
    end
end

-- M6: may composer player `id` / `name` task this jet? -> bool, why
local function chatSenderAllowed(id, name, me)
    if type(cfg.chat_allow) == 'table' and #cfg.chat_allow > 0 then
        local hit = false
        for _, n in ipairs(cfg.chat_allow) do if n == name then hit = true end end
        if not hit then return false, 'not in chat_allow' end
    end
    if cfg.chat_same_side ~= false and id and me then
        local okA, a = pcall(netcall, 'get_player_info', id, 'side')
        local okB, b = pcall(netcall, 'get_player_info', me, 'side')
        if okA and okB and a ~= nil and b ~= nil and a ~= b then
            return false, 'other side (' .. tostring(a) .. ' vs ' .. tostring(b) .. ')'
        end
    end
    return true
end

local function onChatLine(name, message, now, fromId)
    if not cfg.chat_link or not K.is_envelope(message) then return end
    local okP, err = pcall(function()
        local okM, me = pcall(netcall, 'get_my_player_id')
        local myName = okM and me and net.get_player_info(me, 'name') or nil
        if (fromId and me and fromId == me) or (not fromId and myName and name == myName) then return end
        local payload, to = reasm.feed(name, message, now)
        if not payload then return end
        local unit = playerUnitName()
        if to and unit and to ~= unit then return end
        local okJ, msg = pcall(F.json_decode, payload)
        if not okJ or type(msg) ~= 'table' then N.log('bad chat payload from ' .. tostring(name)); return end
        if msg.type == 'cas_request' or msg.type == 'dl_message' then
            -- L7: the chat callback names the player by id; the history only by name
            local id = fromId or playerIdByName(name)
            local okS, why = chatSenderAllowed(id, name, okM and me or nil)
            if not okS then N.log('composer message from ' .. tostring(name) .. ' refused: ' .. why); return end
            N.log('composer message from ' .. tostring(name) .. ' (' .. tostring(id) .. '): ' .. tostring(msg.kind or msg.type))
            if id then localQueue[#localQueue + 1] = { msg = msg, from = { chat = id } } end
        end
    end)
    if not okP then N.log('chat error: ' .. tostring(err)) end
end

-- A pairing line counts only from the server (player id hub.pair_from). The
-- chat callback names the sender by id. The chat history names it only by
-- player name, which any player can copy, and a forged pairing line would
-- point this client at someone else's hub. So a line from the history counts
-- only while exactly one player has that name and it is the server.
local function isServerName(name)
    if name == nil or name == '' then return false end
    local server = (cfg.hub or {}).pair_from or 1
    local ok, list = pcall(netcall, 'get_player_list')
    if not ok or type(list) ~= 'table' then return false end
    local n, hit = 0, false
    for _, id in ipairs(list) do
        local okN, pn = pcall(netcall, 'get_player_info', id, 'name')
        if okN and pn == name then
            n = n + 1
            if id == server then hit = true end
        end
    end
    return hit and n == 1
end

function cb.onChatMessage(message, from)
    if okHL and HL.is_pair_line(message) then
        if from == ((cfg.hub or {}).pair_from or 1) then hubPair(message, 'chat')
        else N.log('hub: pairing line from player ' .. tostring(from) .. ' ignored') end
        return
    end
    if not K.is_envelope(message) then return end
    local ok, name = pcall(netcall, 'get_player_info', from, 'name')
    onChatLine(ok and name or tostring(from), message, DCS.getRealTime(), from)
end

local chatIndex = 0
-- Start from the end of the history, so old lines are never replayed.
skipChatHistory = function()
    local ok, _, idx = pcall(netcall, 'get_chat_history', 0)
    chatIndex = (ok and tonumber(idx)) or 0
end

pollChat = function(now)
    local ok, hist, idx = pcall(netcall, 'get_chat_history', chatIndex)
    if not ok or type(hist) ~= 'table' then return end
    if idx then chatIndex = idx end
    for _, h in ipairs(hist) do
        -- { abstime, side, playerName, message }
        if type(h) == 'table' then
            if okHL and HL.is_pair_line(h[4]) then
                if isServerName(h[3]) then hubPair(h[4], 'chat history')
                else N.log('hub: pairing line in the chat history from "' .. tostring(h[3]) .. '" ignored (not provably the server)') end
            else
                onChatLine(h[3], h[4], now)
            end
        end
    end
end

DCS.setUserCallbacks(cb)
L(log.INFO, 'hook armed')
