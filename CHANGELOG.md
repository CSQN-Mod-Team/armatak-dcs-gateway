# Changelog

What changed in each release, newest first. Full notes, install steps and
checksums are on the [Releases page](https://github.com/CSQN-Mod-Team/armatak-dcs-gateway/releases).

Add a line under "Unreleased" in the same pull request as the change. At
release time, rename "Unreleased" to the new version and date.

## Unreleased

- TGP VIDEO tab: a DISPLAY button picks which of the jet's displays is
  streamed, for cockpits set up differently. Remembered per aircraft and seat.
  With screen capture, a display your monitor setup does not export is not
  streamed: the usual one is, and the tab says so.
  The map cone and the KLV follow the pod's zoom on the picked display too
  (not yet tried in DCS). Uninstalling removes the picks.
- Multicrew: the second crew member of a two-seat aircraft can stream from
  their own PC. Their feed is a contact of its own in ATAK
  (`<callsign> CPG`, `RIO`, `WSO`), so both can stream at once. A 9-line sent
  to that contact reaches the jet through the first seat's gateway. Not yet
  tried with two PCs.
- The gateway now carries the Microsoft Visual C++ runtime it needs, so a
  missing or old one on your PC cannot stop it loading.
- **The pod video can be copied from the cockpit display inside DCS**, with no
  hidden screen (`tgp_video = { capture = 'ingame' }`, experimental;
  docs/tgp-video.md). Off in the full gateway, on by default in DCS Video
  Downlink from 1.1.0.
- **The jet's direction arrow in ATAK now points from true north.** It was
  measured from DCS's map grid, so it was off by up to about 5 degrees near
  Gudauta (28 December logs, Caucasus). Positions were right. Not yet compared
  in ATAK.
- **Pod video KLV is closer to STANAG 4609 / MISB ST 0601** (not compliant
  yet). Each packet is sent once with the time it was sampled, and carries a
  `DCS SIMULATION` mission ID and an identifier for the install. A security
  marking (`klv_security`, whose object countries can follow the DCS map) and MISP time (`klv_misp_time`) can be set. Pitch,
  roll and the field of view are no longer sent as made-up values.
- **The map cone and the KLV follow the pod's zoom** in the A-10C, F/A-18C and
  F-16C, with the pod page on the right display, instead of a fixed 4 degrees.
  In the AH-64D front seat they follow the TADS view after the first press of
  the field of view switch. The KLV also gets the target width. Not yet
  checked in flight.
- A new setup file for pilots that needs no Open Mod Manager,
  `setup\DCS-Data-Gateway-Pilot-Setup.cmd`: double-click it and it downloads the
  newest release, checks its signature and installs, updates or removes the
  gateway. It will not install over a copy that Open Mod Manager put there.
  Not yet tried by a pilot.
- Each release, of the gateway and of DCS Video Downlink, now also carries an
  Open Mod Manager package (`.ozp`) and a setup file, to download from the
  release page (docs/omm.md).
- Security: ffmpeg's log could hold the stream password when the video server
  did not answer. It is now taken out before the log is written, and out of the
  logs already on your PC when DCS next loads the gateway. Delete any copy of
  that log you have shared, or change the password.
- `install.ps1 -Uninstall` now removes the saved stream address, the lease, the
  KLV MARKER choice and ffmpeg's logs. Installing over an old version keeps
  them.
- TGP VIDEO tab: pressing Enter in the stream address box saves it, and
  START STREAM saves a pasted address first. If that address cannot be used,
  the tab says why and the stream does not start.
- **A setup tool for hub hosts on Windows**, `hub\Setup-Hub.cmd` in the
  release zip: double-click it, answer where the DCS server is and what address
  people connect to, and it installs the hub, writes its settings with a new
  token, makes the certificate and a start shortcut, and can open Windows
  Firewall (docs/hub.md). Not yet used with a real dedicated server.
- Hub: when it refuses a 9-line sender or an ATAK/WinTAK connection because of
  the address, the log now says so and names the setting to change. It names
  one address a minute for each port and counts the rest. By default it still takes only this PC and
  private networks; the setup tool now says that too.
- **Security: the pod stream now stops when you leave a mission.** It started
  again a few seconds after the mission ended and kept sending from the menus,
  whatever was on that part of the screen, until DCS closed. It also stops on
  the slot screen and for spectators. With an earlier version, press STOP
  STREAM before you leave a mission.

## Video Downlink 1.1.0 - 2027-01-02 (prerelease)

- **Security: the pod stream stops when you leave a mission.** In 1.0.x it
  started again from the menus and sent whatever was on that part of the screen
  until DCS closed. With 1.0.x, press STOP STREAM before you leave a mission.
- **No hidden screen needed** in the A-10C II, A-10C, F/A-18C, F-16C and AH-64D:
  the pod picture is copied from the cockpit display inside DCS (experimental),
  with no virtual screen driver, monitor setup or shortcut. ffmpeg is still
  needed. The screen is captured as before in the OH-58D, when no picture can be
  copied, and with `tgp_video = { capture = 'ddagrab' }`.
  - Checked in DCS 2.9.34, single player: A-10C II, A-10C, F/A-18C and F-16C
    (Litening), and the AH-64D's TEDAC.
  - Not tried: a multiplayer server's integrity check, VR, a flown sortie.
- The TGP VIDEO tab says when ffmpeg is not installed, instead of pointing at
  the monitor setup.
- **Ka-50 and Ka-50 III** (Shkval): added from public information and not
  tested. They stream only with the capture inside DCS.
- Closing the window takes the keyboard off the stream address boxes, and a
  CloudTAK lease of an hour or less is used, not asked for again at once.
- The mod now carries the Microsoft Visual C++ runtime it needs, so a missing
  or old one on your PC cannot stop it loading.
- Known issue: the jet's direction arrow in ATAK can be off by up to about 5
  degrees (near Gudauta, Caucasus). Positions are right.
- KLV: each packet is sent once with its sample time, under the mission ID
  `DCS SIMULATION`, with no made-up pitch, roll or field of view. A security
  marking (`klv_security`; `object_countries = 'map'` names every country the
  DCS map shows) and MISP time (`klv_misp_time`) can be set.
- The TGP VIDEO tab says when `Config\ArmaTAK-SADL.lua` has a mistake and when
  a viewer login was not saved, and no longer asks for the desktop shortcut
  before you take a slot.
- The release also carries `DCS-Video-Downlink-Setup.cmd` and an Open Mod
  Manager package (`.ozp`).
- The live pod zoom listed under Unreleased is in the full gateway only.

## Video Downlink 1.0.1 - 2027-01-01 (prerelease)

- The stream password, uninstall and Enter / START STREAM changes listed under
  Unreleased.
- Releases can be checked with `Check-Download.ps1` (video/README.md).

## Video Downlink 1.0.0 - 2027-01-01 (prerelease)

- **DCS Video Downlink**, a video-only edition with its own releases: the pod
  video to ATAK and nothing else. Nothing is written into the jet, and it takes
  no messages (video/README.md).

## 0.9.1 - 2026-12-27 (prerelease)

- Pod video: a KLV MARKER button on the TGP VIDEO tab (or `tgp_video = { klv =
  true }`) puts KLV metadata (MISB 0601) into a `udp://` stream or a video lease
  (`srt://`), so that ATAK can mark the point the pod looks at. Off at first.
  Tested off Windows with ffmpeg, a MediaMTX server and a separate KLV reader;
  not yet in DCS or ATAK.
- A setup file for pilots, `setup\DCS-Data-Gateway-Setup.cmd`: double-click it
  and it gets Open Mod Manager ready with your DCS folder and the gateway's
  download address, so that you only press Download and Install (docs/omm.md).
  Tried with the real Open Mod Manager in test folders, not yet by a pilot.

## 0.9.0 - 2026-12-26 (prerelease)

- Hub video leases belong to the pilot (their DCS account), not the jet. A
  pilot keeps one address across jets, and the next pilot in a jet gets their
  own lease instead of the last pilot's. Leases are named after the player
  by default. Leases kept by an older hub are not handed out again.
- Pilots can install and update the gateway with Open Mod Manager from
  `https://omm.clearedhot.ca` (docs/omm.md).
- User manual: calls the gateway DCS Data Gateway. Pilots now install, update and
  remove it with Open Mod Manager. `install.ps1` stays for DCS servers and as
  the other way.
- New HELP tab (Ctrl+Shift+D) and a Start menu entry, "DCS Data Gateway help":
  - Report a bug: saves a zip with the logs and a picture of DCS, without
    passwords, server names or your Windows user name, and opens a filled-in
    GitHub issue. Nothing is sent unless you submit it.
  - Updates: looks for a new version once a day, installs a signed one when you
    press Update now and DCS is closed, and can go back to the version before.
  - Installed with Open Mod Manager: bug reports work the same, but updates
    come from Open Mod Manager, and the window says so.
- TGP video: the first run of `Start-DCS-TGP.cmd` puts the "DCS - TGP stream"
  shortcut on the desktop, for installs through Open Mod Manager, which only
  copies files. Delete it and it stays deleted. Removing the mod through Open
  Mod Manager leaves the shortcut behind: delete it by hand. The first-run
  shortcut has not been tried with an Open Mod Manager install yet.
- On your first flight after installing, a small message at the top of the
  screen says the gateway is ready and which keys open it. It is shown once.
  `composer = { welcome = false }` turns it off.
- TGP video: the "DCS - TGP stream" shortcut now sets up what is missing. It
  finds DCS in any Steam library, asks for `DCS.exe` if it still cannot find
  it, and offers to install a missing virtual display driver or ffmpeg with
  winget, only after a Yes. It no longer fails on a PC with no D: drive. Error
  messages no longer point Open Mod Manager installs to `install.ps1`. A real
  install through the question has not been tried yet.
- The gateway is now under the GNU General Public License, version 3
  (`LICENSE`).
- Helicopter 9-lines: line 3 is read as kilometres from a battle position
  too, not only from a keyhole, and the Apache shows it in km
  (`3 DIST 5.0 KM`). 9-lines through ArmaTAK need the ArmaTAK build with the
  same change. Not yet flown.
- Composer: the 9-line's distance box asks for km when the 9-line goes to an
  Apache and nm for the jets. A distance already typed is converted when you
  pick another recipient.
- The log now names what made the gateway slow. A gateway tick of 50 ms or more, long enough to show as a stutter in the game, writes a `slow tick` line with its length, the part of the gateway it was in and the slowest single call. `slow_tick_ms` sets the limit; 0 turns the line off.
- A slow gateway no longer holds the game back for long. The gateway runs inside the game's frame, so after a slow tick it now waits until its share of the game's time is back under 5 % (a 100 ms tick: the next one comes 2 s later; never more than 5 s). `frame_share` sets the share; 0 turns the wait off.
- TGP video: the hidden screen can come from the open-source Virtual Display
  Driver (MIT) as well as Parsec's adapter; `install.ps1 -InstallOpenDriver`
  installs it, `"driver"` in `launcher-settings.json` picks one. Tested
  on one PC, not yet flown.
- The gateway is now called DCS Data Gateway, and its server hub the DCS Data
  Gateway hub. Folders, file names and settings are unchanged.

## 0.8.1 - 2026-12-24 (prerelease)

Use it with the ArmaTAK builds released with 0.8.0; there is no new ArmaTAK
build.

- TGP VIDEO tab: paste the `rtsp://` address of your video lease and press
  SAVE ADDRESS, instead of editing the settings file. It is checked, kept in
  its own file (`Config\ArmaTAK-TGP-address.txt`), used before any other
  address, and CLEAR removes it. Passwords are masked in the tab.
- The hub, the DCS server and the TAK Server can each run on a different
  machine: the DCS server's hook connects out to the hub over TLS
  (`server_hook.remote`). `install.ps1 -ServerOnly` sets up a DCS server that
  does not run the hub.
- OH-58D: the mast mounted sight video streams like a targeting pod (right
  MFD, scaled back to its 4:3 shape). Not yet flown.
- Releases are signed. `Install-Release.ps1` checks that a downloaded zip is
  genuine before it installs it.
- A jet shows on TAK maps as the aircraft it is (type and airframe name), not
  always as an A-10. `cot_output.type` still overrides it.
- Hub: jets' positions are dated by the hub's clock, and a jet leaves the map
  at once when its pilot leaves or changes slot.
- Removing a server copy, or a copy in another Saved Games folder, no longer
  deletes the desktop shortcut of the main install.
- Clearer TAK Server setup steps, with what each log message means.
- A-10C: on DCS 2.9.34 the log wrongly said a JTAC's position was not in the
  jet (`in SADL store false, id -2, on TAD false`) although the symbol was on
  the TAD. The check now finds it and says how (`found by urn`).
- The log now says what the gateway costs the game. Once a minute
  `ArmaTAK-SADL.log` gets a line like `tick time: gateway mean 41 us, max
  310 us, 300 ticks; composer mean 12 us, max 900 us, 240 ticks`: how long the
  gateway's own work took, in microseconds, by a new clock in the DLL (see the
  README, "Every `link_stats_s`"). No figures from the game yet.
