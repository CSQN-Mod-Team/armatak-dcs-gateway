# DCS Video Downlink

Your targeting pod picture on ATAK, from DCS World. This is the video-only
edition of [DCS Data Gateway](https://github.com/CSQN-Mod-Team/armatak-dcs-gateway).

It streams the pod video, and does nothing else:

- Nothing is written into your jet. No 9-lines, no datalink markers, no JTAC
  window, no hub, and nothing listens on the network. The DLL of this edition is
  built without the code that writes into the jet.
- While a stream is running it sends your jet's position to ATAK with the video
  link on it, so that you can tap the jet to watch. In the A-10C and A-10C II it
  also sends the pod's line of sight while the pod owns the SPI; ATAK draws it 4
  degrees wide, because this edition does not read the pod's zoom. With **KLV
  MARKER** on, the video then also carries the point the pod looks at. When the
  stream stops, so does this.

Aircraft: A-10C II, A-10C, F/A-18C, F-16C, AH-64D and OH-58D. The Ka-50 and
Ka-50 III (Shkval) are included but not tested.

## Check your download

Releases are signed. Download the zip, its `.sig.json` and `Check-Download.ps1`
from the [release page](https://github.com/CSQN-Mod-Team/armatak-dcs-gateway/releases)
into one folder, and run there:

    powershell -ExecutionPolicy Bypass -File .\Check-Download.ps1 DCS-Video-Downlink-v<version>.zip

It says `GENUINE` or `NOT VERIFIED`. Use the script from the release page, not
the copy inside a zip you have not checked yet. The release key's fingerprint is
`C7AB-773F-E7A8-0F9B` (spare `35D7-B0B3-2C3A-C61C`).

## Install

The release page has `DCS-Video-Downlink-Setup.cmd`: double-click it and it
downloads the newest release, checks its signature and installs it, and later
updates or removes it. It also has a package for Open Mod Manager, the `.ozp`
file (put it in your channel's `Library` folder). That only copies files: if
your PC has no ffmpeg, install it with `winget install Gyan.FFmpeg`. Or by hand:

1. Close DCS and unzip this release.
2. In that folder, run PowerShell:
   `powershell -ExecutionPolicy Bypass -File .\install.ps1`
3. Say yes if it offers to install ffmpeg. The virtual screen driver it also
   offers is only for the hidden screen (below).

If the full gateway is installed, the script stops. Add `-ReplaceGateway` to
swap it for this edition. Installing the full gateway later swaps it back. Your
video settings are kept both ways. If you installed the full gateway with Open
Mod Manager, uninstall it there first.

## Use

1. Start DCS as usual (OH-58D: with the **DCS - TGP stream** desktop shortcut,
   see below).
2. In the cockpit press **Ctrl+Shift+D**, then **START STREAM**.
3. In ATAK, tap your jet and pick its video, or open the Video tool.

Keep the TGP page on the right MFCD / DDI / MFD (AH-64D: the CPG's TEDAC;
OH-58D: the mast mounted sight on the right MFD). If your cockpit is set up
differently, press **DISPLAY** in the window until it names the display you
use; the video changes a moment after your last press. The choice is kept for
that aircraft and seat. In an outside view the video
holds the last picture from the cockpit until you go back. In the F-16C another
page on that MFD shows over the pod picture, which may be an old one.

**Two-seat aircraft:** each crew member who wants to stream installs this on
their own PC and presses START STREAM there. The second seat shows in ATAK as a
contact of its own (`<callsign> CPG`, for example), so the two feeds do not
overwrite each other. This has not yet been tried with two PCs.

Out of the box the video and the position go out as multicast, for ATAK on your
own network. To reach people elsewhere, paste the address of your CloudTAK video
lease in the window and press SAVE ADDRESS (Enter or START STREAM saves it too), or set `tgp_video` (and, for the
position, `cot_output`) in `Saved Games\DCS\Config\ArmaTAK-SADL.lua`. The file's
comments explain the keys; the sections about 9-lines and the hub do nothing in
this edition. Leases handed out by a server's hub are not available here.

## No hidden screen

In the A-10C II, A-10C, F/A-18C, F-16C and AH-64D the picture is copied from the
cockpit display inside DCS (experimental). It needs no virtual screen, monitor
setup or shortcut, only ffmpeg.

- Checked in DCS 2.9.34, single player: A-10C II, A-10C, F/A-18C and F-16C
  (Litening), and the AH-64D's TEDAC.
- Ka-50 and Ka-50 III: the Shkval's name comes from public sources, and neither
  has been tried. They stream only this way, not from the screen.
- Not tried: a multiplayer server's integrity check, VR, a flown sortie.

To do this the gateway hooks into DCS's drawing and reads the display's picture
from graphics memory. That uses parts of DCS that are not documented, so a DCS
update can stop it, or at worst make DCS crash, and whether a server's integrity
check accepts it is not known. To capture the screen instead (if DCS starts
crashing, or the stream shows symbols but no sensor picture), set
`tgp_video = { capture = 'ddagrab' }` in
`Saved Games\DCS\Config\ArmaTAK-SADL.lua`.

## When the screen is still used

The OH-58D is always captured from the screen. So are the other aircraft (not
the Ka-50) if copying inside DCS fails, or if no picture has come after 15
seconds and the display is on a screen; the window then says why. With the
display on no screen, the gateway goes on waiting for the picture inside DCS.
To put the display on a screen:

- Start DCS with the **DCS - TGP stream** desktop shortcut. It puts the display
  on a hidden virtual screen and puts your settings back when DCS exits. This
  needs the virtual screen driver the installer offers (Parsec's, or the
  open-source Virtual Display Driver). After an Open Mod Manager install, run
  `Saved Games\DCS\Mods\tech\ArmaTAK-SADL\Start-DCS-TGP.cmd` once to get the
  shortcut.
- Or pick a DCS monitor setup that exports the display (Options > System >
  Monitors), such as **ArmaTAK TGP**, which `install.ps1` and the setup file put
  there. This needs no driver, and you see the display on your own screen.

Without either, a stream that has to come from the screen does not start, and
the window says why.

## Updates and removal

This edition has no updater: get a newer zip from the releases page and run
`install.ps1` again, which keeps your saved stream address. To remove it, run
in that folder:

    powershell -ExecutionPolicy Bypass -File .\install.ps1 -Uninstall

That also removes the saved address, the lease, the KLV MARKER and DISPLAY
choices and ffmpeg's logs. It keeps your settings file `Config\ArmaTAK-SADL.lua`; delete that yourself if you wrote a
password or token in it.

Licence: GPL-3.0, see `LICENSE`.
