-- DCS Data Gateway settings  (Saved Games\DCS\Config\ArmaTAK-SADL.lua)
-- Delete a line to use its default.

enabled = true

-- Where ArmaTAK sends 9-lines (its "Gateway address" / "Gateway port").
listen_host = '127.0.0.1'   -- '0.0.0.0' to accept from another PC
listen_port = 17200

-- Where cas_status / cas_response replies go. reply_host = nil answers the
-- address the 9-line came from.
-- reply_host = '127.0.0.1'
reply_port = 17201

-- Inject 9-lines that name no aircraft (ArmaTAK "broadcast")?
accept_broadcast = false

-- Only inject when recipient.dcs_unit is this client's own unit name.
match_unit = true

-- Drop a 9-line that took longer than this many seconds to reach the jet
-- (queued in the gateway, or on the way from the hub). 0: never.
max_age_s = 120

-- received_ms is stamped by the sender's PC, whose clock may differ from this
-- one. Only a 9-line this many seconds behind is dropped as old. 0: never.
max_skew_s = 3600

-- The jet's WILCO/CANTCO goes to the newest unanswered tasking; older ones
-- wait their turn. After pending_timeout_s with no answer the sender gets a
-- cas_status "expired" (0: never). At most pending_max are kept.
pending_timeout_s = 600
pending_max = 8

-- Tell WILCO from CANTCO by hooking the SADL's handler. If false, any answer
-- is reported as ACKNOWLEDGED.
wilco_hook = true

-- Fixed JTAC track number (5 octal digits). Default: derived from the sender.
-- sender_tn = '00077'

-- Where the Arma terrain sits on the DCS theatre. ArmaTAK sends positions in
-- its own projection of the Arma terrain; unless the Arma and DCS maps line up,
-- set the placement. It is applied both ways. Not needed with a gateway hub (set
-- it on the hub). The mission's SRS_A3_Map.hpp, copied beside this file:
-- placement = 'SRS_A3_Map.hpp'
-- or the same values:
-- placement = { world = 'salkhad', mode = 0, shift = { 0.0, 0.0 } }
-- A hand-written function instead (wins over placement):
-- function map_coord(lat, lon, world)   -- world: Arma worldName when ArmaTAK sends it
--     return lat + 0.0, lon + 0.0
-- end
-- 9-lines from the datalink inputs (ATAK CoT, add-ons): 'wgs84' when the
-- tablet's map is the DCS theatre, 'arma' when it runs on ArmaTAK's map (then
-- the placement is applied to them too, and the jet's PPLI and SPI are sent
-- back in the Arma frame).
link_coord_frame = 'wgs84'

