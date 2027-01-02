# DCS Data Gateway

Puts CAS 9-lines from ArmaTAK straight into the A-10C II's SADL, with no radio
check-in: the 9-line text appears on the MSG page, the target appears on the TAD
as a mission assignment with WILCO/CANTCO, and the pilot's answer goes back to
the sender.

Tested 2026-12-08 on DCS 2.9.30 (standalone), single player: 9-lines from
`tests\fake_bridge.py` delivered over UDP, shown on MSG and TAD, WILCO and CANTCO
both reported back correctly.

## Download, install, report a problem

- **Get the build** from the [Releases page](../../releases). The notes give
  the install steps, what is new and a "Not tested yet" list. Builds marked
  as prereleases have not been flown much.
- **Install with the setup file.** Download `DCS-Data-Gateway-Pilot-Setup.cmd`
  from the release page and double-click it. It gets the newest release, checks
  its signature, installs it, and later updates or removes it. Windows may warn
  that the file is from the internet.
- **Install by hand.** Close DCS. Right-click the downloaded gateway zip, choose
  Properties, tick **Unblock**, then unzip it and run
  `powershell -ExecutionPolicy Bypass -File install.ps1` in that folder. Your
  settings are kept. Unless the notes say otherwise, pilots, the DCS server
  and hub, and JTACs in Arma all update from the same release.
- **Report a problem.** Open an [issue](../../issues) with the gateway
  version, your DCS version and aircraft, what you did and what happened.
  Issues are public: `Saved Games\DCS\Logs\ArmaTAK-SADL.log` helps, but take
  server addresses, stream addresses and names out of it first.

## How it works

- `Scripts\Hooks\armatak_sadl_hook.lua` (GameGUI hook) loads
  `Mods\tech\ArmaTAK-SADL\bin\armatak_sadl.dll` with `require`.
