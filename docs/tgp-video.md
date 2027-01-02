# TGP video to ATAK (ROVER-style)

The gateway can stream the jet's targeting pod picture so a JTAC watches it
in ATAK, the way a ROVER terminal shows the pod's video. The pilot starts it
from the **TGP VIDEO** tab of the in-game window.

**DCS Video Downlink**, the video-only edition, copies the picture from the
cockpit display inside DCS
([Capture inside DCS](#capture-inside-dcs-experimental)), so in the A-10C II,
A-10C, F/A-18C, F-16C and AH-64D it needs no shortcut, hidden screen or monitor
setup. What this page says about the screen is for the full gateway, and for DCS
Video Downlink in the OH-58D or when capture inside DCS does not work. ffmpeg is
needed either way.

## Quick start (one click)

Installed with Open Mod Manager: see below. With `install.ps1`, run it once.
Besides the mod it

- puts a **DCS - TGP stream** shortcut on the desktop (`-NoShortcut` skips it),
- finds DCS (registry, `D:\DCS World`, ...; else `install.ps1 -DcsExe "<path>\bin-mt\DCS.exe"`),
- finds ffmpeg, or offers to install it with `winget install Gyan.FFmpeg`,
- says which virtual display driver (the hidden screen) is there: the Parsec
  Virtual Display Adapter or the open-source Virtual Display Driver. With
  neither, it offers Parsec's first (`winget install Parsec.ParsecVDD`, one
  admin/UAC prompt; fetched from Parsec, not shipped in the mod), then the
  open-source one (see [The hidden screen's driver](#the-hidden-screens-driver)).
  `-InstallDriver` / `-InstallOpenDriver` install one without asking,
  `-NoDriver` skips the check.

Installed with Open Mod Manager (OMM), which only copies files? Run
`Saved Games\DCS\Mods\tech\ArmaTAK-SADL\Start-DCS-TGP.cmd` once: it starts DCS
and puts the shortcut on the desktop if there is none. It does that only once,
so a shortcut you delete stays deleted. To get it back, delete
`Saved Games\DCS\Config\ArmaTAK-TGP-shortcut.txt` and run the `.cmd` again.
OMM can't remove the shortcut with the mod: delete it by hand (left there, it
does nothing until the mod is back).

The shortcut and the `.cmd` also set up what is missing, however the gateway
was installed:

- DCS is looked for in the registry, the usual folders and every Steam library.
  If it is not there, a box asks for `DCS.exe` and the answer is kept as
  `dcs_exe` in `launcher-settings.json`.
- With no virtual display driver or no ffmpeg, one question names what is
  missing and offers to install it with winget (`Parsec.ParsecVDD`,
  `Gyan.FFmpeg`). Yes accepts their licence terms; Windows may ask for
  permission. Nothing is installed without a Yes. After a No, ffmpeg is not
  offered again (delete `no_ffmpeg_offer` from `launcher-settings.json` to be
  asked again). With `"driver": "vdd"`, Parsec's driver is not offered.

Every time:

1. Start DCS with the **DCS - TGP stream** shortcut (DCS Video Downlink: only
   needed for the OH-58D, or when capture inside DCS does not work).
2. Take an A-10C II, A-10C, F/A-18C, F-16C, AH-64D or OH-58D slot and put the
   TGP on the right MFCD / DDI / MFD (AH-64D: the CPG's TEDAC; OH-58D: the
   mast mounted sight on the right MFD).
3. Press **Ctrl+Shift+D**. In a jet that can stream, the window opens on the
   **TGP VIDEO** tab. Press **START STREAM**. The tab shows the state
   (STREAMING and how long), the address ATAK opens, where the picture comes
   from (copied inside DCS, a hidden screen, or your main screen) and what to
   fix when something is missing. **STOP STREAM** stops it; the choice holds for
   the rest of the DCS session. The stream runs only while you are in the jet:
   not in the menus after a mission, on the slot screen or as a spectator.
   Optional:
   `composer = { tgp_hotkey = 'Ctrl+Shift+V' }` in `Config\ArmaTAK-SADL.lua`
   toggles the stream without opening the window.
4. In ATAK, tap the jet and pick its video, or open the **Video** tool, where
   the feed is listed as `<callsign> TGP`.

### Another display, or a second seat

The **DISPLAY** button of the TGP VIDEO tab picks which display is streamed:
A-10C and A-10C II left or right MFCD; F/A-18C left or right DDI or AMPCD;
F-16C left or right MFD; AH-64D the CPG's TEDAC or MPDs, or the pilot's MPDs;
OH-58D left or right MFD. The choice is kept per aircraft and seat in
`Config\ArmaTAK-TGP-display.txt`. A running stream changes over about a second
and a half after the last press, so stepping through the list restarts the
video once. Coming round to the usual display forgets the choice, and a display
set in your settings file is a step of its own. With
screen capture (not inside DCS) the display must be exported by your monitor
setup; if it is not, the usual display is streamed and the TGP tab says so.
The desktop shortcut exports only the right MFCD and the TEDAC, so the others
need capture inside DCS (`capture = 'ingame'`). It puts those two on the same
area, so in the AH-64D screen capture shows whichever of them DCS draws there,
and the tab says so.

In a two-seat aircraft each crew member streams from their own PC. The second
seat (DCS slot `..._2`) is handled like this:

| | First seat | Second seat |
|---|---|---|
| Contact in ATAK | `DCS-<unit>`, the callsign | `DCS-<unit>.s2`, callsign plus `CPG` / `RIO` / `WSO` |
| `{unit}` in a stream address | the unit name | the unit name plus `_s2` |
| Built-in LAN address | UDP port 17400 | UDP port 17401 |

Changing slot stops the stream and starts it again for the new seat. Changing
seat in the same PC (which DCS does not report) keeps the stream on the display
picked; press DISPLAY for the other seat's.

With the full gateway, a 9-line sent to the second seat's contact goes into the
jet through the first seat's gateway. The second seat's contact is not sent
through a hub, only directly (`cot_output`).

What the shortcut does (`Start-DCS-TGP.ps1`, log `%TEMP%\armatak_tgp_launcher.log`):

1. `bin\armatak_vdd.exe` puts a virtual display (1920x1080) **above**
   the main monitor and keeps it there until DCS exits. If a monitor is
   already there, it goes right of the DCS window, else below it, else right
   of the rightmost monitor: the first place that touches a monitor and
   overlaps none.
2. For this run it sets DCS's display settings: in `Config\options.lua`
   one window over your usual one and the hidden screen (e.g. 2560 x 1440
   plus 1080 above = 2560 x 2520) and its aspect, windowed, Monitors =
   **ArmaTAK TGP**; in `Config\appSettings.lua` the window placement (DCS
   otherwise keeps its window one monitor wide); in `options.lua` the DCS
   Launcher off, so DCS starts straight away. It writes the **ArmaTAK TGP**
   monitor setup for the run: your own monitor setup (the one selected in
   Options > System > Monitors, at your usual resolution, so your views and
   exported displays stay where they are on your monitors) with the TGP
   display added on the hidden screen. If your setup exports `RIGHT_MFCD` or
   `TEDAC` itself, that export moves to the hidden screen for the run. The
   old values go to `tgp-restore.json` and the old monitor setup file to
   `tgp-monitor-backup.lua` first.
3. It starts DCS and waits for it to exit (a restart of DCS is fine).
4. It puts the settings back, so starting DCS the usual way is unchanged.
   After a crash, the next start of the shortcut (or `Start-DCS-TGP.ps1
   -Restore`) puts them back first.

If the virtual screen does not come up (for example with no virtual display
driver), it says so and offers to start DCS the usual way. `Start-DCS-TGP.cmd` in the mod folder does
the same as the shortcut. Settings for the launcher are in
`Mods\tech\ArmaTAK-SADL\launcher-settings.json`: `"dcs_exe"`, `"width"` and
`"height"` of the hidden screen, `"gpu"`, and `"position"`, the first place
tried for the hidden screen: `"above"` (default), `"right"`, `"below"` or
`"rightmost"`; and `"driver"`, which virtual display driver to use (below).

Nothing in `Config\ArmaTAK-SADL.lua` is needed: `tgp_video` defaults work.
`tgp_video = { enabled = false }` removes the feature, `autostart = true`
streams on every spawn without the button.

## How it works

1. DCS draws the TGP page on an MFCD. A monitor setup exports the right MFCD
   (`RIGHT_MFCD`; the AH-64D CPG's `TEDAC`) to a fixed rectangle of DCS's
   window. With the shortcut that is the top-left of the hidden screen: the
   launcher writes the setup from your own one and adds `ARMATAK_WINDOW`,
   where the window starts on the desktop (e.g. `0, -1080` with the hidden
   screen above), which the gateway adds to find the rectangle. Without the
   shortcut it is `monitor/ArmaTAK-TGP.lua` (installed into
   `Saved Games\DCS\Config\MonitorSetup`).
2. On START STREAM the gateway starts ffmpeg (hidden). ffmpeg captures that
   rectangle (Desktop Duplication), encodes H.264 (NVIDIA, AMD or Intel
   hardware encoder, else x264) and sends MPEG-TS to the stream address.
   ffmpeg stops when you leave the jet, press STOP or quit, and dies with DCS.
3. The jet's CoT PPLI (the `cot` output) then carries a `<__video>`
   ConnectionEntry, which is how ATAK lists the feed.
4. While the TGP owns the SPI (A-10C and A-10C II), the PPLI also carries a
   `<sensor>` with the pod's line of sight, and ATAK draws its field of view on
   the map.

The picture is the MFCD as the pilot sees it, symbology included: whatever
page is on the right MFCD goes out, so keep the TGP there.

With [capture inside DCS](#capture-inside-dcs-experimental), steps 1 and 2
change: the gateway's DLL copies the display's picture inside DCS and hands it
to ffmpeg, and no monitor setup is needed.

## Manual set-up (no shortcut)

1. ffmpeg 6.1 or newer for Windows. `ffmpeg = 'auto'` (the default) finds it
   in the mod's `bin`, `C:\ffmpeg\*\bin`, winget, scoop or chocolatey
   installs, `Program Files\ffmpeg`, else on PATH; or set the full path.
2. In DCS: Options > System > Monitors = **ArmaTAK TGP**. One monitor: the
   MFCD appears as a 600 px square in the bottom-right corner (the pilot sees
   it). A second monitor to the right: set DCS's resolution to both monitors
   together (e.g. 3840x1080) and `MAIN_W` in the monitor setup file, so the
   MFCD goes on the second monitor.
3. **Hidden from the pilot** needs a virtual screen: DCS draws an exported
   display only inside its own window, and a part of a window past the screen
   edge is not drawn (tested: it captures black). The shortcut above is the
   way to do it. By hand: run `bin\armatak_vdd.exe --width 1920 --height 1080
   --until-exit DCS.exe`, set `VIRTUAL_W = 1920` in your copy of the monitor
   setup, and DCS's resolution across both screens. ddagrab finds the virtual
   screen on its own (`monitor = 'auto'`), on whichever adapter Windows lists
   it under. Tested with the Parsec Virtual Display Adapter (driver 0x2d) on a
   hybrid laptop: the virtual screen is listed under the GPU that drives the
   desktop (the AMD iGPU, output 1) and streams live at 25 fps with libx264
   and NVENC. Parsec's driver drops a virtual display within a few seconds
   unless a program keeps it alive (armatak_vdd.exe does), and Windows may add
   it detached (armatak_vdd.exe extends the desktop onto it). The helper logs
   to `%TEMP%\armatak_vdd.log`; `armatak_vdd.exe --stop` removes the display.
   With the open-source driver the same commands work (`--driver vdd` forces
   it); see the next section for how it differs.
4. Fly. `Logs\ArmaTAK-SADL.log` (DCS Video Downlink:
   `Logs\DCS-Video-Downlink.log`) shows `video: streaming ...` with the ffmpeg
   command; ffmpeg's own messages go to `Logs\ArmaTAK-TGP-ffmpeg.log`. Stream
   passwords are taken out of both.

## The hidden screen's driver

Windows needs an indirect display driver for the hidden screen. Two work;
`armatak_vdd.exe` drives either one and places, watches and logs the display
the same way.

| | Parsec Virtual Display Adapter | Virtual Display Driver |
| --- | --- | --- |
| Source | proprietary, free | open source, MIT, [VirtualDrivers/Virtual-Display-Driver](https://github.com/VirtualDrivers/Virtual-Display-Driver), SignPath-signed |
| Install | Parsec's installer | `install.ps1 -InstallOpenDriver`, or the project's own Control app |
| Controlled by | device IOCTLs | named pipe `\\.\pipe\MTTVirtualDisplayPipe` and `C:\VirtualDisplayDriver\vdd_settings.xml` |
| The display | added for the run, dropped when the pings stop | always there while the device is enabled |
| Tested here | yes (driver 0x2d) | yes (26.12.2), on one PC |

Which one is used: `"driver"` in `launcher-settings.json`, or
`armatak_vdd.exe --driver`: `"auto"` (default: Parsec if its adapter is
installed, else the open-source one), `"parsec"` or `"vdd"`.

**Installing the open-source driver.** When `install.ps1` finds neither
driver it asks (default no); `install.ps1 -InstallOpenDriver` does it without
asking. It downloads release 26.12.2
(`VirtualDisplayDriver-x64.Driver.Only.zip`) and
[nefcon](https://github.com/nefarius/nefcon) v1.14.0 from GitHub, checks both
against SHA256 values fixed in `install.ps1`, and then, elevated (one UAC
prompt, and Windows' own "trust this publisher" prompt for the driver), copies
`vdd_settings.xml` to `C:\VirtualDisplayDriver` if there is none and creates
the `Root\MttVDD` device with `nefconc install MttVDD.inf Root\MttVDD`, the way
the driver's own silent-install script does. x64 only. To remove it: Device
Manager > Display adapters > Virtual Display Driver > Uninstall device.

**How it differs from Parsec.** The driver reads a display count of 0 as 1, so
its display cannot be removed, only taken off the desktop. `armatak_vdd.exe`
therefore attaches the display for the run and detaches it when DCS exits
(as "Disconnect this display" in Windows' display settings does); if the
display was already on the desktop when it started, it leaves it there. It
sends no pings. If the display disappears it sends `RELOAD_DRIVER` down the
pipe. A hidden-screen size the driver does not list (it ships 1920x1080,
2560x1440 and 3840x2160) is added to `vdd_settings.xml` as a `<resolution>`
(the old file is kept as `vdd_settings.xml.armatak.bak`) followed by a reload.
If `armatak_vdd.exe` is killed, the display stays on the desktop above the
main monitor until the next run ends; `armatak_vdd.exe --detach` takes it off.

**Shipping it with the mod (next step).** The repository holds no driver
binaries. The MIT licence allows putting the signed release (`MttVDD.inf`,
`MttVDD.cat`, `MttVDD.dll`, `vdd_settings.xml`, unchanged so the signature
stays valid) in the mod zip, as long as its copyright and licence notice
("MIT License, Copyright (c) 2024 Virtual Display") goes with it; the same
holds for nefcon (MIT, Copyright (c) 2022-2025 Nefarius Software Solutions
e.U.). Then the installer would need no download.

## Capture inside DCS (experimental)

With `capture = 'ingame'` the gateway's DLL copies the picture of a cockpit
display from graphics memory inside DCS and hands it to ffmpeg, so the stream
needs no hidden screen, monitor setup or second display. It is the default in
DCS Video Downlink, where `tgp_video = { capture = 'ddagrab' }` captures the
screen instead. The full gateway has it off unless the settings say
`tgp_video = { capture = 'ingame' }`.

| Aircraft | What is copied | Checked in DCS |
|---|---|---|
| A-10C II, A-10C | right MFCD | yes |
| F/A-18C | right DDI | yes (Litening) |
| F-16C | right MFD, its sensor picture put under the symbols | yes (Litening) |
| AH-64D | the CPG's TEDAC, its sensor picture put under the symbols | yes |
| Ka-50, Ka-50 III | the Shkval | **no**: the name is from public sources |
| OH-58D | nothing: it is always captured from the screen | |

Checked means that in DCS 2.9.34, single player, the stream showed the pod page
correctly. Not tried: a server's integrity check, multiplayer, VR, a flown
sortie.

- Keep the pod page on the display named above. `viewport` does not apply: in
  the AH-64D it is always the CPG's TEDAC. The back seat has not been tried.
- F-16C and AH-64D: DCS draws the sensor picture apart from the symbols, and the
  gateway puts it under them (where they overlap, the brighter shows). If the
  stream has the symbols but no picture, capture the screen
  (`capture = 'ddagrab'`).
- F-16C: with another page (HSD, for one) on the right MFD, ATAK sees that
  page's symbols over the pod picture, which may be an old one. Keep the TGP
  page there.
- In an outside view (tried in the F-16C) the stream stays up but holds the
  last picture from the cockpit, and is live again when you go back.
- If the capture cannot start or fails, the gateway captures the screen instead
  (`ingame_fallback`) and the TGP tab says why. If no picture comes for 15 s
  (`ingame_wait_s`), it does the same only when the display is on a screen;
  otherwise it goes on waiting, and the tab says why. STOP STREAM then START
  STREAM tries inside DCS again, and so does a change of aircraft or a new
  mission.
- The screen capture needs the display exported to a screen, as for the full
  gateway: by the **DCS - TGP stream** shortcut (a hidden screen, with a virtual
  display driver), or by a monitor setup picked in DCS (the display is then on
  your own screens). Without either, a stream that has to come from the screen
  does not start, and the tab says the MFCD is not set up.
- The Ka-50 and Ka-50 III stream only with the capture inside DCS (their right
  MFCD is the map).
- It uses parts of DCS that are not documented, so a DCS update can end it (the
  screen is captured then), or at worst make DCS crash. If DCS starts crashing
  after an update, set `capture = 'ddagrab'`, which keeps the capture out of DCS.
  After a fault inside the capture it stays off until DCS restarts.
- Whether a server's integrity check accepts it is **not known**. The gateway
  does nothing to get round one.
- In one run each on a stationary F-16C, AH-64D and F/A-18C (25 fps stream),
  DCS ran 3 to 5 % fewer frames per second while streaming.
- `ingame_probe = true` saves the pictures it finds to
  `Saved Games\DCS\Logs\ArmaTAK-TGP-rt` and logs the names DCS asks for. Those
  pictures come from DCS: do not share or publish them.

| Key | Default | |
|---|---|---|
| `ingame_displays` | the types in the table above | per aircraft type, `{ targets, crop, under }`: the picture names tried (comma separated), the part sent (`{ x0, y0, x1, y1 }` from 0 to 1) and the sensor picture put beneath. Your entry for a type replaces the default one; `false` captures that type from the screen |
| `ingame_wait_s` | `15` | how long to wait for a picture before using the screen |
| `ingame_fallback` | `'ddagrab'` | screen capture used instead |
| `ingame_probe` | `false` | `true`: look for the pictures and log them (diagnostics) |
| `ingame_probe_s` | `15` | seconds from one saving of the pictures to the next |

The way to the picture comes from DCS Advanced Recording System (MIT, see
[THIRD-PARTY.md](../THIRD-PARTY.md)).

## Settings (`tgp_video`)

`region`, `viewport`, `aircraft`, `monitor`, `window_x` and `window_y` are about
the screen; capture inside DCS does not use them.

| Key | Default | |
|---|---|---|
| `enabled` | `true` | `false`: no TGP streaming (the tab says so) |
| `autostart` | `false` | `true`: stream on every spawn, no START STREAM needed |
| `ffmpeg` | `'auto'` | searches the usual install places, then PATH; or a full path |
| `url` | `'udp://239.255.17.40:17400'` | where ffmpeg sends (below) |
| `advertise_url` | `nil` | what ATAK opens, when it is not `url` |
| `region` | `'auto'` | read from the selected monitor setup; or `{ x, y, w, h }` in screen pixels |
| `viewport` | right MFCD; Apache TEDAC | viewport names tried for `'auto'` |
| `aspect` | `{ OH58D = 4 / 3 }` | the display's real width / height per aircraft type, when DCS stretches it over the exported rectangle; the stream is scaled back to it |
| `sensor_name` | `TGP`; OH-58D `MMS` | the feed's name in ATAK after the callsign |
| `aircraft` | `{}` | fixed region per aircraft type |
| `capture` | `'ddagrab'`; DCS Video Downlink `'ingame'` | `'ingame'` copies the display inside DCS ([above](#capture-inside-dcs-experimental)); `'ddagrab'` captures the screen; `'gfxcapture'` captures the DCS window (ffmpeg 8.1+; not the part past the screen edge); `'gdigrab'` for ffmpeg older than 6.1 (needs 100 % display scaling) |
| `window_exe` | `'DCS.exe'` | gfxcapture: which window |
| `priority` | `'normal'` | ffmpeg's process priority |
| `monitor` | `'auto'` | ddagrab output; `'auto'` finds the one holding the region |
| `window_x`, `window_y` | `0` | DCS window's top-left on the desktop, when not fullscreen at 0,0 |
| `fps`, `height`, `bitrate_k` | `25`, `480`, `1500` | |
| `encoder` | `'auto'` | tries `h264_nvenc`, `h264_amf`, `h264_qsv`, `libx264` in turn |
| `types` | A-10C II, A-10C, F/A-18C, F-16C, AH-64D, OH-58D, Ka-50, Ka-50 III | aircraft that stream |
| `ingame_only` | Ka-50, Ka-50 III | of those, the types that stream only with `capture = 'ingame'` |
| `sensor`, `sensor_fov` | `true`, `4` | `<sensor>` line of sight while the TGP owns the SPI; `sensor_fov` is the angle drawn when the pod's zoom cannot be read (below), and always in DCS Video Downlink |
| `klv` | `false` | put KLV metadata into a `udp://` or `srt://` (video lease) stream; the KLV MARKER button in the window overrides it (below) |
| `alias` | `'<callsign> TGP'` (OH-58D `MMS`) | name of the feed in ATAK |
| `mediamtx` | `nil` | publish to a MediaMTX server (below); sets `url` and `advertise_url` |
| `cloudtak` | `nil` | get a CloudTAK video lease with your own API token when you press START (below) |
| `hub_lease` | `true` | use the lease the server's gateway hub hands out, when it offers one; `false`: never |
| `extra_args` | `''` | extra ffmpeg output options (not a second `-vf`). They come after the gateway's encoder and timing options, so one you give here replaces the gateway's (`-muxdelay`, `-delay`, `-b:v` and so on). The output format and its flags (`-f`, `-flush_packets`, `-rtsp_transport`) come after yours and stay the gateway's |
| `mux_delay_s` | `0.1` | UDP and SRT: seconds the pictures are stamped ahead of the stream clock. ffmpeg's own value is 0.7, which most players show as 0.7 s of delay. `false` leaves it to ffmpeg; try that if a player stutters |
| `restart_s`, `probe_s` | `5`, `8` | seconds before a stopped stream is started again (1 at least); a stream that stops sooner than `probe_s` counts as one that did not start |

A stream that stops is started again by itself. With `encoder = 'auto'` one that
stops within `probe_s` is tried with the next encoder. When no encoder is left,
or the encoder has already run in this mission, the cause is usually a stream
server that is away or refuses the stream, so the gateway waits and tries
again: after 5 s, then 10, 20, 40 and from then on every 60 s. The TGP VIDEO
tab shows TRYING AGAIN with the reason, and keeps showing it during each try
until the stream has stayed up for `probe_s`. The stream comes back by itself
when the server does. STOP STREAM then START STREAM tries at once.

`probe_s` is 8 because ffmpeg waits 3 s for an SRT server that does not
answer before it stops, and SRT is how the gateway publishes to a MediaMTX
server or a video lease: such a try must not count as a stream. Until one
try has stopped at once the gateway cannot tell the two apart, so the tab
still shows STREAMING during the first round after START STREAM (about 3 s
for each encoder it tries: four with `encoder = 'auto'`), and during the
first restart of a stream that had been running (STARTING for `restart_s`,
then STREAMING for about 3 s). From then on it says TRYING AGAIN.
With your own `rtsp://` or `rtmp://` address ffmpeg may wait longer than
`probe_s` for a server that does not answer. Such a try counts as a short
stream: it is tried again every `restart_s`, and the tab shows STREAMING
during each try. None of this has been tried against a real server yet.

### Stream address

| `url` | What it is | ATAK |
|---|---|---|
| `udp://239.255.17.40:17400` | MPEG-TS multicast on the LAN, any number of viewers, no server | opens `udp://239.255.17.40:17400` |
| `udp://192.168.1.50:17400` | MPEG-TS straight to one EUD | opens `udp://192.168.1.50:17400` on that EUD |
| `rtsp://127.0.0.1:8554/hog11` + `advertise_url = 'rtsp://<this PC>:8554/hog11'` | push to an RTSP server such as MediaMTX on this PC (the same set-up ArmaTAK's UAV video uses); best over Wi-Fi and the WAN | opens the RTSP address |
| `srt://0.0.0.0:17400` + `advertise_url = 'srt://<this PC>:17400'` | SRT listener, one viewer | opens the SRT address |

`{unit}` in `url` or `advertise_url` is the player's DCS unit name (letters,
digits, `-` and `_` only), so one setting can give each jet its own path.

Give each jet on the same network its own port (or path). Multicast over
Wi-Fi drops packets at higher bitrates; use unicast or RTSP for a phone on
Wi-Fi.

### KLV metadata (look-point marker)

Press **KLV MARKER** on the TGP VIDEO tab of the composer window (Ctrl+Shift+D).
The choice is kept for later DCS starts in
`Saved Games\DCS\Config\ArmaTAK-TGP-klv.txt`, and a running stream restarts
with or without it. To set it in the settings file instead:

```lua
tgp_video = { klv = true }
```

A choice made with the button is used before the settings file. The stream then also carries MISB ST 0601 metadata, five packets a second, each sent
once with the time it was sampled: a mission ID that reads `DCS SIMULATION`,
the jet's position, altitude and heading, an identifier for this install (the
MIIS core identifier, kept in `Saved Games\DCS\Config\ArmaTAK-TGP-klv-id.txt`),
and, while the TGP owns the SPI (A-10C and A-10C II), the pod's angles, slant
range and the ground point at the centre of the picture. ATAK's manual says its
video player can mark that point on the map and lock on to it, for live **UDP**
streams with KLV; a video lease is watched over RTSP, so ATAK may not show the
marker there. The aim point works in the A-10C and A-10C II.

- `udp://` addresses (the default multicast, or unicast to one EUD) and
  `srt://` ones (a video lease, MediaMTX). Your own `rtsp://` or `rtmp://`
  address goes out without it.
- ffmpeg can't mux live KLV itself, so it sends to a port on this PC and the
  gateway's DLL adds the metadata and sends the stream on. For SRT a second
  ffmpeg takes it from the DLL and publishes it without encoding it again
  (its messages: `Logs\ArmaTAK-TGP-ffmpeg-klv.log`).
- A MediaMTX server must be new enough to pass KLV on (1.22.1, which
  CloudTAK's media-infra builds, does).
- What the gateway does not know is left out: the jet's pitch and roll, the
  pod's field of view and target width where the zoom cannot be read (see
  Limits), and the picture's corners. The pod's angles are still given from a
  level jet.
- Over `udp://` the metadata is asynchronous KLV, with no time stamp of the
  stream's (MISB ST 1402). If you restream that UDP with `ffmpeg -c copy`
  yourself, ffmpeg holds the video back; the gateway's own second ffmpeg for a
  video lease is given a stamp on this PC, which it takes off again.
- **Time** is UTC. `klv_misp_time = true` sends MISP time as the standard wants
  (29 s ahead of UTC, with the leap seconds beside it). Not yet tried with a
  viewer. The default, UTC, is not allowed by ST 0601.
- **Security marking:** none is sent unless you set all three, with two-letter
  country codes:

  `classifying_country` may also be `NATO`; an object country can't be yet.

  `object_countries = 'map'` names every country the mission's DCS map shows (for
  Caucasus: Georgia first, then Russia and the neighbours), so the country the
  pod looks at is among them, as ST 0102 asks. The lists are written from general
  knowledge of the maps. On a map the gateway has no list for, no marking is sent
  and the log says so. Codes you set yourself must include the country looked at.

  ```lua
  tgp_video = { klv = true,
      klv_security = { classification = 'UNCLASSIFIED', classifying_country = 'NATO', object_countries = 'map' } }
  ```

- The stream does not yet meet STANAG 4609. The byte layouts were checked
  against third-party copies of the MISB documents, not the official ones.
- Positions are in the same map frame as the jet's CoT.

### MediaMTX / CloudTAK video server

To reach ATAK, WinTAK and TABTAK users anywhere (and the Arma side through
ArmaTAK), publish to a MediaMTX server, such as the one CloudTAK runs for its
video leases. ffmpeg calls the server over SRT; viewers read RTSP from it.

```lua
tgp_video = {
    mediamtx = { host = 'video.example.com', path = '<lease path>' },
}
```

That is the same as

```lua
url = 'srt://video.example.com:8890?streamid=publish:<lease path>&latency=200000&mode=caller',
advertise_url = 'rtsp://video.example.com:8554/<lease path>',
```

| `mediamtx` key | Default | |
|---|---|---|
| `host` | | the server's name or address |
| `path` | | the stream path: a CloudTAK lease's path, or e.g. `'tgp-{unit}'` |
| `srt_port`, `rtsp_port` | `8890`, `8554` | |
| `latency_ms` | `200` | SRT latency |
| `publish_user`, `publish_pass` | none | the lease's publish login, when it has one (`streamid=publish:path:user:pass`) |
| `read_user`, `read_pass` | none | the lease's read login; goes into the advertised RTSP address |

CloudTAK by hand: create a video lease in CloudTAK (Videos > new lease) and
use its path. A lease is one stream, so give each jet its own lease. A plain
MediaMTX server that accepts any path can use `path = 'tgp-{unit}'` instead.

### Pasting a lease address in the TGP tab

The TGP VIDEO tab has a box for the pilot's own stream address, so a lease
made for them needs no edit of the settings file. Paste the lease's address
and press SAVE ADDRESS (Enter in the box, or START STREAM, saves it too):

- `rtsp://[user:pass@]host[:8554]/<lease path>`, as CloudTAK shows it, or
- `srt://host[:8890]?streamid=publish:<lease path>[:user:pass]`.

A login inside the address is the one for streaming (CloudTAK's stream
login). The Viewer login box takes the lease's read login as
`user:password`; ATAK needs it to watch a lease that has logins.

The address is checked before it is used (server name, port, path and
logins may only hold characters that are safe on ffmpeg's command line); a
refused paste changes nothing. It is saved in
`Saved Games\DCS\Config\ArmaTAK-TGP-address.txt`, one `key=value` per
line, and read (and checked again) at the next start; `ArmaTAK-SADL.lua` is
never rewritten. Other `mediamtx` keys in the settings, such as
`latency_ms`, still apply. A running stream restarts on the new address.
CLEAR deletes the file and returns to the order below. Passwords are shown
as `***` in the tab and left out of the log; the file holds them in plain
text, like the settings file does.

### CloudTAK lease, automatic

The gateway can get the lease itself when the pilot presses START STREAM, so
nobody creates leases or pastes paths. There are two ways, and both can be
set at once:

| | Who holds the CloudTAK token | Pilot sets |
|---|---|---|
| **Server hub** | the DCS server's gateway hub (`[video]` in `sadl-hub.toml`, [hub.md](hub.md#tgp-video-leases)) | nothing |
| **Own token** | each pilot, in `Config\ArmaTAK-SADL.lua` | `tgp_video.cloudtak` |

Order on START STREAM:

1. **The pilot's own address**. First one saved in the TGP tab (below),
   then one in the settings: a lease path in `mediamtx` (for example a
   permanent lease an admin made for a regular pilot) or a `url`. No lease
   is asked for.
2. **The hub's lease**, when the pilot is linked to a hub that offers one.
3. **The pilot's own token** (single player, a server without a hub, a hub
   without CloudTAK).
4. Otherwise the default LAN multicast address.
 The TGP tab shows which lease is in use, how long
it has left, and what went wrong if there is none.

Own token: in CloudTAK open *Settings > API Tokens*, create a token, and put
it in the settings once:

```lua
tgp_video = {
    cloudtak = { url = 'https://map.example.com', token = 'etl.eyJ...' },
}
```

On START the gateway asks `POST /api/video/lease` for a 24 hour lease named
after the player, streams to it and advertises its RTSP address in the jet's
CoT. The lease is kept in `Config\ArmaTAK-TGP-lease.json` and used again
(after asking CloudTAK that it still exists) until it has less than an hour
left, so ATAK keeps one address for the day; then a new one is asked for.
The request is made by Windows' own `curl.exe` in the background. The token
is never written to the log or put on a command line. Treat the settings
file like a password all the same: the token can do whatever your CloudTAK
login can.

| `cloudtak` key | Default | |
|---|---|---|
| `url` | | the CloudTAK server, `https://...` |
| `token` | | your CloudTAK API token |
| `hours` | `24` | lease length; CloudTAK allows a normal user up to 24 |
| `name` | `'DCS TGP {player}'` | the lease's name in CloudTAK |
| `secure` | `false` | separate publish and read logins on the lease |
| `channel`, `share`, `publish` | none, `false`, `false` | a TAK channel that may manage the lease / sees it in TAK Server's video list |
| `recording` | `false` | CloudTAK records the stream |
| `renew_min` | `60` | a kept lease with less than this many minutes left is replaced |
| `media_host` | the `url` host | the video (MediaMTX) host, when it differs |
| `curl` | `'curl.exe'` | or a full path |

The `mediamtx` keys `srt_port`, `rtsp_port` and `latency_ms` still apply to a
leased stream.

**Arma (ArmaTAK).** The Arma proxy of the jet carries the same stream on its
icon when the server's CBA setting *ArmaTAK > DCS > DCS TGP video URL
template* is the read address, e.g. `rtsp://video.example.com:8554/<lease path>`
(one jet) or `rtsp://video.example.com:8554/tgp-{dcsUnit}` (ArmaTAK's
`{dcsUnit}` is the same name as the gateway's `{unit}`). TABTAK shows
*Watch video* on the icon.

Check the stream from any PC: `ffplay -rtsp_transport tcp rtsp://video.example.com:8554/<lease path>`.

### Which client plays which address

With no lease and no address set, the stream is UDP multicast. A media server
(`mediamtx`, `cloudtak` or the hub's lease) is published to over SRT and
advertised as **RTSP**; so is your own `rtsp://` server. The gateway
advertises SRT only when you set an `srt://` address yourself.

| Address in the jet's CoT | ATAK | TABTAK video window | `ffplay` / VLC |
|---|---|---|---|
| `rtsp://` | yes | yes | yes |
| `udp://` multicast or unicast | yes, on the same LAN | not tested | yes |
| `srt://` | depends on the ATAK version | no | yes |

For viewers on TABTAK, or away from the LAN, use a media server.

A plain `srt://` URL with a `streamid=` also calls out (`mode=caller`);
without one it listens (`mode=listener`), as before.

## Limits

- Captured from the screen, the stream is only as good as the exported MFCD: its
  size sets the detail.
- The field of view follows the pod's zoom in the A-10C (Litening), F/A-18C
  (Litening, ATFLIR) and F-16C (Litening, Sniper FLIR), with the pod page on
  the right display. It goes into the map cone and the KLV. With another
  display picked (DISPLAY), the page is looked for there: it can take about
  15 s, and this is not yet tried in DCS. **Full gateway only:** DCS Video
  Downlink does not read the zoom, so its cone is always `sensor_fov` and its
  KLV has no field of view or target width.
- AH-64D, front seat with the TADS as the sight: the view is unknown until you
  first press the field of view switch (W, M, N or Z). In the back seat it is
  never known.
- Where the angle is not known (those, the OH-58D, a pod page on a display
  other than the right one that was not picked with DISPLAY) the cone uses
  `sensor_fov` and the KLV leaves the field of view out.
- With the gateway hub, the PPLI reaches ATAK through the hub, but the video does
  not: `url` / `advertise_url` must be reachable from the EUD (RTSP server on
  the WAN, or a VPN). A CloudTAK lease (above) is such a server.
- A lease that runs out while streaming is replaced when the stream next
  restarts; ATAK then gets the new address with the jet's next PPLI.
- AH-64D: `TEDAC` is the CPG's; in the pilot seat set
  `viewport = { ['AH-64D_BLK_II'] = { 'RIGHT_MFCD' } }` and put the TADS
  video on the right MPD. This is for the screen: where capture inside DCS is
  on, set `capture = 'ddagrab'` as well.
- OH-58D (not yet flown with the stream): the right MFD (`RIGHT_MFCD`) is streamed, so put the
  mast mounted sight on it. The Kiowa's MFDs are 4:3 and DCS stretches them
  over the square export; the stream is scaled back to 4:3 (`aspect`). For
  the left seat's MFD set `viewport = { OH58D = { 'LEFT_MFCD' } }` and export
  `LEFT_MFCD` in your own monitor setup. No sight line is drawn on the map:
  the gateway does not read where the sight looks.
