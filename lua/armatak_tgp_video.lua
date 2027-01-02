-- armatak_tgp_video.lua -- streams the targeting pod picture to ATAK (ROVER-style).
--
-- DCS draws the TGP page on an MFCD. Exported to its own viewport (Options >
-- System > Monitors, a MonitorSetup file that places e.g. RIGHT_MFCD), that
-- MFCD is a fixed rectangle of the screen. ffmpeg captures the rectangle,
-- encodes H.264 and sends it as MPEG-TS (UDP, unicast or multicast), to an
-- RTSP/RTMP server, or as an SRT listener. The jet's CoT PPLI then carries a
-- <__video> ConnectionEntry (ATAK: tap the jet, or the Video tool, to watch)
-- and, while the TGP owns the SPI, a <sensor> with the pod's line of sight
-- (ATAK draws the sensor's field of view on the map).
--
-- Pure Lua over the native module's proc_* (armatak_sadl.dll), so it can be
-- tested with mocks.
--   local TV = require('armatak_tgp_video')
--   local s = TV.new(cfg.tgp_video, native, log)
--   s:set_on(true)              -- the pilot's START STREAM (or autostart = true)
--   s:tick(now, unit_type)      -- each frame: starts / restarts / stops ffmpeg
--   s:detail(pos, spi_snap)     -- extra CoT <detail> XML for the PPLI ('' when off)
--   s:status(now, unit_type)    -- what the composer window's TGP tab shows
--   s:stop(reason)
local M = {}

M.DEFAULTS = {
    -- false: no TGP streaming at all (the TGP tab says so).
    enabled = true,
    -- false: the pilot starts the stream from the TGP tab of the composer
    -- window (Ctrl+Shift+D); true: it starts on every spawn in a listed type.
    autostart = false,
    -- 'auto': the first ffmpeg.exe found in the mod's bin folder, C:\ffmpeg\*,
    -- winget / scoop / chocolatey installs, Program Files, else on PATH.
    -- Or a full path.
    ffmpeg = 'auto',
    -- 'ddagrab' (Desktop Duplication, ffmpeg 6.1+, physical pixels, cheap),
    -- 'gfxcapture' (Windows.Graphics.Capture of the DCS window itself, ffmpeg
    -- 8.1+; a part of the window past the screen edge comes out black), or 'gdigrab'
    -- (any ffmpeg; Windows display scaling must be 100%).
    -- 'ingame' (DCS Video Downlink's default): the gateway's DLL copies the
    -- display's picture inside DCS, so no hidden screen and no monitor setup.
    -- Where it cannot (another aircraft, a DCS update) ingame_fallback is used.
    capture = 'ddagrab',
    -- per aircraft type: the names of the picture in DCS's renderer (the first
    -- that exists) and the part of it to send, x0, y0, x1, y1 from 0 to 1.
    -- Other types are captured from the screen.
    ingame_displays = {
        ['A-10C'] = { targets = 'ccMFCD_Bake_SRC', crop = { 0.5, 0, 1, 1 } },      -- both MFCDs side by side
        ['A-10C_2'] = { targets = 'ccMFCD_Bake_SRC', crop = { 0.5, 0, 1, 1 } },
        ['FA-18C_hornet'] = { targets = 'RMDI_Bake_SRC,RMDI_Bake' },             -- right DDI
        ['F-16C_50'] = { targets = 'MFD_LCD_F16_RIGHT_SRC,MFD_LCD_F16_RIGHT', under = 'mfd1' },  -- right MFD; mfd1 is its sensor picture
        ['AH-64D_BLK_II'] = { targets = 'TEDAC_LCD_AH64_SRC,TEDAC_LCD_AH64', under = 'mfd1' },   -- the CPG's TEDAC; mfd1 as above
        -- the targeting pod's own picture: the display's symbols are in no picture found
        ['F-15ESE'] = { targets = 'mfd2' },
        ['AV8BNA'] = { targets = 'mfd1' },
        -- not tested, from public sources: the Shkval (mfd1 is the ABRIS map)
        ['Ka-50'] = { targets = 'mfd0' },
        ['Ka-50_3'] = { targets = 'mfd0' },
    },
    ingame_wait_s = 15,             -- no picture by then: the fallback
    ingame_fallback = 'ddagrab',
    -- true: log the names DCS asks its renderer for and, every ingame_probe_s,
    -- save the candidate pictures to Logs\ArmaTAK-TGP-rt\ (costs a few frames).
    ingame_probe = false,
    ingame_probe_s = 15,
    window_exe = 'DCS.exe',     -- gfxcapture: the window to capture (regex on the exe name)
    priority = 'normal',        -- ffmpeg's process priority ('below_normal' starved it on a busy PC)
    -- ddagrab: 'auto' finds the monitor that holds the region (any adapter,
    -- virtual monitors included); or a number (ffmpeg's output_idx on
    -- `adapter`), then the region is relative to it.
    monitor = 'auto',
    adapter = 0,
    -- Where DCS's window starts on the desktop (fullscreen / borderless: the
    -- main monitor's top-left, 0, 0). Viewport positions are inside the window.
    window_x = 0, window_y = 0,
    -- The exported MFCD's rectangle, in screen pixels. 'auto': read it from
    -- the monitor setup selected in DCS (Config\options.lua) and its file in
    -- Saved Games\DCS\Config\MonitorSetup (or the DCS install's), using the
    -- viewport named in `viewport`. Or a fixed { x =, y =, w =, h = }.
    region = 'auto',
    -- The exported viewport that shows the pod (A-10C II, F/A-18C, F-16C:
    -- the right MFCD/DDI/MFD; AH-64D: the CPG's TEDAC, else the right MPD;
    -- OH-58D: the right MFD with the mast mounted sight on it, else the left).
    -- The Ka-50's right MFCD is its map, so it is never used there. No screen
    -- area is known for the F-15E and AV-8B.
    viewport = { default = { 'RIGHT_MFCD' }, ['AH-64D_BLK_II'] = { 'TEDAC', 'RIGHT_MFCD' },
                 OH58D = { 'RIGHT_MFCD', 'LEFT_MFCD' }, ['Ka-50'] = { 'Shkval', 'LEFT_MFCD' },
                 ['Ka-50_3'] = { 'Shkval', 'LEFT_MFCD' }, ['F-15ESE'] = {}, ['AV8BNA'] = {} },
    -- The display's real shape (width / height) where it is not the shape of
    -- the exported rectangle: the OH-58D's MFD is 4:3 and DCS stretches it
    -- over a square export. The stream is scaled back to this shape.
    aspect = { OH58D = 4 / 3 },
    -- What the feed is called in ATAK ('<callsign> TGP', '<callsign> MMS').
    sensor_name = { default = 'TGP', OH58D = 'MMS' },
    aircraft = {},              -- fixed region per type, e.g. { ['FA-18C_hornet'] = { x = 1920, y = 0, w = 640, h = 640 } }
    -- Stream only in these aircraft (DCS type names).
    types = { 'A-10C_2', 'A-10C', 'FA-18C_hornet', 'F-16C_50', 'AH-64D_BLK_II', 'OH58D', 'F-15ESE', 'AV8BNA',
              'Ka-50', 'Ka-50_3' },
    -- of those, the ones streamed only with capture = 'ingame': no screen area is known for them
    ingame_only = { ['Ka-50'] = true, ['Ka-50_3'] = true, ['F-15ESE'] = true, ['AV8BNA'] = true },
    fps = 25,
    height = 480,               -- output picture height (width keeps the aspect)
    bitrate_k = 1500,
    -- 'auto' tries the hardware encoders, then x264; or name one.
    encoder = 'auto',
    encoders = { 'h264_nvenc', 'h264_amf', 'h264_qsv', 'libx264' },
    -- Where ffmpeg sends: udp://host:port (MPEG-TS; a 224-239.x.x.x group is
    -- multicast), rtsp://server:8554/path, rtmp://..., srt://0.0.0.0:port (listener).
    url = 'udp://239.255.17.40:17400',
    ttl = 1,                    -- multicast hops
    -- What ATAK opens, when it is not `url` (an RTSP server's read address,
    -- or srt://<this PC's LAN IP>:port for the SRT listener).
    advertise_url = nil,
    alias = nil,                -- video name in ATAK (default '<callsign> TGP'; OH-58D '<callsign> MMS')
    -- Publish to a MediaMTX server (e.g. CloudTAK's video service) instead:
    -- sets url (SRT publish) and advertise_url (RTSP read) from one path.
    --   mediamtx = { host = 'map.example.com', path = 'hog11' }
    -- Optional keys: srt_port (8890), rtsp_port (8554), latency_ms (200),
    -- publish_user/publish_pass, read_user/read_pass (a CloudTAK lease's
    -- logins, when it has any). {unit} in path, url or advertise_url is the
    -- player's DCS unit name (letters, digits, - and _), the same as
    -- ArmaTAK's {dcsUnit}, so one setting serves every jet.
    mediamtx = nil,
    -- Or let the gateway get a CloudTAK video lease by itself when the pilot
    -- presses START STREAM (armatak_tgp_lease.lua; it fills mediamtx in):
    --   cloudtak = { url = 'https://map.example.com', token = 'etl....' }
    -- token: the pilot's own CloudTAK API token. Optional keys: hours (24),
    -- name ('DCS TGP {player}'), secure, channel, renew_min (60), media_host.
    cloudtak = nil,
    -- On a server whose gateway hub hands out video leases (docs/hub.md) the
    -- hub's lease is used instead, with nothing to set here. false: never.
    -- Order: an address set above (mediamtx with a path, or url) always
    -- wins; then the hub's lease; then the cloudtak token.
    hub_lease = true,
    sensor = true,              -- <sensor> line of sight while the TGP owns the SPI
    -- degrees, when the pod's zoom cannot be read (armatak_pod_fov.lua; never
    -- in the OH-58D). While it can, the live angle is sent instead.
    sensor_fov = 4,
    sensor_types = { TGP = true },
    -- true: put KLV metadata (MISB ST 0601) into the stream, so ATAK can mark
    -- the point the pod looks at. udp:// and srt:// (a video lease) addresses
    -- (armatak_klv.lua); srt takes a second ffmpeg.
    klv = false,
    -- KLV time: false sends UTC, true MISP time (ST 0603, 29 s ahead of UTC,
    -- with the leap seconds beside it), as the standard wants.
    klv_misp_time = false,
    -- The security marking in the KLV (ST 0102). Nothing is sent without all
    -- three:  { classification = 'UNCLASSIFIED', classifying_country = 'CA',
    --           object_countries = 'CA' }
    -- object_countries = 'map': the countries the mission's map covers.
    klv_security = nil,
    restart_s = 5,              -- restart a stream that stopped (1 at least; the wait doubles, to a minute, while it stops at once)
    -- A stream that stops sooner is tried again with the next encoder ('auto')
    -- or after a longer wait. Well over the 3 s ffmpeg waits for an SRT server
    -- that does not answer, so that such a try never counts as a stream.
    probe_s = 8,
    extra_args = '',            -- added before the output (e.g. '-vf hue=s=0'); an option given here replaces the gateway's own
    -- UDP and SRT (MPEG-TS): seconds the pictures are stamped ahead of the
    -- stream clock. ffmpeg's own 0.7 is that much delay in most players;
    -- false leaves it to ffmpeg, for a player that stutters with less.
    mux_delay_s = 0.1,
    log_path = nil,             -- ffmpeg's own output (default Logs\ArmaTAK-TGP-ffmpeg.log)
}

-- ---------------------------------------------------------------- displays and seats
-- The displays a pilot can pick in the TGP tab, per aircraft type. targets /
-- crop: the picture in DCS's renderer (capture inside DCS); viewport: its name
-- in a monitor setup (screen capture). seat: whose display it is (1 front /
-- pilot, 2 the other crew member). def: what an aircraft streams when nothing
-- is picked (ingame_displays and viewport above say the same).
local function hog(id, x0, x1, vp, def)
    return { id = id, label = id:upper() .. ' MFCD', targets = 'ccMFCD_Bake_SRC', crop = { x0, 0, x1, 1 },
             viewport = { vp }, def = def }
end
local function baked(id, label, name, vp, def, seat, under)
    return { id = id, label = label, targets = name .. '_SRC,' .. name, viewport = { vp }, def = def, seat = seat,
             under = under }
end
local A10 = { hog('left', 0, 0.5, 'LEFT_MFCD'), hog('right', 0.5, 1, 'RIGHT_MFCD', true) }
-- under: the sensor picture that DCS keeps apart from the symbols. The Viper's
-- right MFD is mfd1; mfd0 for the left one is likely but not yet seen in DCS.
M.CHOICES = {
    ['A-10C'] = A10,
    ['A-10C_2'] = A10,
    ['FA-18C_hornet'] = { baked('left', 'LEFT DDI', 'LMDI_Bake', 'LEFT_MFCD'),
                          baked('right', 'RIGHT DDI', 'RMDI_Bake', 'RIGHT_MFCD', true),
                          baked('centre', 'AMPCD', 'AMPCD_Bake', 'CENTER_MFCD') },
    ['F-16C_50'] = { baked('left', 'LEFT MFD', 'MFD_LCD_F16_LEFT', 'LEFT_MFCD', nil, nil, 'mfd0'),
                     baked('right', 'RIGHT MFD', 'MFD_LCD_F16_RIGHT', 'RIGHT_MFCD', true, nil, 'mfd1') },
    ['AH-64D_BLK_II'] = {
        baked('tedac', 'CPG TEDAC', 'TEDAC_LCD_AH64', 'TEDAC', true, 2, 'mfd1'),
        baked('cpg_left', 'CPG LEFT MPD', 'MFD_LCD_AH64_LEFT_CPG', 'LEFT_MFCD', nil, 2),
        baked('cpg_right', 'CPG RIGHT MPD', 'MFD_LCD_AH64_RIGHT_CPG', 'RIGHT_MFCD', nil, 2),
        baked('plt_left', 'PILOT LEFT MPD', 'MFD_LCD_AH64_LEFT_PLT', 'LEFT_MFCD', nil, 1),
        baked('plt_right', 'PILOT RIGHT MPD', 'MFD_LCD_AH64_RIGHT_PLT', 'RIGHT_MFCD', nil, 1),
    },
    -- screen capture only
    OH58D = { { id = 'right', label = 'RIGHT MFD', viewport = { 'RIGHT_MFCD' }, def = true },
              { id = 'left', label = 'LEFT MFD', viewport = { 'LEFT_MFCD' } } },
}
M.SEAT_NAMES = {
    ['AH-64D_BLK_II'] = { 'PILOT', 'CPG' }, OH58D = { 'PILOT', 'CPG' },
    ['F-14B'] = { 'PILOT', 'RIO' }, ['F-14A-135-GR'] = { 'PILOT', 'RIO' }, ['F-14A-135-GR-Early'] = { 'PILOT', 'RIO' },
    ['F-15ESE'] = { 'PILOT', 'WSO' }, ['F-4E-45MC'] = { 'PILOT', 'WSO' },
}

function M.seat_name(unit_type, seat)
    local n = M.SEAT_NAMES[unit_type or '']
    seat = tonumber(seat) or 1
    return n and n[seat] or ('SEAT ' .. seat)
end

-- Which unit and seat the player is in. id: DCS.getPlayerUnit(); slot:
-- net.get_player_info(me, 'slot'). The second seat of a multiplayer crew is
-- '<unit id>_2', which DCS's unit functions do not know.
-- -> unit id (nil: none), seat (1, 2, ...)
function M.crew(id, slot)
    id, slot = tostring(id or ''), tostring(slot or '')
    local base, seat = id:match('^(%d+)_(%d+)$')
    if base then return base, tonumber(seat) end
    base, seat = slot:match('^(%d+)_(%d+)$')
    if base and (id == '' or id == base) then return base, tonumber(seat) end
    if id == '' then return nil, 1 end
    return id, 1
end

local function copy(t)
    local o = {}
    for k, v in pairs(t) do o[k] = type(v) == 'table' and copy(v) or v end
    return o
end

-- Defaults overlaid with the user's settings (nested tables key by key).
-- ingame_user: the pilot's own ingame_displays entries, which the overlaid
-- table cannot tell from the built-in ones (S:ingame_display).
function M.options(user)
    local o = copy(M.DEFAULTS)
    for k, v in pairs(user or {}) do
        if type(v) == 'table' and type(o[k]) == 'table' and v[1] == nil and o[k][1] == nil then
            for k2, v2 in pairs(v) do o[k][k2] = v2 end
        else
            o[k] = v
        end
    end
    local mine = (user or {}).ingame_displays
    o.ingame_user = type(mine) == 'table' and mine or {}
    return o
end

local function esc(s)
    return (tostring(s or ''):gsub('&', '&amp;'):gsub('"', '&quot;'):gsub('<', '&lt;'):gsub('>', '&gt;'))
end

-- {unit} -> the DCS unit name, made safe for a URL path (same rule as
-- ArmaTAK's {dcsUnit}: anything but letters, digits, - and _ is dropped).
function M.expand(s, vars)
    if type(s) ~= 'string' then return s end
    local unit = tostring((vars or {}).unit or ''):gsub('[^%w%-_]', '')
    return (s:gsub('{unit}', function() return unit end))
end

-- The options with mediamtx turned into url/advertise_url and {unit}
-- filled in. -> options copy | nil, why
function M.resolve(o, vars)
    local m = o.mediamtx
    local uses = false
    local tpl = { o.url or '', o.advertise_url or '', type(m) == 'table' and tostring(m.path or '') or '' }
    for i = 1, 3 do
        if tpl[i]:find('{unit}', 1, true) then uses = true end
    end
    if uses and M.expand('{unit}', vars) == '' then return nil, '{unit} used but the player unit name is unknown' end
    local r = {}
    for k, v in pairs(o) do r[k] = v end
    if type(m) == 'table' then
        local host = tostring(m.host or ''):match('^%s*(.-)%s*$')
        local path = M.expand(tostring(m.path or ''), vars):gsub('^/+', '')
        if host == '' or path == '' then return nil, 'mediamtx needs host and path' end
        if path:find('[%s?&:#"]') then return nil, 'bad mediamtx path ' .. path end
        local sid = 'publish:' .. path
        if m.publish_user and m.publish_user ~= '' then
            sid = sid .. ':' .. tostring(m.publish_user) .. ':' .. tostring(m.publish_pass or '')
        end
        r.url = string.format('srt://%s:%d?streamid=%s&latency=%d&mode=caller', host,
            math.floor(tonumber(m.srt_port) or 8890), sid, math.floor((tonumber(m.latency_ms) or 200) * 1000))
        local login = ''
        if m.read_user and m.read_user ~= '' then
            login = tostring(m.read_user) .. ':' .. tostring(m.read_pass or '') .. '@'
        end
        r.advertise_url = string.format('rtsp://%s%s:%d/%s', login, host, math.floor(tonumber(m.rtsp_port) or 8554), path)
    else
        r.url = M.expand(o.url, vars)
        r.advertise_url = M.expand(o.advertise_url, vars)
    end
    return r
end

-- 'udp://239.1.2.3:5000?pkt_size=1316' -> 'udp', '239.1.2.3', 5000, '', query
function M.parse_url(url)
    if type(url) ~= 'string' then return nil end
    local proto, rest = url:match('^%s*(%a[%w+.-]*)://(.-)%s*$')
    if not proto then return nil end
    local query = rest:match('%?(.*)$') or ''
    rest = rest:gsub('%?.*$', '')
    local auth, path = rest:match('^([^/]*)(/.*)$')
    if not auth then auth, path = rest, '' end
    auth = auth:gsub('^.*@', '')
    local host, port = auth:match('^%[(.-)%]:(%d+)$')
    if not host then host, port = auth:match('^(.-):(%d+)$') end
    if not host then host = auth end
    if host == '' then return nil end
    return proto:lower(), host, tonumber(port), path, query
end

function M.is_multicast(host)
    local a = tonumber(tostring(host):match('^(%d+)%.%d+%.%d+%.%d+$'))
    return a ~= nil and a >= 224 and a <= 239
end

-- Is the pilot in a jet of a running mission? The stream may only run then:
-- otherwise it would send whatever is on the screen in the menus. DCS still
-- names the last jet after a mission ends, so the hooks pass `mission`, true
-- from onSimulationStart to onSimulationStop. In multiplayer the spectators
-- (side 0, no slot) and the slot screen do not count either.
function M.flying(dcs, net, mission)
    if not mission then return false end
    local ok, out = pcall(function()
        if not (dcs.isMultiplayer and dcs.isMultiplayer()) then return false end
        local me = net.get_my_player_id()
        return net.get_player_info(me, 'side') == 0 or net.get_player_info(me, 'slot') == ''
    end)
    return not (ok and out)
end

local function q(s)   -- quote one command-line argument, by CommandLineToArgvW's rules
    s = tostring(s)
    if s ~= '' and not s:find('[%s"]') then return s end
    -- a backslash counts only before a quote: double those, and any before the closing one
    s = s:gsub('(\\*)"', '%1%1\\"'):gsub('(\\+)$', '%1%1')
    return '"' .. s .. '"'
end

-- Runs a DCS settings file (options.lua, a MonitorSetup) in an empty
-- environment. -> env | nil, why
local function runFile(path, env, read)
    local src = read(path)
    if not src then return nil, 'cannot read ' .. path end
    if src:sub(1, 3) == '\239\187\191' then src = src:sub(4) end
    local chunk, err = loadstring(src, '@' .. path)
    if not chunk then return nil, err end
    setfenv(chunk, setmetatable(env, { __index = { math = math, string = string, table = table,
        pairs = pairs, ipairs = ipairs, tonumber = tonumber, tostring = tostring, type = type } }))
    local ok, e = pcall(chunk)
    if not ok then return nil, e end
    return env
end

local function readFile(path)
    local f = io.open(path, 'rb')
    if not f then return nil end
    local s = f:read('*a')
    f:close()
    return s
end

local function writeFile(path, text)
    local f = io.open(path, 'wb')
    if not f then return false end
    f:write(text); f:close()
    return true
end

-- The viewport rectangle from DCS's selected monitor setup.
-- writedir: Saved Games\DCS\ ; installdir: the DCS install (optional).
-- -> { x, y, w, h, name } | nil, why
function M.monitor_viewport(names, writedir, installdir, read)
    read = read or readFile
    local env, err = runFile(writedir .. 'Config\\options.lua', {}, read)
    if not env then return nil, 'options.lua: ' .. tostring(err) end
    local g = type(env.options) == 'table' and env.options.graphics or nil
    if type(g) ~= 'table' then return nil, 'options.lua has no graphics' end
    local setup = g.multiMonitorSetup
    if not setup or setup == '' then return nil, 'no monitor setup selected' end
    local w, h = tonumber(g.width), tonumber(g.height)
    if not w or not h then return nil, 'options.lua has no resolution' end
    local screen = { width = w, height = h, aspect = w / h }
    local file, why
    for _, dir in ipairs({ writedir, installdir }) do
        if dir then
            local p = dir .. 'Config\\MonitorSetup\\' .. setup .. '.lua'
            if read(p) then
                file, why = runFile(p, { screen = screen, _ = function(x) return x end }, read)
                if file then break end
            end
        end
    end
    if not file then return nil, 'monitor setup "' .. setup .. '": ' .. tostring(why or 'file not found') end
    for _, n in ipairs(type(names) == 'table' and names or { names }) do
        local v = file[n]
        if type(v) == 'table' and tonumber(v.width) and tonumber(v.height) then
            -- the launcher's setup says where the window starts (above / left of the main monitor)
            local win = type(file.ARMATAK_WINDOW) == 'table' and file.ARMATAK_WINDOW or nil
            local wx, wy = win and tonumber(win.x) or 0, win and tonumber(win.y) or 0
            return { x = (tonumber(v.x) or 0) + wx, y = (tonumber(v.y) or 0) + wy, w = tonumber(v.width),
                     h = tonumber(v.height), name = n, setup = setup, wx = wx, wy = wy }
        end
    end
    return nil, 'monitor setup "' .. setup .. '" does not export ' .. table.concat(type(names) == 'table' and names or { names }, ' or ')
end

-- The viewports screen capture looks for when nothing is picked.
local function viewportNames(o, unit_type)
    local vp = o.viewport or {}
    return (type(vp) == 'string' and { vp }) or vp[unit_type] or vp.default or { 'RIGHT_MFCD' }
end

-- Do the pilot's settings look for others than the built-in ones?
local function ownViewport(o, unit_type)
    local function list(n) return type(n) == 'table' and table.concat(n, ',') or tostring(n) end
    return list(viewportNames(o, unit_type)) ~= list(viewportNames(M.DEFAULTS, unit_type))
end

-- A capture area fixed by the settings (region, aircraft), not 'auto'.
local function fixedRegion(o, unit_type)
    local r = (o.aircraft or {})[unit_type] or o.region
    return r ~= nil and r ~= 'auto'
end

-- The capture rectangle for an aircraft type. -> { x, y, w, h } | nil, why
function M.region_for(o, unit_type, dirs, viewports)
    local r = (o.aircraft or {})[unit_type] or o.region
    if r == 'auto' or r == nil then
        local names = viewports or viewportNames(o, unit_type)
        if #names == 0 then return nil, 'no screen area is known for this aircraft' end
        if not dirs or not dirs.writedir then return nil, 'region auto: no Saved Games path' end
        local why
        r, why = M.monitor_viewport(names, dirs.writedir, dirs.installdir, dirs.read)
        if not r then return nil, why end
    end
    if type(r) ~= 'table' then return nil, 'bad region' end
    local function even(v, d) v = math.floor(tonumber(v) or d); return v - v % 2 end
    return { x = math.floor((tonumber(r.x) or 0) + (tonumber(o.window_x) or 0)),
             y = math.floor((tonumber(r.y) or 0) + (tonumber(o.window_y) or 0)),
             w = even(r.w, 600), h = even(r.h, 600), name = r.name, setup = r.setup,
             wx = (tonumber(r.wx) or 0) + (tonumber(o.window_x) or 0), wy = (tonumber(r.wy) or 0) + (tonumber(o.window_y) or 0) }
end

-- The display output (native.display_outputs()) holding a desktop rectangle.
-- outputs: a list or a function returning one. -> output | nil, why
function M.pick_output(outputs, x, y, w, h)
    if type(outputs) == 'function' then
        local ok, l = pcall(outputs)
        outputs = ok and l or nil
    end
    if type(outputs) ~= 'table' or #outputs == 0 then return nil, 'no display outputs (set monitor = <number>)' end
    for _, o in ipairs(outputs) do
        if x >= o.x and y >= o.y and x + w <= o.x + o.w and y + h <= o.y + o.h then return o end
    end
    return nil, string.format('region %d,%d %dx%d is not inside one monitor', x, y, w, h)
end

-- How long a stream must stay up to count as started (tgp_video.probe_s).
local function probe_s(o)
    local p = tonumber(o.probe_s)
    if not p or p ~= p or p < 0 then p = M.DEFAULTS.probe_s end
    return p
end

local ENCODER_ARGS = {
    libx264 = '-c:v libx264 -preset ultrafast -tune zerolatency',
    -- -delay 0: without it NVENC holds two frames back (80 ms at 25 fps)
    h264_nvenc = '-c:v h264_nvenc -preset p1 -tune ll -zerolatency 1 -delay 0',
    h264_amf = '-c:v h264_amf -usage lowlatency -quality speed',
    -- -async_depth 1: without it QSV holds four frames back
    h264_qsv = '-c:v h264_qsv -preset veryfast -async_depth 1',
}

-- An srt:// url with the mode the gateway needs: a streamid means publishing
-- to a server (MediaMTX: publish:<path>), so call it; otherwise listen for one
-- viewer.
function M.srt_url(url)
    local given = url:match('%?(.*)$')
    if given and given:find('mode=') then return url end
    local mode = (given and given:find('streamid=')) and 'caller' or 'listener'
    return url .. (given and '&' or '?') .. 'mode=' .. mode
end

-- KLV on an SRT stream: the second ffmpeg, which takes the stream with its
-- metadata from the relay on 127.0.0.1:port and passes it on as it is.
-- It ends by itself when nothing has arrived for 5 s.
function M.forward_command(o, port)
    local ff = o.ffmpeg
    if ff == nil or ff == '' or ff == 'auto' then ff = 'ffmpeg' end
    local d = tonumber(o.mux_delay_s)
    if not d or d ~= d or d < 0 or d > 10 then d = M.DEFAULTS.mux_delay_s end
    local args = { q(ff), '-hide_banner -loglevel warning' .. (o.keys and '' or ' -nostdin'),
        '-fflags nobuffer -probesize 500000 -analyzeduration 1000000 -f mpegts',
        '-i ' .. q(string.format('udp://127.0.0.1:%d?timeout=5000000&fifo_size=100000&overrun_nonfatal=1', port)),
        -- ffmpeg waits for the next KLV packet before it writes the pictures
        -- after it; no longer than 0.1 s, or a pause in the metadata (no
        -- position, a busy game) freezes the video
        '-map 0 -c copy -max_interleave_delta 100000' }
    if o.mux_delay_s ~= false then args[#args + 1] = string.format('-muxdelay %g', d) end
    args[#args + 1] = '-f mpegts -flush_packets 1 ' .. q(M.srt_url(o.url))
    return table.concat(args, ' ')
end

-- The ffmpeg command line for one encoder. -> string | nil, why
function M.command(o, unit_type, encoder, dirs)
    local r, rwhy
    if o.capture == 'ingame' then
        -- frame_w / frame_h: the size the DLL is copying (S:ingame)
        if not o.frame_w or not o.frame_h then return nil, 'no picture size from the in-game capture' end
        r = { x = 0, y = 0, w = o.frame_w, h = o.frame_h }
    else
        r, rwhy = M.region_for(o, unit_type, dirs, o.picked_viewport)
    end
    if not r then return nil, rwhy end
    if r.w < 16 or r.h < 16 then return nil, 'capture region too small' end
    local proto, host, port = M.parse_url(o.url)
    if not proto then return nil, 'bad url ' .. tostring(o.url) end
    local fps = math.max(1, math.floor(tonumber(o.fps) or 25))
    local h = math.floor(tonumber(o.height) or r.h)
    h = h - h % 2
    local asp = type(o.aspect) == 'table' and tonumber(o.aspect[unit_type]) or tonumber(o.aspect)
    local sw = -2
    if asp and asp > 0 then sw = math.floor(h * asp + 0.5); sw = sw - sw % 2 end
    -- setsar: a stretched export scaled back to the display's shape has square pixels again
    local scale = string.format('scale=%d:%d:flags=bilinear,%sformat=yuv420p', sw, h, sw > 0 and 'setsar=1,' or '')
    local ff = o.ffmpeg
    if ff == nil or ff == '' or ff == 'auto' then ff = 'ffmpeg' end
    -- o.keys: ffmpeg's stdin is a pipe and a 'q' in it ends the stream (S:stop)
    local args = { q(ff), '-hide_banner -loglevel warning' .. ((o.keys and o.capture ~= 'ingame') and '' or ' -nostdin') }
    if o.capture == 'ingame' then
        args[#args + 1] = string.format('-f rawvideo -pix_fmt bgr0 -video_size %dx%d -framerate %d -use_wallclock_as_timestamps 1 -i pipe:0',
            r.w, r.h, fps)
        args[#args + 1] = '-vf ' .. q(scale) .. ' -r ' .. fps
    elseif o.capture == 'gdigrab' then
        args[#args + 1] = string.format('-f gdigrab -framerate %d -draw_mouse 0 -offset_x %d -offset_y %d -video_size %dx%d -i desktop',
            fps, r.x, r.y, r.w, r.h)
        args[#args + 1] = '-vf ' .. q(scale)
    elseif o.capture == 'gfxcapture' then
        -- window client area: the viewport's own coordinates, no window offset
        local wx = r.x - math.floor(r.wx or 0)   -- window client area: back to viewport coordinates
        local wy = r.y - math.floor(r.wy or 0)
        args[#args + 1] = '-f lavfi -i ' .. q(string.format(
            'gfxcapture=window_exe=%s:capture_cursor=0:max_framerate=%d', o.window_exe or 'DCS.exe', fps))
        args[#args + 1] = '-r ' .. fps .. ' -vf ' .. q(string.format('hwdownload,format=bgra,crop=%d:%d:%d:%d,', r.w, r.h, wx, wy) .. scale)
    elseif o.capture == 'ddagrab' or o.capture == nil then
        local idx, ox, oy, adapter = tonumber(o.monitor), r.x, r.y, tonumber(o.adapter) or 0
        if not idx then
            local out, why = M.pick_output(dirs and dirs.outputs, r.x, r.y, r.w, r.h)
            if not out then return nil, why end
            idx, ox, oy, adapter = out.idx, r.x - out.x, r.y - out.y, out.adapter or 0
        end
        -- ddagrab as a filter-graph source, so it captures on the adapter
        -- that owns the monitor (a virtual monitor has its own).
        -- ffmpeg hands an encoder the first device of a type it can use: NVENC
        -- would take the capture adapter's D3D11 device (e.g. an AMD iGPU) and
        -- fail with "no encode device", so give it a CUDA device (after the
        -- D3D11 one: the other order breaks ddagrab).
        args[#args + 1] = string.format('-init_hw_device d3d11va=tgp:%d%s -filter_hw_device tgp', math.floor(adapter),
            encoder == 'h264_nvenc' and ' -init_hw_device cuda=nv' or '')
        args[#args + 1] = '-filter_complex ' .. q(string.format(
            'ddagrab=output_idx=%d:framerate=%d:draw_mouse=0:offset_x=%d:offset_y=%d:video_size=%dx%d,hwdownload,format=bgra,',
            math.floor(idx), fps, ox, oy, r.w, r.h) .. scale)
    else
        return nil, 'unknown capture ' .. tostring(o.capture)
    end
    local enc = ENCODER_ARGS[encoder]
    if not enc then return nil, 'unknown encoder ' .. tostring(encoder) end
    local kb = math.max(100, math.floor(tonumber(o.bitrate_k) or 1500))
    args[#args + 1] = string.format('%s -bf 0 -g %d -b:v %dk -maxrate %dk -bufsize %dk -an', enc, fps * 2, kb, kb, math.floor(kb / 2))
    -- MPEG-TS (UDP and SRT): ffmpeg stamps every picture 0.7 s ahead of the
    -- stream clock, and a player that follows the clock shows them that much later.
    if (proto == 'udp' or proto == 'srt') and o.mux_delay_s ~= false then
        local d = tonumber(o.mux_delay_s)
        if not d or d ~= d or d < 0 or d > 10 then d = M.DEFAULTS.mux_delay_s end
        args[#args + 1] = string.format('-muxdelay %g', d)
    end
    -- The pilot's own options come after everything set above: ffmpeg keeps
    -- the last value it is given, so theirs stand.
    if o.extra_args and o.extra_args ~= '' then args[#args + 1] = o.extra_args end
    local out
    if proto == 'udp' then
        local opts = 'pkt_size=1316'
        if M.is_multicast(host) then opts = opts .. '&ttl=' .. math.floor(tonumber(o.ttl) or 1) end
        local base = o.url:gsub('%?.*$', '')
        local given = o.url:match('%?(.*)$')
        out = '-f mpegts -mpegts_flags resend_headers -flush_packets 1 ' .. q(base .. '?' .. (given and (given .. '&') or '') .. opts)
    elseif proto == 'srt' then
        out = '-f mpegts -flush_packets 1 ' .. q(M.srt_url(o.url))
    elseif proto == 'rtsp' then
        out = '-f rtsp -rtsp_transport tcp ' .. q(o.url)
    elseif proto == 'rtmp' or proto == 'rtmps' then
        out = '-f flv ' .. q(o.url)
    else
        return nil, 'unsupported url ' .. proto .. '://'
    end
    args[#args + 1] = out
    return table.concat(args, ' ')
end

-- The URL ATAK should open. -> url | nil, why
function M.view_url(o)
    local u = o.advertise_url
    if u and u ~= '' then return u end
    local proto, host = M.parse_url(o.url)
    if not proto then return nil, 'bad url' end
    if host == '0.0.0.0' or host == '127.0.0.1' or host == 'localhost' then
        return nil, 'set advertise_url (ffmpeg ' .. proto .. ' on ' .. host .. ' is not reachable from ATAK)'
    end
    return (o.url:gsub('%?.*$', ''))
end

-- <__video> with a ConnectionEntry (what ATAK's VideoDetailHandler reads).
function M.video_detail(url, uid, alias)
    local proto, host, port, path = M.parse_url(url)
    if not proto then return '' end
    return string.format('<__video uid="%s" url="%s"><ConnectionEntry uid="%s" alias="%s" protocol="%s" address="%s" port="%d" path="%s"'
        .. ' roverPort="-1" rtspReliable="%d" ignoreEmbeddedKLV="false" networkTimeout="12000" bufferTime="-1"/></__video>',
        esc(uid), esc(url), esc(uid), esc(alias), esc(proto), esc(host), port or -1, esc(path),
        proto == 'rtsp' and 1 or 0)
end

-- Bearing (deg true), elevation (deg, negative = down) and slant range (m)
-- from the jet to a ground point (flat-earth locally: fine at pod ranges).
function M.look(pos, pt)
    local R = 6371000
    local la1, la2 = math.rad(pos.lat), math.rad(pt.lat)
    local dlo = math.rad(pt.lon - pos.lon)
    local y = math.sin(dlo) * math.cos(la2)
    local x = math.cos(la1) * math.sin(la2) - math.sin(la1) * math.cos(la2) * math.cos(dlo)
    local az = math.deg(math.atan2(y, x)) % 360
    local a = math.sin((la2 - la1) / 2) ^ 2 + math.cos(la1) * math.cos(la2) * math.sin(dlo / 2) ^ 2
    local ground = 2 * R * math.atan2(math.sqrt(a), math.sqrt(1 - a))
    local dz = (pt.alt_m or 0) - (pos.alt_m or 0)
    return az, math.deg(math.atan2(dz, ground)), math.sqrt(ground * ground + dz * dz)
end

function M.sensor_detail(pos, pt, fov, vfov)
    local az, el, rng = M.look(pos, pt)
    fov = tonumber(fov) or 4
    vfov = tonumber(vfov) or fov
    return string.format('<sensor azimuth="%.1f" elevation="%.1f" roll="0.0" fov="%.2f" vfov="%.2f" range="%d"'
        .. ' north="0.0" model="TGP" type="r-e" version="0.6"/>', az, el, fov, vfov, math.floor(rng + 0.5))
end

-- Where ffmpeg.exe is, for ffmpeg = 'auto'. fs = { exists = fn(path) -> bool,
-- dir = fn(path) -> list of names, getenv = fn(name) -> string, mod = the
-- mod folder }. -> path (or 'ffmpeg', meaning PATH), where
function M.find_ffmpeg(fs)
    fs = fs or {}
    local exists = fs.exists or function() return false end
    local dir = fs.dir or function() return {} end
    local env = function(n) local ok, v = pcall(fs.getenv or os.getenv, n); return ok and v or nil end
    local function slash(p) return (p:match('[\\/]$') and p or (p .. '\\')) end
    local cands = {}
    local function add(p, where) if p then cands[#cands + 1] = { p, where } end end
    local function under(base, pattern, sub, where)
        if not base then return end
        local ok, names = pcall(dir, base)
        if not ok or type(names) ~= 'table' then return end
        table.sort(names, function(a, b) return a > b end)   -- newest version first
        for _, n in ipairs(names) do
            if n:lower():match(pattern) then add(slash(base) .. n .. sub, where) end
        end
    end
    if fs.mod then add(slash(fs.mod) .. 'bin\\ffmpeg.exe', 'mod bin') end
    add('C:\\ffmpeg\\bin\\ffmpeg.exe', 'C:\\ffmpeg')
    under('C:\\ffmpeg', '^ffmpeg', '\\bin\\ffmpeg.exe', 'C:\\ffmpeg')
    local la = env('LOCALAPPDATA')
    if la then
        add(slash(la) .. 'Microsoft\\WinGet\\Links\\ffmpeg.exe', 'winget')
        local pk = slash(la) .. 'Microsoft\\WinGet\\Packages'
        local ok, names = pcall(dir, pk)
        if ok and type(names) == 'table' then
            for _, n in ipairs(names) do
                if n:lower():match('ffmpeg') then under(pk .. '\\' .. n, '^ffmpeg', '\\bin\\ffmpeg.exe', 'winget') end
            end
        end
    end
    local up = env('USERPROFILE')
    if up then add(slash(up) .. 'scoop\\shims\\ffmpeg.exe', 'scoop') end
    local pd = env('ProgramData') or 'C:\\ProgramData'
    add(slash(pd) .. 'chocolatey\\bin\\ffmpeg.exe', 'chocolatey')
    local pf = env('ProgramFiles') or 'C:\\Program Files'
    add(slash(pf) .. 'ffmpeg\\bin\\ffmpeg.exe', 'Program Files')
    for _, c in ipairs(cands) do
        local ok, yes = pcall(exists, c[1])
        if ok and yes then return c[1], c[2] end
    end
    return 'ffmpeg', 'PATH'
end

-- ---------------------------------------------------------------- pasted address
-- A stream address the pilot pastes into the TGP tab (a CloudTAK lease):
--   rtsp://[user:pass@]host[:8554]/<lease path>      what CloudTAK shows
--   srt://host[:8890]?streamid=publish:<lease path>[:user:pass]
-- A login in the address is the one for streaming (publishing). viewer:
-- 'user:pass' for watching, when the lease has logins. Everything is
-- checked here, because it ends up on ffmpeg's command line.
-- -> mediamtx table { host, path, rtsp_port | srt_port, logins } | nil, why
local function unpct(s)
    return (s:gsub('%%(%x%x)', function(h) return string.char(tonumber(h, 16)) end))
end
local function loginOk(s) return #s >= 1 and #s <= 128 and s:find('^[%w%-_%.~!%*%+=,]+$') ~= nil end
local function splitLogin(s, what)
    local u, p = s:match('^([^:]*):(.*)$')
    if not u then return nil, nil, what .. ' must be user:password' end
    u, p = unpct(u), unpct(p)
    if not loginOk(u) or not loginOk(p) then
        return nil, nil, what .. ' has characters that cannot be used (letters, digits and - _ . ~ ! * + = , only)'
    end
    return u, p
end
function M.parse_address(text, viewer)
    if type(text) ~= 'string' then return nil, 'no address' end
    local a = text:match('^%s*(.-)%s*$'):gsub('^["\'<]+', ''):gsub('["\'>]+$', '')
    if a == '' then return nil, 'paste the rtsp:// address of your video lease first' end
    if #a > 400 then return nil, 'the address is too long' end
    if a:find('[%s%c"\'`<>|^\\]') then return nil, 'the address has a space or a character that cannot be used' end
    local proto, rest = a:match('^(%a+)://(.+)$')
    proto = proto and proto:lower()
    if proto ~= 'rtsp' and proto ~= 'srt' then
        return nil, 'the address must start with rtsp:// (or srt://), as CloudTAK shows it for the lease'
    end
    local m = {}
    local query = rest:match('%?(.*)$') or ''
    rest = rest:gsub('[?#].*$', '')
    local auth, path = rest:match('^([^/]*)/?(.*)$')
    local login, hostport = auth:match('^(.*)@([^@]*)$')
    if not login then hostport = auth end
    local host, port = hostport:match('^(.-):(%d+)$')
    if not host then host = hostport end
    if host == '' or #host > 253 or not host:find('^[%w%.%-]+$') or host:find('^[%.%-]') then
        return nil, 'the address has no usable server name'
    end
    if port then
        port = tonumber(port)
        if not port or port < 1 or port > 65535 then return nil, 'the port in the address is not a port number' end
    end
    m.host = host
    if proto == 'rtsp' then
        m.rtsp_port = port
        if login then
            local why
            m.publish_user, m.publish_pass, why = splitLogin(login, 'the login in the address')
            if not m.publish_user then return nil, why end
        end
    else
        m.srt_port = port
        local sid = unpct(query:match('streamid=([^&]*)') or '')
        local parts = {}
        for part in (sid .. ':'):gmatch('(.-):') do parts[#parts + 1] = part end
        if parts[1] ~= 'publish' or not parts[2] or #parts > 4 or #parts == 3 then
            return nil, 'an srt:// address needs ?streamid=publish:<lease path>'
        end
        path = parts[2]
        if parts[3] then
            if not loginOk(parts[3]) or not loginOk(parts[4]) then return nil, 'the login in the address has characters that cannot be used' end
            m.publish_user, m.publish_pass = parts[3], parts[4]
        end
    end
    path = path:gsub('^/+', ''):gsub('/+$', '')
    if path == '' then return nil, 'the address has no lease path after the server name' end
    if #path > 200 or not path:find('^[%w%-_%./]+$') or path:find('%.%.', 1) or path:find('//', 1, true) then
        return nil, 'the lease path has characters that cannot be used'
    end
    m.path = path
    if type(viewer) == 'string' and viewer:match('^%s*(.-)%s*$') ~= '' then
        local why
        m.read_user, m.read_pass, why = splitLogin(viewer:match('^%s*(.-)%s*$'), 'the viewer login')
        if not m.read_user then return nil, why end
    end
    return m
end

-- ---------------------------------------------------------------- streamer
local S = {}
S.__index = S

-- dirs = { writedir = 'C:\\...\\Saved Games\\DCS\\', installdir = 'D:\\DCS World\\' } for region 'auto'.
function M.new(user, native, log, dirs)
    local o = M.options(user)
    local enc = {}
    if o.encoder == 'auto' or o.encoder == nil then
        for _, e in ipairs(o.encoders) do enc[#enc + 1] = e end
    else
        enc[1] = o.encoder
    end
    local self = setmetatable({ o = o, N = native, log = log or function() end, encs = enc, ei = 1, dirs = dirs,
                          id = nil, started = nil, next_try = 0, unit_type = nil, dead = false,
                          proven = false, fails = 0,     -- see S:tick
                          last_why = nil, on = o.autostart == true }, S)
    self.user_mediamtx = o.mediamtx      -- what the settings say, before any lease
    local d = dirs or {}
    -- logs from earlier versions, before ffmpeg is started
    for _, p in ipairs({ o.log_path or '', self:klv_log_path() }) do
        if M.scrub(p) then self.log('video: took stream passwords out of ' .. p) end
    end
    self:address_load()
    self:klv_load()
    self:display_load()
    -- The pilot's own address (a lease path pasted into mediamtx, or a url)
    -- comes first: no lease is asked for, from the hub or with a token.
    local u = type(user) == 'table' and user or {}
    if u.url ~= nil or u.advertise_url ~= nil or (type(u.mediamtx) == 'table' and u.mediamtx.path ~= nil and u.mediamtx.path ~= '') then
        self.own_address = true
        if o.cloudtak ~= nil then self.log('video: tgp_video has its own stream address; cloudtak is not used') end
        return self
    end
    local okL, LS = pcall(require, 'armatak_tgp_lease')
    local okF, F = pcall(require, 'armatak_sadl_format')
    if not okL or not okF then
        if o.cloudtak ~= nil or d.hub_send then self.log('video: leases off (' .. tostring(not okL and LS or F) .. ')') end
        return self
    end
    -- the pilot's own CloudTAK token
    if type(o.cloudtak) == 'table' and (o.cloudtak.url or o.cloudtak.token) then
        self.lease = LS.new(o.cloudtak, { native = native, log = self.log, dir = d.writedir, decode = F.json_decode,
                                          encode = F.json_encode, time = d.time, read = d.lease_read,
                                          write = d.lease_write, remove = d.lease_remove })
    end
    -- a lease from the server's gateway hub (o.hub_lease = false: never)
    if d.hub_send and o.hub_lease ~= false then
        self.hub_lease = LS.hub(type(o.hub_lease) == 'table' and o.hub_lease or {},
                                { send = d.hub_send, log = self.log, time = d.time })
    end
    if self:lease_source() then o.mediamtx = nil end
    return self
end

-- Where the stream's address comes from. An address in the pilot's settings
-- (M.new) comes first: then there is no source at all. Otherwise the hub
-- while it offers a lease, else the pilot's own token, else nil (the default
-- LAN multicast url).
function S:lease_source()
    if self.ui_address then return nil end
    if self.hub_lease and self.hub_lease:active() then return self.hub_lease end
    return self.lease
end

-- The hub link's side: its welcome (offers leases or not) and its answers.
function S:hub_offer(on)
    if not self.hub_lease then return end
    local before = self:lease_source()
    self.hub_lease:offer(on)
    if self:lease_source() ~= before then self:lease_changed() end
end

function S:hub_message(m, now)
    if self.hub_lease then self.hub_lease:on_message(m, now) end
end

-- Another source took over: a stopped stream starts on its address (a
-- running one keeps the lease it has until it stops).
function S:lease_changed()
    if self.id then return end
    self.o.mediamtx = (not self:lease_source()) and self:own_mediamtx() or nil
    self:fresh()
end

-- The lease for this stream, as o.mediamtx (the user's own mediamtx keys,
-- e.g. latency_ms, stay). -> true | false, why
function S:lease_ready(now)
    local src = self:lease_source()
    if not src then
        self.o.mediamtx = self:own_mediamtx()
        return true
    end
    local player = self.dirs and type(self.dirs.player) == 'function' and select(2, pcall(self.dirs.player)) or nil
    local m, why = src:get(now, { player = type(player) == 'string' and player or '' })
    if not m then return false, why end
    local mm = {}
    for k, v in pairs(type(self.user_mediamtx) == 'table' and self.user_mediamtx or {}) do mm[k] = v end
    for _, k in ipairs({ 'host', 'path', 'publish_user', 'publish_pass', 'read_user', 'read_pass' }) do mm[k] = m[k] end
    for _, k in ipairs({ 'srt_port', 'rtsp_port' }) do if m[k] then mm[k] = m[k] end end
    self.o.mediamtx = mm
    return true
end

-- The pilot's own address as mediamtx: the one saved from the TGP tab over
-- the settings' mediamtx (whose other keys, e.g. latency_ms, stay).
function S:own_mediamtx()
    if not self.ui_address then return self.user_mediamtx end
    local mm = {}
    for k, v in pairs(type(self.user_mediamtx) == 'table' and self.user_mediamtx or {}) do mm[k] = v end
    for _, k in ipairs({ 'host', 'path', 'publish_user', 'publish_pass', 'read_user', 'read_pass' }) do mm[k] = self.ui_address[k] end
    for _, k in ipairs({ 'srt_port', 'rtsp_port' }) do if self.ui_address[k] then mm[k] = self.ui_address[k] end end
    return mm
end

-- The address saved from the TGP tab lives in its own small file, so the
-- pilot's settings file is never rewritten.
function S:address_file()
    local d = self.dirs or {}
    return d.address_file or (d.writedir and (d.writedir .. 'Config\\ArmaTAK-TGP-address.txt')) or nil
end

local ADDRESS_KEYS = { 'host', 'path', 'rtsp_port', 'srt_port', 'publish_user', 'publish_pass', 'read_user', 'read_pass' }

-- The saved file is one 'key=value' per line; it is checked again on the
-- way in, like a pasted address.
function S:address_load()
    local d, path = self.dirs or {}, self:address_file()
    if not path then return end
    local ok, src = pcall(d.address_read or readFile, path)
    if not ok or type(src) ~= 'string' then return end
    local t = {}
    for k, v in src:gmatch('([%w_]+)=([^\r\n]*)') do t[k] = v end
    local login = t.publish_user and (t.publish_user .. ':' .. tostring(t.publish_pass or '') .. '@') or ''
    local m, why = M.parse_address('rtsp://' .. login .. tostring(t.host or '') .. '/' .. tostring(t.path or ''),
        t.read_user and (t.read_user .. ':' .. tostring(t.read_pass or '')) or nil)
    if not m then self.log('video: the saved stream address is not used (' .. tostring(why) .. ')'); return end
    for _, k in ipairs({ 'rtsp_port', 'srt_port' }) do
        local p = tonumber(t[k])
        if p and p >= 1 and p <= 65535 then m[k] = math.floor(p) end
    end
    self.ui_address = m
    self.o.mediamtx = self:own_mediamtx()
    self.log('video: using the stream address saved from the TGP tab (' .. m.host .. ')')
end

-- SAVE in the TGP tab. A running stream restarts on the new address.
-- -> true | false, why
function S:set_address(text, viewer)
    local m, why = M.parse_address(text, viewer)
    if not m then return false, why end
    local d, path = self.dirs or {}, self:address_file()
    local saved = false
    if path then
        local L = {}
        for _, k in ipairs(ADDRESS_KEYS) do if m[k] ~= nil then L[#L + 1] = k .. '=' .. tostring(m[k]) end end
        local body = table.concat(L, '\n') .. '\n'
        local write = d.address_write or function(p, s)
            local f = io.open(p, 'wb')
            if not f then return false end
            f:write(s); f:close()
            return true
        end
        local ok, done = pcall(write, path, body)
        saved = ok and done ~= false
    end
    self:stop('new stream address')
    self.ui_address = m
    self.o.mediamtx = self:own_mediamtx()
    self:fresh(true)
    self.log('video: stream address set from the TGP tab (' .. m.host .. (saved and '' or ', not saved to disk') .. ')')
    if not saved then return true, 'in use, but it could not be saved: paste it again after a DCS restart' end
    return true
end

-- CLEAR in the TGP tab: back to the settings file, the hub or the token.
function S:clear_address()
    if not self.ui_address then return false end
    local d, path = self.dirs or {}, self:address_file()
    if path then pcall(d.address_remove or os.remove, path) end
    self:stop('stream address cleared')
    self.ui_address = nil
    self.o.mediamtx = (not self:lease_source()) and self.user_mediamtx or nil
    self:fresh(true)
    self:leases_retry()
    self.log('video: stream address from the TGP tab cleared')
    return true
end

function S:leases_retry()
    if self.lease then self.lease:retry() end
    if self.hub_lease then self.hub_lease:retry() end
end

function S:running() return self.id ~= nil end

-- ---------------------------------------------------------------- the display picked in the TGP tab
-- One file, a line per aircraft and seat ('F-16C_50/1=left').
function S:display_file()
    local d = self.dirs or {}
    return d.display_file or (d.writedir and (d.writedir .. 'Config\\ArmaTAK-TGP-display.txt')) or nil
end

function S:display_load()
    self.picks = {}
    local d, path = self.dirs or {}, self:display_file()
    if not path then return end
    local ok, src = pcall(d.display_read or readFile, path)
    if not ok or type(src) ~= 'string' then return end
    for k, v in src:gmatch('([%w_%-]+/%d+)=([%w_]+)') do self.picks[k] = v end
end

local function choice(unit_type, id)
    for _, c in ipairs(M.CHOICES[unit_type or ''] or {}) do if c.id == id then return c end end
end

-- Has this aircraft a display that can be copied inside DCS?
local function copiable(unit_type)
    for _, c in ipairs(M.CHOICES[unit_type or ''] or {}) do if c.targets then return true end end
    return false
end

-- The displays offered in this seat: its own first, then the other seat's (one
-- person can change seats in the same PC without DCS saying so).
function S:choices(unit_type, seat)
    local mine, other = {}, {}
    for _, c in ipairs(M.CHOICES[unit_type or ''] or {}) do
        local t = (c.seat == nil or c.seat == (seat or 1)) and mine or other
        t[#t + 1] = c
    end
    for _, c in ipairs(other) do mine[#mine + 1] = c end
    return mine
end

-- The display this seat streams when nothing is picked (settings aside).
function S:usual(unit_type, seat)
    seat = seat or self.seat or 1
    local first
    for _, x in ipairs(self:choices(unit_type, seat)) do
        -- another seat than the first: its own display comes before the default
        if seat > 1 and x.seat == seat then
            if x.def then return x end
            first = first or x
        elseif x.def and not first then
            return x
        end
    end
    return first
end

-- -> the display in use, and whether the pilot picked it (nil: none listed)
function S:chosen(unit_type, seat)
    seat = seat or self.seat or 1
    local c = choice(unit_type, self.picks[tostring(unit_type) .. '/' .. seat])
    if c then return c, true end
    return self:usual(unit_type, seat), false
end

-- With nothing picked, the pilot's own settings may stream something else than
-- the usual display. Then DISPLAY has a step of its own for them.
function S:own_step(unit_type)
    if self.o.capture == 'ingame' then
        if self.o.ingame_user[unit_type] ~= nil then return true end
        -- copied inside DCS: a viewport setting changes nothing
        if copiable(unit_type) and not self.rt_why then return false end
    end
    return ownViewport(self.o, unit_type)
end

-- A fixed capture area shows the same picture whatever is picked: only a
-- display copied inside DCS can change it.
function S:display_locked(unit_type)
    return fixedRegion(self.o, unit_type)
        and not (self.o.capture == 'ingame' and self.N.rt_open ~= nil and copiable(unit_type))
end

-- A stream changes display this long after the last press of DISPLAY, so that
-- stepping through the list does not start ffmpeg on every step.
local SWITCH_S = 1.5

-- The button of the TGP tab: the next display in the list, remembered for this
-- aircraft and seat. Coming round to the usual one forgets the pick; settings
-- of the pilot's own are a step instead. A running stream changes over after
-- SWITCH_S without another press (S:tick).
-- -> true | false, why
function S:next_display(unit_type, seat)
    seat = seat or self.seat or 1
    local list = self:choices(unit_type, seat)
    local own = self:own_step(unit_type)
    if #list + (own and 1 or 0) < 2 then return false, 'this aircraft has one display to pick' end
    if self:display_locked(unit_type) then return false, 'your settings fix the area captured' end
    local cur, picked = self:chosen(unit_type, seat)
    local nxt = list[1]                     -- from the settings' step: the first
    if picked or not own then
        for k, c in ipairs(list) do
            if c == cur then
                nxt = list[k % #list + 1]
                if own and k == #list then nxt = nil end    -- after the last: the settings
            end
        end
    end
    if not own and nxt == self:usual(unit_type, seat) then nxt = nil end
    local label = nxt and nxt.label or (own and 'from your settings') or self:usual(unit_type, seat).label
    local key = tostring(unit_type) .. '/' .. seat
    self.picks[key] = nxt and nxt.id or nil
    self.fov_seek = nil     -- the pod page is looked for afresh
    local d, path = self.dirs or {}, self:display_file()
    local saved = false
    if path then
        local L = {}
        for k, v in pairs(self.picks) do L[#L + 1] = k .. '=' .. v end
        table.sort(L)
        local write = d.display_write or function(p, s)
            local f = io.open(p, 'wb')
            if not f then return false end
            f:write(s); f:close()
            return true
        end
        local ok, done = pcall(write, path, table.concat(L, '\n') .. '\n')
        saved = ok and done ~= false
    end
    self:fresh()
    if self.on then
        -- nothing streams yet: no more waiting for the display just left
        if not self.id then self:ingame_close() end
        self.switch_at = (self.now or 0) + SWITCH_S
    end
    self.log('video: display ' .. label .. ' for ' .. key .. ' (pilot)' .. (saved and '' or ', not saved to disk'))
    return true
end

-- What the capture inside DCS copies: the display picked; else the pilot's own
-- ingame_displays entry (false: the screen); else this seat's own display, or
-- the aircraft's usual one.
function S:ingame_display(unit_type)
    local c, picked = self:chosen(unit_type)
    if picked then return c.targets and c or nil end          -- nil: a screen-capture-only choice
    local own = self.o.ingame_user[unit_type or '']
    if own ~= nil then return type(own) == 'table' and own or nil end
    local usual = (self.o.ingame_displays or {})[unit_type or '']
    if c and c.targets and ((self.seat or 1) > 1 or type(usual) ~= 'table') then return c end
    return type(usual) == 'table' and usual or nil
end

-- Screen capture of a picked display: its viewport, unless the monitor setup
-- does not export it. Then the usual one, so that the stream still starts.
-- -> viewports (nil: the usual ones), the display not shown (nil: none)
function S:screen_viewport(unit_type)
    local c, picked = self:chosen(unit_type)
    if not picked then return nil end
    if M.region_for(self.o, unit_type, self.dirs, c.viewport) then return c.viewport end
    return nil, c
end

-- The display a viewport shows, as the tab names it.
function S:label_of(viewport, unit_type, seat)
    for _, c in ipairs(self:choices(unit_type, seat)) do
        if c.viewport[1] == viewport then return c.label end
    end
    return tostring(viewport)
end

-- ---------------------------------------------------------------- in-game capture
-- capture = 'ingame' and this aircraft is one it is set up for.
function S:ingame_type(unit_type)
    if self.o.capture ~= 'ingame' then return false end
    return self:ingame_display(unit_type) ~= nil
end

-- proc_start's reasons that are the capture's own, not ffmpeg's
local CAPTURE_WHY = { ['no picture from the in-game capture'] = true, ['could not start the picture writer'] = true }

function S:ingame_close()
    if self.rt_since then pcall(self.N.rt_close) end
    self.rt_since, self.rt_wait = nil, nil
end

-- Why ffmpeg did not start. With none in the usual places it was left to PATH,
-- where CreateProcess's error 2 or 3 means that it is not installed.
function S:start_failed(info, ffmpeg)
    if select(2, self:ffmpeg()) == 'PATH' and tostring(info):find('%([23]%)') then
        return 'ffmpeg did not start: it is not installed. Install it (winget install Gyan.FFmpeg),'
            .. ' then press STOP STREAM and START STREAM.'
    end
    return 'ffmpeg did not start (' .. tostring(info) .. '): check tgp_video.ffmpeg = ' .. tostring(ffmpeg)
end

function S:ingame_failed(why)
    self:ingame_close()
    self.rt_why = tostring(why)
    self.log('video: capture inside DCS is not working (' .. self.rt_why .. '); trying the screen instead')
end

-- Whether there is a screen the display could be captured from instead. A
-- picked display on no screen has none: the usual one's area would show
-- another display.
function S:screen_ready(now, unit_type)
    local d = self:display(now, unit_type)
    return d.region ~= nil and d.region_why == nil and d.not_shown == nil
end

-- The options for this try, with the capture it can use.
-- -> options | nil (still waiting for the first picture)
function S:ingame(now, unit_type, ro)
    if ro.capture ~= 'ingame' then return ro end
    local function screen()
        ro.capture = self.o.ingame_fallback or 'ddagrab'
        return ro
    end
    if not self:ingame_type(unit_type) or self.rt_why then return screen() end
    if not (self.N.rt_open and self.N.rt_status and self.N.rt_close) then
        self:ingame_failed('the installed armatak_sadl.dll is too old')
        return screen()
    end
    if not self.rt_since then
        local d = self:ingame_display(unit_type)
        local c = d.crop or {}
        local ok, done, why = pcall(self.N.rt_open, tostring(d.targets), tonumber(c[1]) or 0,
            tonumber(c[2]) or 0, tonumber(c[3]) or 1, tonumber(c[4]) or 1, tonumber(self.o.fps) or 25,
            tostring(d.under or ''))
        if not ok or not done then
            self:ingame_failed(ok and why or done)
            return screen()
        end
        self.rt_since = now
    end
    local ok, state, why, w, h = pcall(self.N.rt_status)
    if ok and state == 'ok' and w and w > 0 then
        self.rt_wait = nil
        ro.frame_w, ro.frame_h = w, h
        return ro
    end
    local broken = not ok or state == 'failed' or state == 'off'
    if broken or now - self.rt_since > (tonumber(self.o.ingame_wait_s) or 15) then
        -- With no screen to go to instead (the usual DCS Video Downlink setup)
        -- the wait goes on: the picture comes when the display is drawn, e.g.
        -- once the pilot powers it or leaves another view.
        if not broken and not self:screen_ready(now, unit_type) then
            if why ~= self.rt_wait then
                self.rt_wait = why
                self.log('video: still waiting for the display picture inside DCS (' .. tostring(why) .. ')')
            end
            return nil
        end
        self:ingame_failed(ok and why or state)
        return screen()
    end
    return nil
end

-- ingame_probe: watch for the renderer's names (from the menu on, before a
-- cockpit loads) and save the candidate pictures now and then while in the jet.
local PROBE_NAMES = { 'ccMFCD_Bake_SRC', 'mfd0', 'mfd1', 'mfd2',
    'LMDI_Bake', 'LMDI_Bake_SRC', 'RMDI_Bake', 'RMDI_Bake_SRC', 'AMPCD_Bake', 'AMPCD_Bake_SRC', 'HUD_Bake', 'HUD_Bake_SRC',
    'MFD_LCD_F16_LEFT', 'MFD_LCD_F16_LEFT_SRC', 'MFD_LCD_F16_RIGHT', 'MFD_LCD_F16_RIGHT_SRC',
    'TEDAC_LCD_AH64', 'TEDAC_LCD_AH64_SRC', 'MFD_LCD_AH64_RIGHT_CPG', 'MFD_LCD_AH64_RIGHT_CPG_SRC',
    'MFD_LCD_AH64_LEFT_CPG', 'MFD_LCD_AH64_LEFT_CPG_SRC', 'MFD_LCD_AH64_RIGHT_PLT', 'MFD_LCD_AH64_RIGHT_PLT_SRC',
    'MFD_LCD_AH64_LEFT_PLT', 'MFD_LCD_AH64_LEFT_PLT_SRC',
    'render_target_0', 'render_target_1', 'render_target_2', 'render_target_3', 'render_target_4', 'render_target_5' }

function S:ingame_probe(now, unit_type)
    if not self.o.ingame_probe or not self.o.enabled then return end
    if not self.rt_watching and self.N.rt_watch and now >= (self.next_watch or 0) then
        local ok, done = pcall(self.N.rt_watch)
        self.rt_watching = ok and done and true or nil
        self.next_watch = now + 5
    end
    local d = self.dirs or {}
    if not (self:supports(unit_type) and self.N.rt_probe and d.writedir) then self.next_probe = nil; return end
    local every = tonumber(self.o.ingame_probe_s) or 15
    self.next_probe = self.next_probe or now + every
    if now < self.next_probe then return end
    self.next_probe = now + every
    pcall(self.N.rt_probe, d.writedir .. 'Logs\\ArmaTAK-TGP-rt', table.concat(PROBE_NAMES, ','))
end

-- ---------------------------------------------------------------- KLV
-- The KLV button of the TGP tab keeps its choice in its own small file, which
-- comes before tgp_video.klv; the pilot's settings file is never rewritten.
function S:klv_file()
    local d = self.dirs or {}
    return d.klv_file or (d.writedir and (d.writedir .. 'Config\\ArmaTAK-TGP-klv.txt')) or nil
end

function S:klv_load()
    local d, path = self.dirs or {}, self:klv_file()
    if not path then return end
    local ok, src = pcall(d.klv_read or readFile, path)
    local word = ok and type(src) == 'string' and src:match('^%s*(%a+)')
    if word == 'on' or word == 'off' then self.o.klv = word == 'on' end
end

-- KLV ON / OFF in the TGP tab. A running stream restarts with or without it.
-- -> true [, note]
function S:set_klv(on)
    on = on and true or false
    local d, path = self.dirs or {}, self:klv_file()
    local saved = false
    if path then
        local ok, done = pcall(d.klv_write or writeFile, path, on and 'on\n' or 'off\n')
        saved = ok and done ~= false
    end
    if on ~= (self.o.klv and true or false) then
        self:stop('KLV ' .. (on and 'on' or 'off'))
        self.o.klv = on
        self.klv_why, self.klv_fail = nil, nil
        self:fresh(true)
        self.log('video: KLV ' .. (on and 'on' or 'off') .. ' from the TGP tab' .. (saved and '' or ' (not saved to disk)'))
    end
    if not saved then return true, 'it could not be saved: press it again after a DCS restart' end
    return true
end

local KLV_URL = 'only a udp:// or srt:// stream can carry it'
local KLV_DLL = 'the installed armatak_sadl.dll is too old, streaming without it'

-- Why a stream to `ro` goes without KLV, as far as that shows before it starts.
function S:klv_cannot(ro)
    if ro then
        local proto, _, port = M.parse_url(ro.url)
        if proto ~= 'srt' and (proto ~= 'udp' or not port) then return KLV_URL end
    end
    if not (self.N.klv_start and self.N.klv_set and self.N.klv_stop) then return KLV_DLL end
    return nil
end

-- The sensor and platform IDs of the KLV core identifier: made once by the DLL
-- and kept in their own file, one pair per install. nil with an older DLL.
function S:klv_core_id()
    local d = self.dirs or {}
    local path = d.klv_id_file or (d.writedir and (d.writedir .. 'Config\\ArmaTAK-TGP-klv-id.txt')) or nil
    local function bytes(hex) return (hex:gsub('%x%x', function(x) return string.char(tonumber(x, 16)) end)) end
    if path then
        local ok, src = pcall(d.klv_read or readFile, path)
        if ok and type(src) == 'string' then
            local a, b = src:match('^(%x+)%s+(%x+)')
            if a and #a == 32 and #b == 32 then return { sensor = bytes(a), platform = bytes(b) } end
        end
    end
    if not self.core_id then
        if not self.N.uuid then return nil end
        local okA, a = pcall(self.N.uuid)
        local okB, b = pcall(self.N.uuid)
        if not (okA and okB and type(a) == 'string' and type(b) == 'string' and #a == 16 and #b == 16) then return nil end
        self.core_id = { sensor = a, platform = b }
    end
    if path then
        local function hex(x) return (x:gsub('.', function(c) return string.format('%02x', c:byte()) end)) end
        local text = hex(self.core_id.sensor) .. '\n' .. hex(self.core_id.platform) .. '\n'
        local ok, done = pcall(d.klv_write or writeFile, path, text)
        if not ok or done == false then self.log('video: the KLV core identifier could not be saved') end
    end
    return self.core_id
end

-- With klv on, a relay in the DLL takes ffmpeg's output and adds the metadata.
-- A udp:// stream goes from the relay to its address. For srt:// (a video
-- lease) the relay hands it to a second ffmpeg on this PC, which publishes it.
-- -> the options to give ffmpeg (ro unchanged without a relay)
local KLV_EVERY_S = 0.2
local FOV_EVERY_S = 0.5   -- how often the pod page is read for its zoom
local FOV_LAST_ID = 12    -- a picked display's pod page is looked for in ids 0..this
local APACHE = 'AH-64D_BLK_II'
function S:klv_open(ro)
    self:klv_close()
    self.klv_fail = nil
    if not ro.klv then return ro end
    local proto, host, port, _, query = M.parse_url(ro.url)
    local srt = proto == 'srt'
    local cannot = self:klv_cannot(ro)
    if cannot then self.klv_fail = cannot; self:klv_note('klv: ' .. cannot); return ro end
    local ok, K = pcall(require, 'armatak_klv')
    if not ok then self.klv_fail = tostring(K); self:klv_note('klv: ' .. tostring(K)); return ro end
    local ttl = not srt and tonumber(query:match('ttl=(%d+)') or ro.ttl) or 1
    local iface = not srt and query:match('localaddr=([%d%.]+)') or ''
    local okS, id, localPort, outPort = pcall(self.N.klv_start, srt and '127.0.0.1' or host, srt and 0 or port,
                                              math.floor(ttl), iface)
    if not okS or not id then
        self.klv_fail = 'relay did not start (' .. tostring(okS and localPort or id) .. '), streaming without it'
        self:klv_note('klv: ' .. self.klv_fail)
        return ro
    end
    local security, why = K.security(ro.klv_security)
    if ro.klv_security and not security and why ~= 'map' then
        self.log('video: klv_security needs classification, classifying_country and object_countries; no marking is sent')
    end
    self.klv = { id = id, K = K, next = 0, forward = srt and M.forward_command(ro, outPort) or nil,
                 marking = ro.klv_security, core_id = self:klv_core_id() }
    self.log('video: KLV metadata on' .. (srt and ', through a second ffmpeg' or (', to ' .. host .. ':' .. port)))
    local r = {}
    for k, v in pairs(ro) do r[k] = v end
    r.url = 'udp://127.0.0.1:' .. tostring(localPort)
    return r
end

-- The second ffmpeg's own messages, beside the first one's log.
function S:klv_log_path()
    local p = self.o.log_path or ''
    if p == '' then return '' end
    local base = p:match('^(.*)%.log$')
    return (base or p) .. '-klv.log'
end

function S:klv_note(why)
    if why ~= self.klv_why then self.klv_why = why; self.log('video: ' .. why) end
end

function S:klv_close()
    if self.klv then pcall(self.N.klv_stop, self.klv.id) end
    self.klv = nil
end

-- a search for the pod page: the usual display's id first, then the others
local function fov_search(usual)
    local s = { i = 1, ids = { usual } }
    for id = 0, FOV_LAST_ID do if id ~= usual then s.ids[#s.ids + 1] = id end end
    return s
end

-- One read of the pod page -> hfov, vfov, or nil. The usual display's page has
-- a known indication id. A picked display's has none that is known: one id is
-- tried each read (F.fov gives nil for any other page), and one that gave an
-- angle is kept until it stops.
function S:page_fov(F, read, unit, usual)
    local c, s, id = self:chosen(unit), nil, usual
    if c and not c.def then
        s = self.fov_seek or fov_search(usual)
        self.fov_seek = s
        id = s.ids[s.i]
    end
    local h, v
    local ok, text = pcall(read, id)
    if ok then h, v = F.fov(unit, text) end
    if s then
        if h then s.found = true
        elseif s.found then s.found, s.i = false, 1     -- lost: from the usual one again
        else s.i = s.i % #s.ids + 1 end
    end
    return h, v
end

-- The pod's live field of view -> hfov, vfov in degrees, or nil when the zoom
-- cannot be read. dirs.indication(id) gives the cockpit page's text. Read at
-- most every FOV_EVERY_S: the page is long.
function S:live_fov()
    local read, now, unit = self.dirs and self.dirs.indication, self.now or 0, self.unit_type
    if not read then return nil end
    local c = self.fov_read
    if not c or c.unit ~= unit or now < c.at or now - c.at >= FOV_EVERY_S then
        c = { unit = unit, at = now }
        self.fov_read = c
        local ok, F = pcall(require, 'armatak_pod_fov')
        local id = ok and F.indication_id(unit)
        if unit == APACHE and self.dirs.apache then
            local okA, h, v = pcall(self.dirs.apache.fov, self.dirs.apache)
            if okA then c.h, c.v = h, v end
        elseif id then
            c.h, c.v = self:page_fov(F, read, unit, id)
        end
    end
    return c.h, c.v
end

-- Every frame: the Apache's view switch shows only while it is held.
function S:frame(now)
    if self.unit_type == APACHE and self.dirs and self.dirs.apache then self.dirs.apache:frame(now) end
end

function S:forget_view()
    self.fov_read, self.fov_seek = nil, nil
    if self.dirs and self.dirs.apache then self.dirs.apache:forget() end
end

-- The marking for this sample. With object_countries = 'map' it follows the
-- mission's theatre (dirs.theatre), so it is worked out each time.
function S:klv_security()
    local d, theatre, m = self.dirs or {}, nil, self.klv.marking
    local onMap = type(m) == 'table' and tostring(m.object_countries):lower() == 'map'
    if onMap and type(d.theatre) == 'function' then
        local ok, t = pcall(d.theatre)
        if ok and type(t) == 'string' then theatre = t end
    end
    local security, why = self.klv.K.security(self.klv.marking, theatre)
    if why == 'map' then
        self:klv_note('klv: no marking is sent: ' .. (theatre and ('no country list for the map ' .. theatre) or 'the map is not known yet'))
    end
    return security
end

-- Is it time for new metadata?
function S:klv_due(now) return self.id ~= nil and self.klv ~= nil and now >= self.klv.next end

-- The jet (pos, as for the PPLI) and its SPI, put into the stream. The look
-- point is sent only while a sensor_types source owns the SPI. utc: epoch
-- seconds of the sample (default: the DLL's clock). What is not known is left
-- out: pitch and roll (not read yet), and the field of view and target width
-- when the zoom cannot be read and the SPI does not say it (hfov, vfov in
-- degrees). The pod's angles are still given from a level jet.
function S:klv_update(now, pos, spi, utc)
    if not self.klv or not pos or not pos.lat then return end
    self.klv.next = now + KLV_EVERY_S
    local K = self.klv.K
    local us = utc and utc * 1000000 or (self.N.utc_us and self.N.utc_us()) or os.time() * 1000000
    local f = {
        time_us = math.floor(us + 0.5),
        mission_id = K.MISSION_ID, security = self:klv_security(), core_id = self.klv.core_id,
        platform = self.unit_type, sensor = self.unit_type == 'OH58D' and 'MMS' or 'TGP',
        coordinates = 'Geodetic WGS84',
        platform_heading = pos.heading_deg,
        sensor_lat = pos.lat, sensor_lon = pos.lon, sensor_alt = pos.alt_m,
    }
    -- the zoom is the picture's, wherever the pod looks
    f.hfov, f.vfov = self:live_fov()
    if self.o.klv_misp_time then
        f.time_us, f.leap_seconds = f.time_us + K.MISP_OFFSET_US, K.LEAP_SECONDS
    end
    if type(spi) == 'table' and spi.lat and spi.lon and (self.o.sensor_types or {})[spi.source or ''] then
        local az, el, rng = M.look(pos, spi)
        if pos.heading_deg then f.rel_azimuth, f.rel_roll = (az - pos.heading_deg) % 360, 0 end
        if pos.alt_m and spi.alt_m then f.rel_elevation, f.slant_range = el, rng end
        f.hfov, f.vfov = f.hfov or tonumber(spi.hfov), f.vfov or tonumber(spi.vfov)
        if f.hfov and f.slant_range then f.target_width = 2 * f.slant_range * math.tan(math.rad(f.hfov / 2)) end
        f.center_lat, f.center_lon, f.center_elevation = spi.lat, spi.lon, spi.alt_m
    end
    pcall(self.N.klv_set, self.klv.id, K.packet(f))
end

-- The stream's address for this player. Two crew in one aircraft must not share
-- one: the second seat's {unit} is '<unit>_s2' ('<unit>-2' could be the name
-- of another jet), and on the built-in LAN address it takes the next port.
-- -> options | nil, why
function S:resolve(unit_name, seat)
    seat = seat or self.seat or 1
    if seat > 1 and unit_name and unit_name ~= '' then unit_name = unit_name .. '_s' .. seat end
    local ro, why = M.resolve(self.o, { unit = unit_name })
    if ro and seat > 1 and ro.url == M.DEFAULTS.url then
        ro.url = ro.url:gsub(':(%d+)$', function(p) return ':' .. (tonumber(p) + seat - 1) end)
    end
    return ro, why
end

-- Can this aircraft stream at all (enabled, and a listed type)?
function S:supports(unit_type)
    if not self.o.enabled or not unit_type then return false end
    if self.o.capture ~= 'ingame' and (self.o.ingame_only or {})[unit_type] then return false end
    for _, t in ipairs(self.o.types or {}) do if t == unit_type then return true end end
    return false
end

function S:wanted(unit_type) return self.on and self:supports(unit_type) end

-- The pilot's START / STOP STREAM. Starting again clears an earlier failure
-- and tries every encoder; the choice holds until changed (missions included).
function S:set_on(on)
    on = on and true or false
    if on == self.on then return end
    self.on = on
    if on then
        self:fresh(true)
        self:leases_retry()
        self.log('video: stream on (pilot)')
    else
        self:stop('stream off (pilot)')
    end
end

-- The ffmpeg to run: the configured path, or the 'auto' search (cached).
function S:ffmpeg()
    local f = self.o.ffmpeg
    if f ~= 'auto' and f ~= nil and f ~= '' then return f, 'config' end
    if not self.ff then
        self.ff, self.ff_where = M.find_ffmpeg(self.dirs and self.dirs.fs)
        self.log('video: ffmpeg = ' .. tostring(self.ff) .. ' (' .. tostring(self.ff_where) .. ')')
    end
    return self.ff, self.ff_where
end

-- For the TGP tab: where things stand and what to do about it.
-- -> { enabled, on, streaming, supported, aircraft, encoder, url, why,
--      seconds, region, output, hidden, ffmpeg }
function S:status(now, unit_type, unit_name, seat)
    seat = seat or self.seat or 1
    local st = { enabled = self.o.enabled and true or false, on = self.on, streaming = self.id ~= nil,
                 aircraft = unit_type, supported = self:supports(unit_type), dead = self.dead,
                 encoder = self.id and self.encs[self.ei] or nil, why = self.last_why }
    -- Trying again after a stream that stopped at once (S:tick): waiting for
    -- the next try, or in a try that has not lasted probe_s yet. `why` says
    -- what happened.
    local settled = self.id and not (self.started and now and now - self.started < probe_s(self.o))
    st.retrying = (not self.dead and (self.fails or 0) > 0 and not settled) and true or nil
    -- Each try begins with no reason, for the stream it may become. While it
    -- still counts as trying again, the tab goes on saying why.
    if st.retrying and not st.why then st.why = self.retry_why end
    st.ffmpeg, st.ffmpeg_where = self:ffmpeg()
    if self.id and self.started and now then st.seconds = math.max(0, now - self.started) end
    local src = self:lease_source()
    if src then st.lease = src:status() end
    -- with a lease on the way there is no address yet
    local ro = (not src or self.o.mediamtx) and self:resolve(unit_name or self.unit_name, seat) or nil
    if ro then st.url = M.view_url(ro) end
    if st.url then st.url_shown = M.redact(st.url) end
    -- where the address comes from, for the TGP tab's address box
    if self.ui_address then
        st.address = { from = 'window', shown = st.url_shown, publish_login = self.ui_address.publish_user ~= nil,
                       viewer_login = self.ui_address.read_user ~= nil }
    elseif self.own_address then
        st.address = { from = 'settings', shown = st.url_shown }
    end
    local ingame = self:ingame_type(unit_type) and not self.rt_why
    local c, picked
    if st.supported then c, picked = self:chosen(unit_type, seat) end
    if c then
        local own = self:own_step(unit_type)
        st.display = { id = c.id, label = c.label, count = #self:choices(unit_type, seat) + (own and 1 or 0),
                       settings = (own and not picked) or nil }     -- on the "my settings" step
        if not ingame and fixedRegion(self.o, unit_type) then
            st.display.fixed, st.display.locked = true, self:display_locked(unit_type)
        elseif not picked then
            -- what the settings point to is not the usual display: say so instead of naming that
            if ingame then st.display.own = type(self.o.ingame_user[unit_type]) == 'table' or nil
            else st.display.own = ownViewport(self.o, unit_type) or nil end
        end
    end
    if seat > 1 or (M.SEAT_NAMES[unit_type or ''] and st.supported) then st.seat = M.seat_name(unit_type, seat) end
    st.klv = { on = self.o.klv and true or false }
    if st.klv.on then
        if self.id then st.klv.why = self.klv == nil and self.klv_fail or nil
        else st.klv.why = self:klv_cannot(ro) end
    end
    if ingame then
        st.ingame = true          -- no screen to report on
        st.ingame_wait = self.rt_since and self.rt_wait or nil
        return st
    end
    st.ingame_why = self:ingame_type(unit_type) and self.rt_why or nil
    -- with no screen area for it, there is nothing to set up either
    if unit_type and (self.o.ingame_only or {})[unit_type] then
        st.needs_ingame = self.o.capture ~= 'ingame' or nil
        return st
    end
    -- A screen to set up is only news for a jet that can stream, and before a
    -- slot only where the screen is what gets captured.
    if (unit_type and not st.supported) or (not unit_type and self.o.capture == 'ingame') then return st end
    local d = self:display(now, unit_type)
    st.region, st.region_why, st.output, st.hidden = d.region, d.region_why, d.output, d.hidden
    if st.display and d.region and not picked and not st.display.fixed and not st.display.own
        and c.viewport[1] ~= d.region.name then
        -- the usual display is on no screen: name the one streamed instead
        for _, x in ipairs(self:choices(unit_type, seat)) do
            if x.viewport[1] == d.region.name then st.display.label = x.label; break end
        end
    end
    if picked and d.shared and not d.not_shown and st.display and not st.display.fixed then
        st.display.shared = d.shared
    end
    if d.not_shown and st.display then
        -- the pick the monitor setup does not export, and what is streamed instead
        st.display.not_shown = d.not_shown.label
        st.display.streamed = self:label_of(d.region.name, unit_type, seat)
        st.display.in_dcs = d.not_shown.targets ~= nil or nil
    end
    return st
end

-- Where the display to capture is, for the TGP tab: the region from the
-- monitor setup and the screen it is on. Finding them reads two settings
-- files and walks every graphics adapter, and the tab asks once a second, so
-- the answer is kept for DISPLAY_KEEP_S (and dropped by S:fresh, so START
-- STREAM shows what is there now). The stream itself always looks afresh.
local DISPLAY_KEEP_S = 10
-- Another display whose viewport sits on the same screen area as region r (the
-- shortcut's TEDAC and right MFCD do): DCS draws only one of the two there.
-- -> its label | nil
function S:shares_area(unit_type, r)
    for _, c in ipairs(self:choices(unit_type)) do
        if c.viewport[1] ~= r.name then
            local q = M.region_for(self.o, unit_type, self.dirs, c.viewport)
            if q and q.x == r.x and q.y == r.y and q.w == r.w and q.h == r.h then return c.label end
        end
    end
end

function S:display(now, unit_type)
    local d = self.kept_display
    if d and now and d.type == unit_type and now >= d.at and now - d.at < DISPLAY_KEEP_S then return d end
    d = { type = unit_type, at = now }
    local viewports, not_shown = self:screen_viewport(unit_type)
    local r, rwhy = M.region_for(self.o, unit_type or 'default', self.dirs, viewports)
    if r then
        d.region, d.not_shown = r, not_shown
        if not fixedRegion(self.o, unit_type) then d.shared = self:shares_area(unit_type, r) end
        local capture = self.o.capture == 'ingame' and (self.o.ingame_fallback or 'ddagrab') or self.o.capture
        if capture == 'ddagrab' or capture == nil then
            local out = M.pick_output(self.dirs and self.dirs.outputs, r.x, r.y, r.w, r.h)
            if out then
                d.output = out
                -- the primary monitor is the one at the desktop's origin
                d.hidden = not (out.x == 0 and out.y == 0)
            else
                d.region_why = 'the MFCD is not inside one screen'
            end
        end
    else
        d.region_why = rwhy
    end
    self.kept_display = now and d or nil
    return d
end

-- ffmpeg is asked to quit, so it closes the encoder and the screen capture
-- itself; killing it in the middle of them could upset the graphics driver.
-- The DLL ends one that is still there after QUIT_MS. Nothing waits here: the
-- next stream starts once the old ffmpeg has gone (S:tick).
local QUIT_MS = 10000
-- -> the id, while ffmpeg is still to go; nil once it has been killed
function S:quit(id)
    local ok, asked = false, false
    if self.N.proc_quit then ok, asked = pcall(self.N.proc_quit, id, QUIT_MS) end
    if ok and asked then return id end
    pcall(self.N.proc_stop, id)
    return nil
end

function S:stop(reason)
    if self.id then
        self.closing = self:quit(self.id) or self.closing
        self.log('video: stopped (' .. tostring(reason) .. ')')
    end
    if self.fwd then self.closing_fwd = self:quit(self.fwd) or self.closing_fwd end
    self:klv_close()
    self:ingame_close()
    self.id, self.fwd, self.started = nil, nil, nil
    self.switch_at = nil       -- the next start is on the display picked anyway
    if self.lease then self.lease:abandon() end
end

-- Mission end: stop, and try again (every encoder) in the next mission.
function S:reset(reason)
    self:stop(reason)
    self.unit_type, self.unit_name, self.seat = nil, nil, nil
    self:forget_view()
    self:fresh(true)
    self:leases_retry()
end

function S:note(why)
    if why ~= self.last_why then self.last_why = why; self.log('video: ' .. why) end
end

-- Forget an earlier failure and its waits: the next tick tries at once. With
-- `encoders`, every encoder is tried again from the first.
function S:fresh(encoders)
    self.dead, self.next_try, self.last_why, self.fails = false, 0, nil, 0
    self.kept_display = nil
    self.rt_why = nil          -- try the in-game capture again
    if encoders then
        self.ei, self.proven = 1, false
        -- none was found: look again, it may be installed by now
        if self.ff_where == 'PATH' then self.ff, self.ff_where = nil, nil end
    end
end

-- unit_name: the player's DCS unit name, for {unit} in the stream address.
-- seat: 1 (or nil) the pilot's, 2 the other crew member's (M.crew).
function S:tick(now, unit_type, unit_name, seat)
    seat = seat or 1
    self.now = now
    for _, k in ipairs({ 'closing', 'closing_fwd' }) do
        if self[k] then
            local ok, alive, code = pcall(self.N.proc_alive, self[k])
            if not (ok and alive) then
                self[k] = nil
                if code == 1000 then self.log('video: ffmpeg did not quit when asked, so it was ended') end
            end
        end
    end
    if unit_type ~= self.unit_type or unit_name ~= self.unit_name or seat ~= (self.seat or 1) then
        if self.id or self.rt_since then self:stop('aircraft ' .. tostring(unit_type) .. ' ' .. tostring(unit_name)) end
        self.unit_type, self.unit_name, self.seat = unit_type, unit_name, seat
        self:forget_view()
        self:fresh()
    end
    self:ingame_probe(now, unit_type)
    if not self:wanted(unit_type) then
        if self.id or self.rt_since then self:stop('not wanted') elseif self.lease then self.lease:abandon() end
        return
    end
    -- DISPLAY was pressed: one change of stream, once the presses stop
    if self.switch_at then
        if now >= self.switch_at then
            self:stop('display changed')
            self:fresh()
        elseif not self.id then
            return
        end
    end
    if self.id then
        local ok, alive, code = pcall(self.N.proc_alive, self.id)
        alive = ok and alive
        local fok, falive, fcode = true, true, nil
        if self.fwd then fok, falive, fcode = pcall(self.N.proc_alive, self.fwd) end
        falive = fok and falive
        if alive and falive then return end
        local age = now - (self.started or now)
        local who, path = tostring(self.encs[self.ei]), self.o.log_path
        if not falive then who, code, path = 'KLV to the server', fcode, self:klv_log_path() end
        -- one has gone: the other goes too
        if alive then self.closing = self:quit(self.id) end
        if self.fwd and falive then self.closing_fwd = self:quit(self.fwd) end
        self.id, self.fwd, self.started = nil, nil, nil
        self:klv_close()
        -- The picture may have stopped coming (it ends ffmpeg's input): that is
        -- not the encoder's fault, nor the server's. Wait for it afresh.
        local lost = false
        if self.rt_since then
            local rok, rstate = pcall(self.N.rt_status)
            lost = not (rok and rstate == 'ok')
        end
        self:ingame_close()
        self.log(string.format('video: ffmpeg (%s) exited with %s after %.1f s; see %s',
            who, tostring(code), age, tostring(path)))
        local base = tonumber(self.o.restart_s) or 5
        if not (base >= 1) then base = 1 end    -- 0, below 0 or not a number: never start it tick after tick
        if lost then
            self.next_try = now + base
        elseif age >= probe_s(self.o) then
            -- It ran, so this encoder works: whatever stopped it came later.
            self.proven, self.fails = true, 0
            self.next_try = now + base
        elseif #self.encs > 1 and not self.proven and self.ei < #self.encs then
            self.ei = self.ei + 1               -- 'auto': the next encoder, at once
            self.next_try = now
        else
            -- It stopped at once and no other encoder is left to try. That is
            -- seldom the encoders: a stream server that is away or refuses the
            -- stream looks the same. So never give up: wait (restart_s, doubling
            -- to a minute) and try again, every encoder unless one has run. An
            -- encoder that ran and then stops at once three times in a row is
            -- no longer trusted, and the others get their turn again.
            local every = #self.encs > 1 and not self.proven
            if every then self.ei = 1 end
            self.fails = (self.fails or 0) + 1
            if self.fails >= 3 then self.proven = false end
            local wait = math.min(base * 2 ^ (self.fails - 1), math.max(60, base))
            self.next_try = now + wait
            self:note(string.format(every
                and 'no encoder kept running; trying them all again in %.0f s. If the stream server is away or refuses the stream, that is the cause: see %s'
                or 'the stream stopped as soon as it started; trying again in %.0f s. The stream server may be away or refusing the stream: see %s',
                wait, tostring(self.o.log_path)))
            self.retry_why = self.last_why      -- for S:status while the next try runs; set anew by every stop at once
        end
    end
    if self.dead or self.closing or self.closing_fwd or now < self.next_try then return end
    local okL, lwhy = self:lease_ready(now)
    if not okL then self:note('lease: ' .. tostring(lwhy)); return end
    local ro, rwhy = self:resolve(unit_name)
    if not ro then self.dead = true; self:note('off: ' .. tostring(rwhy)); return end
    ro.ffmpeg = self:ffmpeg()
    ro.keys = self.N.proc_quit ~= nil
    ro = self:ingame(now, unit_type, ro)
    if not ro then return end
    local not_shown
    if ro.capture ~= 'ingame' then ro.picked_viewport, not_shown = self:screen_viewport(unit_type) end
    ro = self:klv_open(ro)
    local cmd, why = M.command(ro, unit_type, self.encs[self.ei], self.dirs)
    if not cmd then self.dead = true; self:klv_close(); self:note('off for ' .. tostring(unit_type) .. ': ' .. tostring(why)); return end
    -- KLV over SRT: the second ffmpeg first, so that it is listening
    local forward = self.klv and self.klv.forward
    if forward then
        local fid, finfo = self.N.proc_start(forward, self:klv_log_path(), self.o.priority or 'normal', ro.keys)
        if not fid then
            self.dead = true
            self:klv_close()
            self:note(self:start_failed(finfo, ro.ffmpeg))
            return
        end
        self.fwd = fid
        self.log('video: KLV to the server (pid ' .. tostring(finfo) .. '): ' .. M.redact(forward))
    end
    local feed = ro.capture == 'ingame'
    local id, info = self.N.proc_start(cmd, self.o.log_path or '', self.o.priority or 'normal',
        feed and 'frames' or ro.keys, feed and (tonumber(ro.fps) or 25) or nil)
    if not id and feed and CAPTURE_WHY[info] then
        -- the picture stopped between the two calls: the screen instead
        if self.fwd then self.closing_fwd, self.fwd = self:quit(self.fwd), nil end
        self:klv_close()
        self:ingame_failed(info)
        return
    end
    if not id then
        self.dead = true
        if self.fwd then self.closing_fwd, self.fwd = self:quit(self.fwd), nil end
        self:klv_close()
        self:note(self:start_failed(info, ro.ffmpeg))
        return
    end
    self.id, self.started = id, now
    self.last_why = nil
    self.log('video: streaming ' .. tostring(unit_type) .. ' (pid ' .. tostring(info) .. '): ' .. M.redact(cmd))
    if not_shown then
        self.log('video: the monitor setup does not export ' .. not_shown.viewport[1] .. ' (' .. not_shown.label
            .. ', picked), so the usual display is streamed')
    end
end

-- The ffmpeg command as it may be logged: without the publish password
-- (SRT streamid=publish:path:user:pass, user:pass@host, or ?pass= and the like
-- in any URL). src\redact.h does the same to what ffmpeg itself prints.
local SECRET_KEYS = { pass = true, passphrase = true, password = true, pwd = true, token = true }
function M.redact(cmd)
    cmd = tostring(cmd)
    cmd = cmd:gsub('(streamid=publish:[^:%s"&]*:[^:%s"&]*:)[^%s"&]+', '%1***')
    cmd = cmd:gsub('(%a[%w+.-]*://[^/%s"@:?#]*:)[^/%s"?#]+@', '%1***@')
    cmd = cmd:gsub('([?&](%a+)=)([^%s"&]+)', function(head, key)
        if SECRET_KEYS[key:lower()] then return head .. '***' end
    end)
    return cmd
end

-- Takes the passwords out of a log that is already on the disk: one written
-- before ffmpeg's output was filtered holds them in full.
function M.scrub(path)
    if type(path) ~= 'string' or path == '' then return false end
    local f = io.open(path, 'rb')
    if not f then return false end
    local text = f:read('*a')
    f:close()
    local clean = M.redact(text or '')
    if clean == (text or '') then return false end
    f = io.open(path, 'wb')
    if not f then return false end
    f:write(clean)
    f:close()
    return true
end

-- Extra CoT detail for the jet's PPLI. spi: the gateway's SPI snapshot (any
-- source; the sensor is drawn only while a sensor_types source owns it).
function S:detail(pos, spi)
    if not self.id or not pos then return '' end
    local ro, rwhy = self:resolve(self.unit_name)
    if not ro then self:note('not advertised: ' .. tostring(rwhy)); return '' end
    local url, why = M.view_url(ro)
    if not url then self:note('not advertised: ' .. tostring(why)); return '' end
    local uid = 'DCS-' .. tostring(pos.unit or 'UNKNOWN'):gsub('[^%w%-_%.]', '_')
        .. ((pos.seat or 1) > 1 and ('.s' .. pos.seat) or '') .. '.TGP'
    local sn = self.o.sensor_name
    sn = type(sn) == 'table' and (sn[self.unit_type or ''] or sn.default) or sn or 'TGP'
    local alias = self.o.alias or (tostring(pos.callsign or pos.unit or 'DCS') .. ((pos.seat or 1) > 1 and (' ' .. tostring(pos.seat_name or pos.seat)) or '')
        .. ' ' .. tostring(sn))
    local x = M.video_detail(url, uid, alias)
    if self.o.sensor and type(spi) == 'table' and spi.lat and spi.lon
        and (self.o.sensor_types or {})[spi.source or ''] then
        local h, vf = self:live_fov()
        x = x .. M.sensor_detail(pos, spi, h or self.o.sensor_fov, vf)
    end
    return x
end

return M