- Hub on Windows: a click in the hub's console window can no longer stop the
  hub. In the classic console a click starts a text selection and the window
  takes no output until Enter is pressed; the hub's next log line then
  waited, and every jet and JTAC with it. The hub now writes its log from a
  thread of its own, and switches mouse selection off in its window while it
  runs (`docs/hub.md`, "The hub's window on Windows"). Ctrl+C still stops a
  hub whose window takes no output. The freeze and the fix were shown with
  the hub's output going to a pipe that nobody reads; switching selection off
  and back on was run in a real Windows console. Not yet seen on a server.
- Less work inside the game. A 9-line no longer makes DCS hand over the whole
  mission again each time one arrives (in a large mission that is megabytes of
  it): the mission's date and map, and the Apache's datalink ids, are read
  once per mission and kept. The TGP VIDEO tab no longer reads the monitor
  setup from disk every time it refreshes. Not measured in a flight.
- DCS server: no more half-second freeze every five seconds while the hub is
  not running. The server hook's connection to a hub on the same machine or
  the LAN no longer waits for an answer. (A hub on another machine, reached
  with `url` in `Config\ArmaTAK-SADL-hub.lua`, was never affected.) Not yet
  run on a DCS server.
- TGP video arrives sooner. Over UDP, and over SRT straight to a viewer, a
  player that follows the stream clock (VLC and most others) showed the
  picture about 0.6 s late; that is gone. NVIDIA encoding no longer holds two
  frames back, and Intel Quick Sync no longer holds four. Through a stream
  server only the encoder part is expected to show. The 0.6 s was measured
  with ffmpeg; the two encoder settings come from ffmpeg's source and were
  not tried on either card. Not yet flown. If a player stutters, set
  `tgp_video = { mux_delay_s = false }`. An encoder or timing option of your
  own in `extra_args` (`-b:v`, `-g`, `-muxdelay` and the like) now replaces
  the gateway's.