- The DLL listens on UDP (default `127.0.0.1:17200`, ArmaTAK's "Gateway
  port"). The hook drains the queue each frame, so DCS is only touched on the
  simulation thread.
- The SADL is cockpit device 32. The DLL finds it through CockpitBase's cockpit
  context and checks its class via RTTI (the A-10C II uses a subclass of
  `cockpit::A10C::avSADL`).
- Each `cas_request` becomes two messages in DCS's internal datalink text format,
  passed to the exported `avSADL::parseIncomingMsg`:
  - `J28.2` free text: the 9-line, in the layout of DCS's own `pack9Liner`
  - `J12.0` mission assignment: TAD symbol and WILCO/CANTCO
- WILCO/CANTCO: the exported `avSADL::processWilcoCantco(bool)` is hooked
  (patch-and-replay). With `wilco_hook = false` the answer is detected by
  polling and reported as `ACKNOWLEDGED`.

These "J-series" labels are DCS's internal comma-separated text, not
MIL-STD-6016 bit-packed messages.

## Wire format

In: ArmaTAK's `cas_request` JSON (see `docs/dcs-gateway.md` in ArmaTAK).
`recipient.dcs_unit` must match the player's unit name on that client
(`match_unit`); broadcasts are ignored unless `accept_broadcast = true`.
A request that took longer than `max_age_s` (120) to reach the jet, timed
from its arrival at the gateway (or from the hub, on the hub's clock), is
rejected as stale. `received_ms` (epoch ms) comes from the sender's clock, so
it only rejects a request more than `max_skew_s` (3600) behind; the difference
is logged once per sender. Datagrams that arrived while no mission ran are
dropped at simulation start. The same 9-line (`id` and content) again within
30 s is not injected twice; each sender still gets the status and the answer. Numbers that are not finite are ignored, and elevation and
distance are clamped to -1500-30000 ft and 0-999 NM.

`coord_frame` says how to read the target lat/lon: absent, `"arma"` or
`"arma:<worldName>"` is ArmaTAK's projection of an Arma terrain and is moved
onto the theatre by the [map placement](#map-placement); `"wgs84"` (or
`"dcs"`) is real lat/lon on the DCS theatre and is used as is (a `dl_message`
without a `coord_frame` is also taken as the theatre's); anything else is rejected. 9-lines from
the datalink inputs get `link_coord_frame` (default `'wgs84'`; set `'arma'`
when the tablet runs on ArmaTAK's map). `nineline.distance_m`, when present,
is line 3 in metres and wins over `distance`.

**Altitudes (HAE vs MSL).** DCS and the datalinks work in height above mean
sea level (MSL, the geoid); CoT/ATAK work in height above the WGS84 ellipsoid
(HAE). The gateway converts with a bundled EGM96 table (`armatak_geoid_data.lua`,
1 degree grid, mean error about 0.25 m).

| Field | Datum |
|---|---|
| `nineline.hae` (every frame) | metres HAE (MSL if `nineline.alt_ref` is `"msl"`, as for composer 9-lines); converted to MSL with the geoid at the sender's position |
| `nineline.hae`, `arma` frame | ArmaTAK sends HAE too; the target height is still the DCS terrain, see below |
| `dl_message` `elev_ft`, `alt_m` | feet or metres MSL |
| target point sent to the jet (J12.0, J3.x, IDM) | MSL |
| `cas_status` `elevation_ft` | feet MSL, the height sent to the jet |
| `spi` `alt_m` | metres MSL |
| CoT `hae` sent out (PPLI, SPI) | metres HAE |

For an `arma` frame the target height is the DCS terrain at the mapped point, in
both the target point and the 9-line's ELEV. With `line4_elevation = 'sender'`
the ELEV text keeps the sender's figure. `cas_status` `delivered` says which
was used in `elevation_source`: `dcs_terrain`, `sender_msl` (converted from a
`wgs84` sender) or `sender` (the DCS terrain could not be read). Turn the geoid
conversion off with `geoid_correct = false`; the table is regenerated with
`tools/gen_geoid.py`.

Out (UDP to the sender's host, port `reply_port`, default 17201):

```json
{"type":"cas_status","version":1,"id":"<9-line id>","dcs_unit":"Hog 1-1","status":"delivered","sender_tn":"07253","own_tn":"0101"}
{"type":"cas_status","version":1,"id":"<9-line id>","dcs_unit":"Hog 1-1","status":"rejected","reason":"no SADL: ..."}
{"type":"cas_response","version":1,"id":"<9-line id>","dcs_unit":"Hog 1-1","response":"WILCO","seconds":7.6}
```

`response` is `WILCO`, `CANTCO`, or `ACKNOWLEDGED` (hook off).

## Build, test, install

```
build.cmd                         # needs VS Build Tools (C++)
copy "D:\DCS World\bin\lua.dll" out\
out\lua_host.exe tests\test_format.lua .      # formatter + JSON (DCS's lua.dll)
out\lua_host.exe tests\test_hook_logic.lua .  # hook logic, mocked DCS
out\lua_host.exe tests\test_native.lua .      # the real DLL: UDP, safe failures
out\lua_host.exe tests\test_composer.lua .    # composer: coordinates, messages, chat envelopes
out\lua_host.exe tests\test_cot_out.lua .     # CoT output: the jet's PPLI and SPI XML, over multicast loopback
out\lua_host.exe tests\test_geoid.lua .       # EGM96 height conversion
out\lua_host.exe tests\test_spi.lua .         # SPI reader: conversion, sources, start/move/stop
out\lua_host.exe tests\test_idm.lua .         # AH-64D IDM: captured formats, 9-line texts, TG slots, mission IDs
out\lua_host.exe tests\test_l16.lua .         # Link 16 marker: J3.2 text, refresh/expiry, DLL fails cleanly
out\lua_host.exe tests\test_airframes.lua .   # CoT type and airframe name per aircraft
out\lua_host.exe tests\test_placement.lua .   # map placement, and the round trip through the hook
out\lua_host.exe tests\test_two_clients.lua . # JTAC client -> pilot client over mocked MP chat
out\lua_host.exe tests\test_wire.lua .        # the messages ArmaTAK sends and reads (docs\WIRE.md)
out\lua_host.exe tests\test_link_in.lua .     # CoT input: TAK protocol decoder, 9-line translator, add-on hold queue, listeners (real DLL)
out\lua_host.exe tests\test_eplrs.lua .       # JTAC PPLI: K05.01, self-SA filter, proxy spawner, hook (real DLL decoder)
out\lua_host.exe tests\test_hub_link.lua .    # hub link state machine: pairing, hello, ping, backoff
out\lua_host.exe tests\test_hub_server.lua .  # DCS server hook: to a hub here, or on another machine over TLS
out\lua_host.exe tests\test_hub_server_socket.lua . "D:\DCS World"   # the same hook's plain link over real sockets (DCS's own LuaSocket): no call waits
out\lua_host.exe tests\test_hub_mode.lua .    # gateway hook in hub mode (mocked DCS and ws transport)
out\lua_host.exe tests\test_tgp_video.lua .   # TGP video: ffmpeg command, monitor setup, CoT <__video>/<sensor>, START/STOP, ffmpeg search
out\lua_host.exe tests\test_klv.lua .         # pod video KLV: the ST 0601 packet, the relay's use
out\lua_host.exe tests\test_pod_fov.lua .     # the pod's zoom, read from the pod page
out\test_klv_relay.exe                          # pod video KLV: adding it to the MPEG-TS stream
out\test_redact.exe                             # stream passwords never reach ffmpeg's log
out\lua_host.exe tests\test_tgp_lease.lua .   # TGP video: CloudTAK lease by own token (curl) and from the hub, kept/renewed, TGP tab
out\lua_host.exe tests\test_manual.lua .      # user manual: Markdown to text pages, MANUAL tab
out\lua_host.exe tests\test_help.lua .        # HELP tab: texts, daily check, the two buttons
powershell -ExecutionPolicy Bypass -File tests\test_gateway_tools.ps1 -Window   # bug reports (privacy), update, undo, go back
out\lua_host.exe tests\test_video_hook.lua .  # the video-only edition (DCS Video Downlink): streams, and nothing else
out\lua_host.exe tests\test_tak_stream.lua . # Video Downlink's TAK Server settings and what is sent to it
python tests\test_tak_stream.py              # the video DLL's TLS stream against a stand-in TAK Server (needs openssl)
python tests\test_no_private_details.py      # no real server, address or certificate in the repo
out\lua_host.exe tests\test_source.lua .      # the Lua source: no top-level local declared twice in a file
powershell -ExecutionPolicy Bypass -File tests\test_launcher.ps1   # TGP launcher: options.lua edit and restore
python -m unittest hub\test_hub.py           # gateway hub (needs openssl on PATH for the test cert)
python -m unittest hub\test_integration.py    # hub with the real server-hook Lua (needs lua5.1, lua-socket, openssl)
python hub\live_ws_check.py                   # the DLL's WebSocket against a hub on this PC (after build.cmd)
python tests\test_omm_repo.py                 # Open Mod Manager packaging (pip install xxhash)
powershell -ExecutionPolicy Bypass -File tests\test_hub_setup.ps1        # hub setup tool (temp folders; needs Python 3.11+, openssl)
python -m unittest hub\test_tak_server.py    # the hub's TAK Server link, against a stand-in server (needs openssl)
python -m unittest tests\suite\test_run_suite.py   # the one-command suite (tests\suite\README.md): how it runs the tests above
powershell -ExecutionPolicy Bypass -File tests\test_install_release.ps1   # release signature check
powershell -ExecutionPolicy Bypass -File tests\test_install_server.ps1    # install.ps1 -ServerOnly
powershell -ExecutionPolicy Bypass -File tests\test_pilot_setup.ps1       # the pilots' setup file
powershell -ExecutionPolicy Bypass -File tests\test_setup.ps1   # the pilot's Open Mod Manager setup file (temp folders only)
powershell -File install.ps1      # into %USERPROFILE%\Saved Games\DCS
```

In game: start an A-10C II mission, then
`python tests\fake_bridge.py --unit "<player unit name>" --expect-response`.
The unit name is logged in `Saved Games\DCS\Logs\ArmaTAK-SADL.log` at mission
start.

Settings: `Saved Games\DCS\Config\ArmaTAK-SADL.lua` (see
`lua\ArmaTAK-SADL.example.lua`).

## Multiplayer over the internet (gateway hub)

On a multiplayer server, run the gateway hub (`hub/sadl_hub.py`) next to the DCS
server or on another machine. Pilots' clients dial out to it over TLS and are paired with their slot
automatically; ATAK/WinTAK, ArmaTAK and other JTAC tools connect to the hub
instead of to each pilot's PC. Set-up, routing rules and the wire protocol:
[docs/hub.md](docs/hub.md). Without a hub everything works as before.

## TGP video to ATAK

The jet's targeting pod picture can be streamed so a JTAC watches it in ATAK
(ROVER-style): the gateway runs ffmpeg on the exported right MFCD and puts the
stream on the jet's CoT PPLI. One click: start DCS with the **DCS - TGP
stream** desktop shortcut (from `install.ps1`; it hides the MFCD on a virtual
screen and puts DCS's settings back afterwards), then in the cockpit
Ctrl+Shift+D > **TGP VIDEO** > **START STREAM**. Details in
[docs/tgp-video.md](docs/tgp-video.md).

## User manual in DCS

Ctrl+Shift+D > **MANUAL** shows the user manual as text inside DCS: pick a
chapter, or page with < and >. **OPEN PDF WITH PICTURES** opens the full
version in the PDF reader, outside DCS. Both files are installed with the mod,
so they work offline.

`docs/user-manual.md` and `docs/user-manual.pdf` are exports of the manual
document (Markdown and PDF). Don't edit them here: change the document, export
both again, and remove the author from the Markdown's date line. Keep both in
the release zip, because `install.ps1` copies them.

## Bug reports and updates

Ctrl+Shift+D > **HELP**, or **DCS Data Gateway help** in the Windows Start menu,
opens a window outside DCS (`launcher\Gateway-Tools.ps1`). Downloads and reports
live in the public repository
[armatak-dcs-gateway](https://github.com/CSQN-Mod-Team/armatak-dcs-gateway); the
address is `$PublicRepo` in `launcher\Gateway-Lib.ps1`. There is no GitHub key in
the gateway.

**Report a bug** saves a zip in `Saved Games\DCS\ArmaTAK-Gateway\bugreports`:
the report, the gateway, ffmpeg and launcher logs, the gateway's lines of the DCS
log, the last DCS crash, and, unless you switch them off, the settings and a
picture of DCS. Passwords, tokens, pairing codes, stream paths, server names,
public IP addresses, and the Windows user and PC names are taken out first. In-game
names and positions stay in. *Open on GitHub* then opens an issue with the short
version filled in; the user drags the zip in and submits it. *Save the zip only*
and *Copy the report text* work without GitHub. When DCS crashed with the
gateway in the call stack, the HELP tab offers once to report it.

**Updates**: when DCS starts, a hidden check reads `latest.json` from the public
repository, at most once a day (there is a switch in the window). *Update now*
downloads the release, waits until DCS is closed, checks the signature, size and
SHA-256 with the installed `Install-Release.ps1`, and runs the release's own
`install.ps1`. If anything fails, every file goes back. Settings and add-ons are
left alone. *Go back* restores the version before, which is kept in
`Saved Games\DCS\ArmaTAK-Gateway\previous`. A version that is not signed with the
release key is never installed.

A gateway installed by Open Mod Manager (OMM) is only updated by OMM, which keeps
its own record of the files. There the updater is off: no daily check, no *Update
now*, no *Go back*, and the window and the HELP tab point to OMM. Bug reports work
as usual and say that OMM installed it. The sign of an OMM install is the file
`Mods\tech\ArmaTAK-SADL\installed-by-omm.txt`, which only the OMM package has;
`install.ps1` never writes it.

The first version with this must be installed by hand.

## Datalink composer (Combined Arms JTAC / commander)

`Scripts\Hooks\armatak_dl_composer_hook.lua` adds an in-game window, toggled
with **Ctrl+Shift+D**, for sending SADL messages from inside DCS to A-10C II
jets on your side. It is meant for the Combined Arms roles but works in any
slot, including the A-10C itself (then your own jet is the first recipient).

| Button | What the pilot gets |
|---|---|
| 9-LINE | J28.2 9-line on the MSG page + J12.0 mission assignment on the TAD, WILCO/CANTCO back |
| TGT/MSN | J12.0 mission assignment (optional one-line J28.2 text), WILCO/CANTCO back |
| TEXT | J28.2 free text on the MSG page (lines split with `/`) |
| POINT | J3.5 ground point (or J12.6), re-sent every 10 s until dropped. **Experimental** |
| DROP | Stops sending a point (`POINT ID`, empty = all) |

TARGET takes `N42 10.000 E042 30.000`, `42.1667 42.5`, DMS, or MGRS
(`37T GG 12345 67890`). **MAP CENTRE** takes the centre of the current view:
open the F10 map, centre the target and press it. ELEV defaults to the terrain
height. Replies (DELIVERED, REJECTED with a reason, WILCO, CANTCO) appear in the
status box.

How it gets there: the pilot's client runs the gateway hook, which owns the
SADL. The composer sends the message as JSON split into chat lines
(`~DL1|id|n/N|unit|chunk`) addressed to that player with `net.send_chat_to`;
the gateway reassembles them and answers the same way. Both hooks hide these
lines from the chat window. No ports, IPs or server-side scripts are needed,
but **every pilot who should receive must have the mod installed**, and the
composer's own client needs it too. To your own jet the message is handed over
in-process, without chat.

The gateway also accepts composer messages over UDP (`dl_message` JSON on the
gateway port), e.g. `python tests\fake_composer.py --unit "Hog 1-1" text "CLEARED HOT"`.

`dl_message` JSON:

```json
{"type":"dl_message","version":1,"id":"CA-x1","kind":"text","from":"WARRIOR 21",
 "recipient":{"dcs_unit":"Hog 1-1"},"lines":["CLEARED HOT"]}
```

`kind` is `nine_line` (with a `nineline` object like `cas_request`), `mission`
(`lat`, `lon`, `elev_ft`, `text`), `text` (`lines`), `point` (`point_id`,
`lat`, `lon`, `elev_ft`, `label`, `format` `J3.5`|`J12.6`) or `drop`
(`point_id`, `*` = all). The gateway replies with `dl_status`
(`delivered`/`rejected`) and, for `nine_line` and `mission`, `cas_response`.

### Hornet, Viper and Apache recipients (experimental)

The composer lists F/A-18C, F-16C and AH-64D slots too (the recipient label
ends in SADL, L16 or IDM). For a jet without a SADL the gateway routes:

| Button | F/A-18C, F-16C (L16) | AH-64D (IDM) |
|---|---|---|
| 9-LINE, TGT/MSN | J3.2 marker at the target | 9-line as IDM texts + TG / threat point |
| TEXT | not available (no Link 16 text page) | IDM free text, four lines per message |
| POINT | J3.2 marker | TG point |
| APACHE PT | - | the chosen point type: TG, a threat (ZU, SA-8 ...) or a friendly / neutral control measure (FU, FI, CP, BP, FARP ...) |

APACHE PT cycles through the types the IDM accepts; enemy control measures
are left out (the AH-64D drops them). Control measures fill C99 downward.

### JTAC client (in DCS)

The composer doubles as a JTAC client for players without ATAK:

- **PICK / USE** - pick the target from an **F10 map mark** (double-click the
  map, type a label, then choose it in PICK and press USE) or from a jet's
  **SPI**. Marks come from `armatak_jtac_marks.lua`, which runs in the mission
  on the server and relays every mark to the players of its coalition (hidden
  chat lines). The server's gateway hook loads it by itself when
  `Saved Games\DCS\Config\autoexec.cfg` on the server allows it:

  ```lua
  net.allow_unsafe_api = { "userhooks" }
  net.allow_dostring_in = { "mission" }
  ```

  Otherwise add the script to the mission: a ONCE trigger, TIME MORE 1,
  action DO SCRIPT FILE `armatak_jtac_marks.lua` (from
  `Mods\tech\ArmaTAK-SADL\lua`).
- **Board** - every task you sent with its state (SENT, DELIVERED, WILCO
  6s, CANTCO, REJECTED ...) and every jet's SPI while its pilot broadcasts it
  (TAD SPI on), with source, position, altitude and age. The composer
  subscribes to each SADL jet on your side every 2 minutes; the jet's gateway
  sends its SPI to subscribed JTACs at most every 5 s, and once more when the
  broadcast stops. Your own jet's SPI is read in-process.
- **J12.0 LAB** (TGT/MSN only) - overrides J12.0 columns for one send, to work
  out what the unknown columns do on the TAD and MSN page. See
  `docs/DCS-SADL-FIELDS.md` for the column map.

Untested in game: the mark relay needs the mission environment's `net`
singleton (`net.send_chat_to`), which is used here as documented by ED but
not yet tried on a server.

### Composer limits

- The J3.5 and J12.6 layouts come from DCS's own packers
  (`SADL_msgsPacker::packLandTrack` / `packMiniSPI` in `wRadio.dll`), but only
  their lat/lon columns are known. The other columns (identity, platform and so
  on) default to 0 and can be overridden in the config (`j35`, `j126`) until
  they are checked on the TAD. Whether DCS ages points out without a refresh,
  and so whether DROP clears them at once, is not known yet.
- MAP CENTRE needs the camera export, which a server can turn off
  (`allow_ownship_export`). Type the coordinates instead.
- Chat delivery has not been tried on a real multiplayer server yet. A server
  that filters or rate-limits chat could delay or drop composer lines.
- The window is built from DCS's stock widgets and skins; the layout has not
  been seen in game yet.

## Datalink inputs (ATAK plugin, no ArmaTAK)

The gateway can also take 9-lines straight from an ATAK CAS plugin on the
network (`input_modes` in the config). Each 9-line received this way goes into
**this client's own jet**; nothing is sent back on the network (the result is
in `Logs\ArmaTAK-SADL.log`).

A CoT 9-line goes into the jet when its `<marti><dest>` names it: the jet's
CoT uid (`DCS-<unit name>`, as the CoT output sends it) or its callsign (case,
spaces and dashes ignored). In ATAK, send the 9-line to the jet's contact. A
9-line sent to everyone follows `cot_unaddressed`: `'single_player'` (the
default) injects it in single player only, because in multiplayer every pilot
on the network would get it. `'always'` and `'never'` are the other options. A
9-line addressed to another aircraft is never injected.

| Mode | Listens on | What is used |
|---|---|---|
| `cot` | multicast 239.2.3.1:6969 (joined on every interface) | ATAK-MIL `<nineline>` target event, TAK protocol v1 or XML. IP / egress / friendly positions come from the other CoT events seen (by UID); line 8 becomes e.g. `SW 2289M`: the friendly's magnetic direction and distance from the target (the theatre's variation for the mission date, or `link.magvar`). `line_3` is NM, or km for rotary wing. |

J-series (JREAP-C) and K-series (VMF) inputs are not part of this mod: they
are a separate private add-on that plugs in through the add-on interface
(`docs/addons.md`). A 9-line from an add-on input is held for `hold_s` (2 s)
and dropped when a CoT 9-line for a target within `match_m` (150 m) arrives,
or if one did in the last `match_s` (600 s), so CoT always wins. The same
request is not re-sent within `repeat_s` (30 s).

### Answers to a CoT sender

A 9-line that came in as CoT has no UDP reply channel. The pilot's WILCO /
CANTCO (and a rejection) goes back to the sender as a direct GeoChat from the
jet (`Hog 1-1: WILCO after 4 s`), sent on the `cot_output` group, so it needs
the CoT output on and the sender's CoT to carry a `<creator uid>`. Turn it off
with `cot_reply = false`. A 9-line from ArmaTAK is answered over UDP
`reply_port` as before; ArmaTAK turns that into the chat.

### When CoT 9-lines do not arrive

The `cot` listener binds 0.0.0.0:6969 with `SO_REUSEADDR` and joins the group,
so it shares the port with ATAK/WinTAK on the same PC when they allow it. If
another program holds 6969 exclusively, the bind fails with error 10013; the
log says so (`input cot: FAILED port 6969 bind failed (10013) - another program
holds this port exclusively (WinTAK?)`) and the hook retries every
`link_retry_s` (5 s), so closing that program is enough. As a way round it,
set `cot_udp_input = { host = '0.0.0.0', port = 4349 }` and add a UDP output in
ATAK (Network Preferences > Manage Outputs) to this PC's address and that port.

Every `link_stats_s` (60 s) the log says what each input received, e.g.
`input cot: 12 datagrams in 60 s (9-lines 1, own echo 60, undecodable 0), last from 192.168.1.20:6969`,
or `input cot: nothing received in 60 s` once. "Own echo" is the jet's own CoT
coming back over multicast loopback: if that is all there is, the listener
works and the tablet's traffic is not reaching the PC (Wi-Fi multicast,
firewall, wrong network). The first five CoT events and every 9-line are
logged with their type, uid and callsign.

The same line-up includes what the gateway itself costs the game, e.g.
`tick time: gateway mean 41 us, max 310 us, 300 ticks; composer mean 12 us, max 900 us, 240 ticks`.
"gateway" is the work done five times a second (messages in and out, the
jet's position, the video stream); "composer" is the Ctrl+Shift+D window,
four times a second. The times are microseconds (1000 us is one millisecond;
one frame at 60 fps is 16 700 us). A large `max` in the minute you sent a
9-line or opened a tab shows what that cost. The figures in the example are
made up: none have been measured in the game yet.

Decoding of TAK protocol v1 is in the DLL (`takproto_decode`) and is tested
against the plugin's captures (`tests\fixtures\cot-hex.txt`) in
`tests\test_link_in.lua`. The listeners are generic
(`armatak_sadl.listen(name, host, port [, group [, iface]])`, `unlisten`);
`poll()` tags every datagram with `via` = the listener name (`gateway` for the
ArmaTAK socket).

### 9-line headings

Lines 2 and 9 arrive magnetic by the sender's variation: today's, at the
position on the tablet. The gateway gives them in the variation the cockpit
uses, the theatre's for the mission date (World Magnetic Model, as DCS picks it,
`lua/armatak_wmm.lua`). When the IP's position is known (CoT input), lines 2 and
3 are worked out again from the mapped IP and target. Line 8 uses the same
variation. `magvar_correct = false` passes headings through as sent;
`link.magvar` fixes the theatre's figure. Composer 9-lines are not changed.
In hub mode behind a map placement, the sender's variation is taken at the
mapped position unless the message carries `sender_pos`.

## JTAC position on the TAD (EPLRS ground PPLI)

The JTAC's ATAK/WinTAK client sends its own position (self-SA) as CoT. The
gateway takes each TAK client's self-SA from the CoT inputs above. It counts
friendly ground events (`a-f-G...`) that carry `<__group>` or `<takv>`, so map
markers are left out. The gateway injects each one into the player's jet as a
**K05.01 ground PPLI**, which is the message DCS's own EPLRS vehicles send. The
JTAC then shows on the TAD as a friendly ground (EPLRS) track. The track is
refreshed every `interval` seconds and is dropped once the self-SA has been
silent for `stale_s`.

K05.01 is `K05.01,<TN>,<alt ft>,<lat>,<lon>,<course deg>,<speed kt>,<platform>`.
This was found offline from DCS 2.9.30. `SADL_msgsPacker::packGroundPPLI`
(wRadio.dll) gives the layout. Its one caller, the ground vehicle datalink in
Transport.dll, fills in the unit's TN (4-digit decimal, `getUniqueStrTN`),
altitude MSL (ft), course (deg), ground speed (kt) and a platform code (5 SAM,
6 tanks, 0 anything else). The jet parses it in `avSADL::parse_K05_01_Msg` and
keeps it with `updateEPLRS_Item`. Each JTAC gets a TN from `tn_base` plus a hash
of its uid, or a fixed one from `tns`.

After the first injection the log says whether the jet took it, for example
`EPLRS JTAC1 TN 7125: in SADL store true, id 3, on TAD true (found by urn; ...)`.
This comes from the SADL's own lookups (`avSADL::getDL_Basic_ByTN`, `_ByTNIN`
and `_ByURN`) and the TAD's (`avTAD_Interface::getSADL_DisplayItemByTN` and
`_ByID`). Since DCS 2.9.34 a ground position is found by URN only.

Settings (`Config\ArmaTAK-SADL.lua`):

```lua
eplrs = { mode = 'inject', source = 'atak', interval = 5, stale_s = 120 }
--   roles = { 'Forward Observer' }, callsigns = { 'JTAC1' }, tns = { JTAC1 = '7701' }
```

**Fallback, `mode = 'proxy'`** (server only): the server spawns one EPLRS
vehicle (`Hummer`) at each JTAC. It is the lead and only unit of its group and
carries the EPLRS action. The server spawns it again once the JTAC has moved
`move_m` (50 m), at most every `min_respawn_s`. The vehicle is invisible to AI,
immortal and on weapons hold. DCS then sends the JTAC's PPLI to every jet by
itself, so clients need no gateway. The proxy runs mission code through
`net.dostring_in`, so the server's `Config\autoexec.cfg` needs
`net.allow_dostring_in = { "mission" }` (see the JTAC client section). Use
`'inject'` or `'proxy'`, not both, or the JTAC shows twice. Options:
`eplrs_proxy = { unit_type, country, move_m, min_respawn_s, group_id_base,
invisible, immortal }`.

**Diagnostics:** `sadl_tap = true` logs the first `sadl_tap_per_type` (5)
messages of each type that reach the jet's SADL (`SADL in: K05.01,...`). This
lets you compare a real EPLRS vehicle's native traffic with what the gateway
injects. While it is on, it patches `parseIncomingMsg`, so leave it off in
normal play.

**Test:** `tests\sadl_eplrs_test.miz` is the air-start test mission plus a
native EPLRS Hummer ("EPLRS REF", about 10 km east of the start). With the
mission flying, `python tests\fake_jtac.py --near-ownship 8000 --bearing 45`
sends a fake JTAC's self-SA 8 km from the jet. Both should show on the TAD as
friendly ground tracks. With `sadl_tap = true`, the log shows the Hummer's own
K05.01 next to the injected one.

## Datalink outputs (own jet back to ATAK)

Once a second (`cot_output.interval`) the hook samples the player's own jet
from DCS's export API (`LoGetSelfData`, `LoGetVectorVelocity`; through
`Export.*` or `net.dostring_in('export', ...)`) into one own-ship table:

    pos = { unit, callsign, lat, lon, alt_m (MSL), heading_deg (true),
            course_deg (true track), speed_mps (ground), time (epoch s) }
    spi = nil | { lat, lon, alt_m }

`ARMATAK_OWNSHIP()` (global) returns the same table. Each output mode in
`output_modes` sends from it:

| Mode | Sent to | What |
|---|---|---|
| `cot` (on) | 239.2.3.1:6969 multicast, every interface, TTL 1 | CoT XML with the type of your aircraft (`a-f-A-M-F-A` for an A-10, `a-f-A-M-F-F` for an F-16, `a-f-A-M-H-A` for an AH-64; `cot_output.type` overrides it) and its name in `<takv device>`, `uid="DCS-<unit>"`, callsign = `cot_output.callsign`, else the mission callsign of your aircraft (`DCS.UNIT_CALLSIGN`, `Hog11` shown as `Hog 1-1`), else the unit name, `<track course speed>`, stale 10 s. An SPI (when `spi` is set) goes as `b-m-p-s-p-i` linked to the jet. |

Add-ons get the same `pos` and `spi` each tick (`on_output`) and can send
from a fixed source port with the add-on API's `send_from` (built on
`armatak_sadl.send_from(name, host, port, data)`).

