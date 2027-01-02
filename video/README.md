# DCS Video Downlink

Your targeting pod picture on ATAK, from DCS World. This is the video-only
edition of [DCS Data Gateway](https://github.com/CSQN-Mod-Team/armatak-dcs-gateway).

It streams the pod video, and does nothing else:

- Nothing is written into your jet. No 9-lines, no datalink markers, no JTAC
  window, no hub, and nothing listens on the network. The DLL of this edition is
  built without the code that writes into the jet.
- While a stream is running it sends your jet's position to ATAK with the video
  link on it, so that you can tap the jet to watch. In the A-10C II it also sends
  the pod's line of sight while the pod owns the SPI. When the stream stops, so
  does this. If you set up a TAK Server (below), the same goes there too.

Aircraft: A-10C II, A-10C, F/A-18C, F-16C, AH-64D and OH-58D.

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
file (put it in your channel's `Library` folder). Or by hand:

1. Close DCS and unzip this release.
2. In that folder, run PowerShell:
   `powershell -ExecutionPolicy Bypass -File .\install.ps1`
3. Say yes if it offers to install the virtual screen driver and ffmpeg.

If the full gateway is installed, the script stops. Add `-ReplaceGateway` to
swap it for this edition. Installing the full gateway later swaps it back. Your
video settings are kept both ways. If you installed the full gateway with Open
Mod Manager, uninstall it there first.

## Use

1. Start DCS with the **DCS - TGP stream** desktop shortcut.
2. In the cockpit press **Ctrl+Shift+D**, then **START STREAM**.
3. In ATAK, tap your jet and pick its video, or open the Video tool.

Keep the TGP page on the right MFCD / DDI / MFD (AH-64D: the CPG's TEDAC).

Out of the box the video and the position go out as multicast, for ATAK on your
own network. To reach people elsewhere, paste the address of your CloudTAK video
lease in the window and press SAVE ADDRESS (Enter or START STREAM saves it too), or set `tgp_video` (and, for the
position, `cot_output`) in `Saved Games\DCS\Config\ArmaTAK-SADL.lua`. The file's
comments explain the keys; the sections about 9-lines and the hub do nothing in
this edition. Leases handed out by a server's hub are not available here.

A CloudTAK login can also sit in its own file, so that the window gets the
video lease by itself: `Saved Games\DCS\Config\ArmaTAK-TGP-cloudtak.lua` with
`cloudtak = { url = 'https://map.example.com', token = '...' }`. Whoever has the
token can act as its CloudTAK account, so use an account without admin rights.
Every pilot gets a lease of their own, with one account or many.

## Send your jet to a TAK Server

Everyone connected to your TAK Server can then tap your jet and watch, wherever
they are. The video itself still comes from your video server (a CloudTAK lease,
say), so set its address in the window as above.

1. Ask your server admin for your own client certificate (`.p12`), the
   server's CA file (`truststore.p12`), the server's name and its TLS port.
2. Copy `ArmaTAK-TAK-server.example.lua` (in `Saved Games\DCS\Mods\tech\ArmaTAK-SADL` once installed) to
   `Saved Games\DCS\Config\ArmaTAK-TAK-server.lua` and fill in the server.
3. Put the two files in `Saved Games\DCS\Config\ArmaTAK-TAK\`, named
   `client.p12` and `truststore.p12`. If the certificate's password is not
   `atakatak`, write it in `password.txt` there.
4. Restart DCS and press **START STREAM**. The window says whether the server
   is connected.

Who sees what:

- The TAK Server gives your jet to everyone who shares a group with your
  certificate. For everyone to see it, the admin puts it in the group they are
  all in.
- The video link goes with the jet, **including the login for watching**, if
  your lease has one. Anyone who sees the jet can open the stream.
  `send_viewer_login = false` keeps it out. The password for publishing is
  never sent.
- The connection is TLS with your certificate, out only. Anyone with
  `client.p12` and its password can connect as you, so keep them on your PC.
  While you stream, Windows holds the certificate's key in your user account;
  it is removed again when the stream ends.

## Updates and removal

This edition has no updater: get a newer zip from the releases page and run
`install.ps1` again, which keeps your saved stream address. To remove it:
`.\install.ps1 -Uninstall`, which also removes the saved address, the lease and
ffmpeg's logs, and the TAK Server file and
certificate folder. It keeps your settings file `Config\ArmaTAK-SADL.lua`; delete that
yourself if you wrote a password or token in it.

If you installed with Open Mod Manager, uninstalling there leaves
`ArmaTAK-TAK-server.lua`, the `ArmaTAK-TAK` folder and any
`ArmaTAK-TGP-cloudtak.lua`: delete them yourself.

Licence: GPL-3.0, see `LICENSE`.