- Hub: a pilot who flies without the gateway no longer gets the pairing line
  in chat every 30 seconds for the whole mission. It is sent again after 30 s,
  then at twice the wait each time, up to every ten minutes. A link that drops
  still gets a new line at once. Shown in the hub's tests, not yet seen on a
  DCS server.
- TGP video keeps trying when the stream server is away. Until now a server
  that was gone for a few seconds ended the stream for the rest of the
  mission ("no encoder worked"). Now the gateway waits 5 s, then 10, 20, 40
  and from then on 60 s between tries, the TGP VIDEO tab shows TRYING AGAIN
  with the reason (also during each try, until the stream has stayed up for
  8 s), and the stream comes back by itself. A stream now counts as started
  after 8 s, not 4 (`probe_s`): ffmpeg waits 3 s for a server that does not
  answer. Not yet flown, and not tried against a real stream server.
- Logs are rotated inside DCS now. When DCS starts, an `ArmaTAK-SADL.log`
  or a server's `ArmaTAK-SADL-hub.log` that is over 5 MB is kept as `.log.1`
  and a new one is begun. Until now this silently did nothing in the game, so
  the logs grew without end. Not yet run in DCS.
- TGP VIDEO tab: the answer to SAVE ADDRESS and CLEAR has two lines of its
  own under the buttons. Beside the buttons, the end of a longer answer was
  cut off, as in `Saved. It is used from now on, and after a re`. Not yet
  seen in DCS.