Only your own aircraft is sent, which DCS allows even on servers that limit
the export API. Nothing is sent while you are not in a jet. Sending uses
`armatak_sadl.send_to(host, port, data [, iface [, ttl]])`: for a multicast
address it sends on every local interface (or `iface`) with loopback on, so
ATAK/WinTAK on the same PC sees it too.

## SPI output (own jet)

While the pilot's SADL is transmitting the SPI (TAD OSB 6 set to "SPI ON" and
the SADL actually broadcasting), the gateway sends the jet's SPI as JSON to
`spi_host` or `reply_host` on `reply_port` (17201). With neither set it goes
to every UDP sender of the last `spi_subscribe_s` (600) seconds, a 9-line for
this jet or ArmaTAK's `subscribe`, so ArmaTAK on another PC gets it; else to
the last 9-line sender, else to 127.0.0.1:

```
{"type":"spi","version":1,"dcs_unit":"Hog 1-1","own_tn":"0101","lat":42.01,"lon":41.98,
 "alt_m":350.5,"source":"TGP","broadcast_set":true,"broadcast_on":true}
{"type":"spi_stop","version":1,"dcs_unit":"Hog 1-1","own_tn":"0101","reason":"broadcast off"}
```

`spi` is sent when the broadcast starts, when the SPI moves more than
`spi_min_move_m` (10 m) or changes sensor, and every `spi_refresh_s` (5 s) while
it stays put; `spi_stop` once when it ends. `source` is the sensor that made the
SPI: TGP, MAVERICK, HUD, STEERPOINT, TAD, IAM, HMCS, TISL. Turn it off with
`spi_report = false`. Other Lua in the GameGUI state can read the latest
snapshot with `ARMATAK_SADL_GATEWAY.spi()`.