-- Convert altitudes between DCS's MSL and CoT's HAE with the bundled EGM96 geoid
-- table (a 9-line's elevation, the jet's CoT PPLI/SPI, the JTAC's EPLRS altitude).
geoid_correct = true

-- A 9-line from Arma gets the DCS ground height at the mapped point. 'sender'
-- keeps the sender's own height in the 9-line's ELEV text (the target point
-- still uses DCS's).
line4_elevation = 'dcs'

-- ---------------------------------------------------------------- composer
-- Messages composed in DCS by another player (Combined Arms JTAC, tactical
-- commander) arrive as hidden chat lines. Turn that off with chat_link = false.
chat_link = true
-- Accept composer messages only from players on this jet's side, and when
-- chat_allow lists names, only from those players.
chat_same_side = true
chat_allow = {}             -- e.g. { 'Warrior', 'JTAC Bob' }
accept_text = true          -- J28.2 free text
accept_points = true        -- J3.5 / J12.6 points (experimental)
point_refresh = 10          -- re-send active points every N seconds (0: once)

-- Experimental J3.5 / J12.6 field values while their meaning is checked on the
-- TAD. Columns: J3.5,<src>,<track>,0,<d1>,<lat>,<lon>,<d4>,<d5>,<i2>,<i0>,<i1>,0
-- and J12.6,<src>,<a>,<b>,<c>,<lat>,<lon>,,<alt>,<d>.
-- j35 = { d1 = 0, d4 = 0, d5 = 0, i0 = 0, i1 = 0, i2 = 0 }
-- j126 = { a = 0, b = 0, c = 0, d = 0 }

-- ---------------------------------------------------------------- datalink inputs
-- 9-lines straight from an ATAK CAS plugin on the network, no ArmaTAK needed.
-- Each one goes into this client's own jet.
--   cot      ATAK-MIL CoT 9-line (TAK protocol or XML) on the SA multicast
-- Add-ons (see `addons` below) add their own modes to input_modes /
-- output_modes and their own *_input / *_output settings.
input_modes = { cot = true }
cot_input = { group = '239.2.3.1', port = 6969, iface = '' }   -- iface '' = every interface
-- A CoT 9-line goes in when its <marti><dest> names this jet (uid DCS-<unit>
-- or its callsign). One sent to everyone: 'single_player' (in single player
-- only), 'always' or 'never'. One for another aircraft never goes in.
cot_unaddressed = 'single_player'

-- Who may send to each input, by source address. Keys: gateway (listen_port),
-- cot, cot_udp, or an add-on input. 'x.y.z.' matches a prefix. Empty: anyone.
-- input_allow = { gateway = { '127.0.0.1' }, cot = { '192.168.1.' } }
input_allow = {}
-- If WinTAK holds 6969 exclusively (log: "bind failed (10013)"), close it or
-- add an ATAK UDP output to this PC and listen for it here as well:
-- cot_udp_input = { host = '0.0.0.0', port = 4349 }
-- A 9-line from an add-on input waits hold_s seconds and is dropped if a CoT
-- 9-line for a target within match_m arrives (CoT wins).
link = { hold_s = 2, match_m = 150, match_s = 600, repeat_s = 30 }

-- ---------------------------------------------------------------- datalink outputs
-- The player's own jet (PPLI) and SPI, sent once per `interval` seconds.
--   cot      CoT XML to the ATAK SA multicast (ATAK / WinTAK / TAK Server)
output_modes = { cot = true }
cot_output = { host = '239.2.3.1', port = 6969, ttl = 1, iface = '', interval = 1, stale_s = 10 }
               -- callsign = 'HOG 11' (default: the mission callsign, e.g. 'Hog 1-1')
               -- type = 'a-f-A-M-F-F' (the jet's CoT type; default: from the aircraft you fly)

-- ---------------------------------------------------------------- JTAC on the TAD (EPLRS)
-- ATAK/WinTAK self-SA from the CoT inputs becomes a friendly ground PPLI
-- (K05.01, what DCS's own EPLRS vehicles send).
--   mode     'inject' (into this client's jet), 'proxy' (server: spawn an EPLRS
--            vehicle at each JTAC, every jet sees it; needs dostring_in), 'both', 'off'
--   source   'atak' (TAK clients only) or 'friendly_ground' (every a-f-G CoT event)
eplrs = { mode = 'inject', source = 'atak', interval = 5, stale_s = 120 }
--   roles = { 'Forward Observer' }, callsigns = { 'JTAC1' }, tns = { JTAC1 = '7701' }
-- eplrs_proxy = { unit_type = 'Hummer', country = 'USA', move_m = 50, min_respawn_s = 10 }
-- sadl_tap = true   -- diagnostics: log what reaches the jet's SADL (first 5 per type)

-- Optional add-on modules (installed into Mods\tech\ArmaTAK-SADL\lua). One
-- that is not installed is skipped; see docs\addons.md.
-- addons = { 'armatak_links_addon' }

-- ---------------------------------------------------------------- gateway hub (WAN)
-- On a server that runs the gateway hub, the server sends this client its
-- pairing in a hidden chat line when you take a slot: nothing to set here.
-- Pair by hand only for testing (url, pin and code from the hub's log).
-- direct_off: while linked to the hub, close the direct CoT inputs and stop
-- the multicast outputs, so WinTAK on this PC keeps port 6969.
hub = { enabled = true, direct_off = true }
-- hub = { enabled = true, url = 'wss://hub.example.org:17300/sadl', pin = '...', code = '...' }

-- The composer window (Scripts\Hooks\armatak_dl_composer_hook.lua).
composer = {
    enabled = true,
    hotkey = 'Ctrl+Shift+D',   -- toggles the window
    -- callsign = 'WARRIOR 21', -- default FROM (default: your player name)
    -- window_x = 120, window_y = 120,
    -- welcome = false,        -- no "ready" message on your first flight
    subscribe_s = 120,         -- ask the jets for their SPIs this often
    spi_stale_s = 60,          -- forget an SPI after this long without news
}

-- JTAC client support on the pilot's side: send this jet's SPI to the JTACs
-- that are watching it (over the hidden chat lines).
spi_to_composers = true
spi_chat_min_s = 5
subscribe_ttl = 300
allow_j12_overrides = true  -- the composer's J12.0 LAB field

-- On the server: load the F10 mark relay into the mission so JTACs can pick
-- targets from F10 marks. Needs net.dostring_in in Config\autoexec.cfg (see
-- README), or add armatak_jtac_marks.lua to the mission with DO SCRIPT FILE.
mark_relay = true

-- F/A-18C and F-16C (experimental): a 9-line for a jet without a SADL becomes a
-- stationary Link 16 J3.2 track at the target on the SA / HSD page.
l16_marker = true
l16_refresh_s = 10          -- re-send so the jet does not age the track out
l16_life_s = 900            -- drop the marker after this long
l16_tn_base = 7000          -- track numbers 7000..7019
l16_max_age_s = 40         -- refuse a marker when the jet sent no PPLI for this long
idm_fresh_s = 10            -- on a unit change keep an Apache IDM built less than this long ago

-- Tell a CoT 9-line's sender the pilot's WILCO/CANTCO as a GeoChat from the jet.
cot_reply = true

-- ---------------------------------------------------------------- TGP video to ATAK
-- Streams the targeting pod picture (the right MFCD / TEDAC; in the OH-58D the
-- mast mounted sight on the right MFD) with ffmpeg, and puts the stream on the
-- jet's CoT PPLI: in ATAK tap the jet (or open the Video tool) to watch it.
-- Nothing to set for the usual case. Full gateway: start DCS with the
-- "DCS - TGP stream" desktop shortcut. DCS Video Downlink: start DCS as usual
-- (OH-58D: with the shortcut). Then in the cockpit Ctrl+Shift+D > TGP VIDEO >
-- START STREAM. See docs\tgp-video.md.
-- tgp_video = {
--     enabled = true,                           -- false: no TGP streaming
--     autostart = false,                        -- true: stream on every spawn, no button
--     ffmpeg = 'auto',                          -- or 'C:\\ffmpeg\\bin\\ffmpeg.exe'
--     url = 'udp://239.255.17.40:17400',        -- MPEG-TS multicast on the LAN (one port per jet)
--     klv = false,                              -- true: KLV metadata (look point) in the stream
--     -- capture = 'ingame',                    -- 'ingame': copied from the display inside DCS, no hidden screen
--                                               -- (DCS Video Downlink's default). 'ddagrab': from the screen
--                                               -- (the full gateway's default). See docs\tgp-video.md.
--     klv_misp_time = false,                    -- true: MISP time in the KLV, not UTC
--     klv_security = { classification = 'UNCLASSIFIED', classifying_country = 'NATO', object_countries = 'map' },
--     -- or publish to MediaMTX / a CloudTAK video lease (SRT out, RTSP for viewers):
--     -- mediamtx = { host = 'map.example.com', path = '<lease path>' },
--     -- or let the gateway get a 24 h CloudTAK lease itself on START STREAM, with your own
--     -- CloudTAK API token (CloudTAK > Settings > API Tokens). On a server whose gateway hub
--     -- hands out leases nothing is needed here: the hub's lease is used.
--     -- cloudtak = { url = 'https://map.example.com', token = 'etl....' },
--     -- url = 'udp://192.168.1.50:17400',      -- or straight to one EUD
--     -- url = 'rtsp://127.0.0.1:8554/hog11', advertise_url = 'rtsp://192.168.1.10:8554/hog11',  -- via MediaMTX
--     fps = 25, height = 480, bitrate_k = 1500,
--     encoder = 'auto',                         -- NVIDIA / AMD / Intel hardware, else x264
--     region = 'auto',                          -- or { x = 1960, y = 840, w = 600, h = 600 }
-- }