- STOP STREAM asks ffmpeg to finish (the `q` key) instead of killing it, and
  the game does not wait for it. ffmpeg has 10 s to close the encoder and the
  screen capture; it normally takes about 1 s, and after 10 s it is ended as
  before. On an NVIDIA PC the graphics driver logged an error (`nvlddmkm` 153)
  at about 5 in 100 of the old stops, and DCS crashed once with the same
  error. In DCS, 102 stops the new way gave no such error.

## 0.8.0 - 2026-12-22 (prerelease)

Use it with the ArmaTAK builds released with it, standard or cTab.

- One map placement for Arma and DCS, applied both ways, from the mission's
  `SRS_A3_Map.hpp` (#45).
- 9-lines from Arma take the target height from the DCS terrain; altitudes are
  converted between MSL and HAE (#30, #59).
- 9-line headings use the theatre's magnetic variation for the mission date (#62).
- A 9-line is no longer rejected because a PC's clock is wrong (#57), and one
  forwarded by several ArmaTAK clients reaches the jet once (#58).
- Direct mode sends the SPI to the JTACs that send (#60).
- Hub: jet list for ArmaTAK's stand-in aircraft (#44), TAK Server as a JTAC
  input and output (#48), client certificates on the EUD port (#61).
- The user manual opens inside DCS (#39).
- A point keeps its label when its id is long (#46).
- Each WILCO/CANTCO chat reply has its own id again; on Windows they all had
  the same one (#64).
- One-command test suite (#47) and contract tests with ArmaTAK (#63).

## 0.7.1 - 2026-12-22 (prerelease)

- WILCO/CANTCO now reaches JTACs behind a home router: the hub answers on the
  port the 9-line came from (#38). Needs the matching ArmaTAK build.
- The JTAC gets a message when a 9-line is not delivered, not in the cockpit,
  cancelled or never answered (ArmaTAK side).

## 0.7.0 - 2026-12-22 (prerelease)

First packaged build.

- 9-line line 3 is read as nautical miles after a point IP (#37).
- Hub and hooks hardened: forged pairing lines, stalled or flooding
  connections and malformed messages are refused; logs rotate (#34).
- TGP video: START STREAM can get a CloudTAK video address by itself (#36);
  one-click launcher and TGP VIDEO tab (#33, #35); pod video to ATAK (#31).
- SADL hub for multiplayer over the internet (#23, #29).

Earlier work (A-10C SADL injection, composer, Link 16 marker, Apache IDM,
CoT input and output) was not released as a package; see the merged pull
requests.