How it is read (all exported by name from `Cockpit_A10C.dll`, no offsets):
`avIFFCC::getSPI()` on device 12 (checked by RTTI) gives the `A10C_SPI`;
`A10C_SPI::get_point()` is the SPI in DCS world metres and `get_source()` its
sensor; `avSADL::get_SPI_broadcast_is_set()` / `get_SPI_broadcast_is_on()`
give the TAD selection and the actual broadcast. World x/z go to lat/lon through
`Export.LoCoordinatesToGeoCoordinates` (or the `terrain` module). `alt_m` is the
SPI's height above sea level.

Each client reports its own jet only. Other A-10Cs' SPIs reach this jet as SADL
traffic (K05.19); reading those is not done yet.

## Link 16 target marker (F/A-18C, F-16C), experimental

A `cas_request` for a player in a Hornet or Viper (no SADL) puts the target on
the jet's SA / HSD page as a stationary Link 16 **J3.2 track**, re-sent every
`l16_refresh_s` (10 s) for `l16_life_s` (15 min). The reply is
`cas_status` `delivered` with `"link":"l16_marker"` and the `track_number`.
There is no WILCO/CANTCO and no 9-line text on these jets.

How: the DLL hooks `wDatalinkCommunicator::send_msg` in wRadio.dll and, when
the jet sends its own J2.2 PPLI (every ~15 s), remembers that communicator and
its message header. `l16_inject` hands DCS-internal Link 16 text to the jet's
`receive_msg`. So the marker works from the jet's first PPLI, roughly 15 s
after it powers its datalink; before that the 9-line is rejected with
`no Link 16 traffic from the jet yet`.

Why a J3.2 (air) track: tested on DCS 2.9.30, the F/A-18C draws injected J2.2
and J3.2 messages but its Link 16 code ignores J3.0, J3.3 and J3.5, and stores a
J12.6 target-sorting message without drawing it. The marker therefore shows
with an air-track symbol at the target's elevation. Only the F/A-18C has been
flown with it; the F-16C uses the same mechanism but is untested.

Turn it off with `l16_marker = false`.
## AH-64D IDM 9-line, experimental

A `cas_request` for a player in an AH-64D becomes Apache IDM traffic: the
9-line as three free-text messages (title `9L 1/3 T50`, four lines each) and
the target as a TG point (`T50`, then `T49` ... `T41`, wrapping;
`idm_slot_first` / `idm_slot_last`). Reply: `cas_status` `delivered` with
`"link":"idm"` and the `point`. No WILCO yet.

How: the DLL hooks the `wDatalinkCommunicator` constructor to catch the
communicator the AH-64D builds (DatalinkTypes 4, from AH64D.dll), and
`idm_inject` hands it DCS-internal IDM ("AFAPD") text with the Apache's own
message header and the primary-net bit set (the Apache skips a message for no
net). Formats are copied from real Apache transmissions; an injected text and a
TG point (T50) were received and stored in an Apache on 2026-12-08.

The messages come "from" another member of the player's IDM net: the sender
and receiver IDs are the `TN_IDM_LB` of a wingman and the player in the
mission (`idm_sender_id` / `idm_own_id` when the mission has none).
Points by ident: a `dl_message` with `"kind":"idm_point"` and `ident` (`FU`,
`FI`, `CP`, `TG`, `ZU`, ...), `lat`, `lon`, optional `alt_m`, `slot`,
`as` (`"cm"` for idents that are also threats: AA, AD, AS, BP, GP) and
`sender_id`. Symbol codes come from the AH-64D's own
`Cockpit\Scripts\Computers\DTU\DataTypes.lua`. Control measures fill C99
downward (missions fill from C51). Tested in game on 2026-12-08:

- Friendly and neutral control measures (FU, FI, CP) arrive. **Enemy control
  measures (EU, AE, ED, EI) are not accepted over the IDM** (the slot is cleared
  and nothing is drawn), so the gateway sends an enemy ident as a red TG point.
- A 9-line whose description names an air-defence system gets the matching
  threat symbol (ZSU-23-4 arrived as ZU). The Apache draws threat rings only for
  its own points, never for received ones.
- The gateway sends as IDM subscriber `idm_jtac_id` (default 9). The Apache
  accepts a sender outside its net, but shows a blank sender on the texts
  because ID 9 is not in the mission's IDM network, and the mission editor only
  lists Apaches there. Untested workaround: a late-activation dummy AH-64 with
  the JTAC's callsign and IDM ID 9, added to the Apaches' network.

## Map placement

Where the Arma terrain sits on the DCS theatre is set **once**, from the same
file that places SRS-A3's voice positions: the mission's `SRS_A3_Map.hpp`
(made with SRS-A3 `tools/Map-placement.html`).

| Setup | Where to set it | Pilots |
| --- | --- | --- |
| Gateway hub | `[placement]` in `sadl-hub.toml` ([docs/hub.md](docs/hub.md#map-placement)) | set nothing |
| Direct (no hub) | `placement = 'SRS_A3_Map.hpp'` in `Saved Games\DCS\Config\ArmaTAK-SADL.lua`, with the file beside it (or a `{ world, mode, shift }` table) | each pilot's config |

It works both ways. Arma positions coming in (9-lines, points) are shifted onto
the theatre. With `link_coord_frame = 'arma'`, the jet's PPLI and SPI going out
(CoT, `spi` JSON, add-ons, the JTAC PPLI input) are converted the same way
round. `spi` messages carry `coord_frame` (`"arma:<world>"` or `"wgs84"`), and
converted CoT carries `<_armatak coord_frame="..."/>` in its detail.

A hand-written `map_coord(lat, lon, world)` in the config still works and wins
over `placement`; its inverse is worked out numerically, so it must be a smooth
mapping such as a shift. A placement that cannot be read, or a 9-line from a
different terrain, is rejected with the reason rather than sent unshifted. No
placement and no `map_coord`: positions are used as they are, which is right
for Salkhad on DCS Syria (zero shift).

## Licence

Copyright (C) 2026 the DCS Data Gateway contributors.

The gateway is free software under the [GNU General Public License,
version 3](LICENSE) (GPL-3.0). You may use, change and share it. If you share
it, changed or not, share the source under the same licence and pass the
licence on with it. It comes with no warranty.

Not covered by that licence, because they are other people's work:

- DCS World and its files. None of them are in this repo or in a release.
- The display drivers and ffmpeg that the installer can fetch. They come from
  their own publishers, under their own licences.
- The fonts embedded in `docs/user-manual.pdf`.

The height and magnetic tables (`lua/armatak_geoid_data.lua`,
`lua/armatak_wmm_data.lua`) are generated from the public EGM96 and World
Magnetic Model data.

## Known limits

- Coordinates: ArmaTAK sends lat/lon in its projection of the Arma terrain.
  They are used as-is unless a [map placement](#map-placement) moves them to the
  DCS theatre. The shift is a translation only: check a point near the edge of
  the area before flying.
- The A-10C II has the full support (9-line text, TAD assignment, WILCO /
  CANTCO, composer messages). The F/A-18C, F-16C ([Link 16 marker](#link-16-target-marker-fa-18c-f-16c-experimental))
  and AH-64D ([IDM](#ah-64d-idm-9-line-experimental)) are experimental.
  Multiplayer has not been tried on a real server. Multiplayer servers with pure-scripts or integrity checks may block or flag a
  client hook DLL. Each client filters to its own unit.
- The WILCO hook patches code in a packed module (restored on mission end).
  Set `wilco_hook = false` if that is a concern.
- A DCS update can change device ids, exported names or the message layouts.
  The DLL fails safe (rejects, logs) rather than crashing, but needs checking
  after updates.
- J12.0 fields 9 and 15 use the values that were tested (5 and 7); their meaning
  is not known.

`recon\` holds the tools used to work this out (offline packer harness, probe
DLL).
