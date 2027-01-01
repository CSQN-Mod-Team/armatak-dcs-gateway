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
  does this.

Aircraft: A-10C II, A-10C, F/A-18C, F-16C, AH-64D and OH-58D.

## Install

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

## Updates and removal

This edition has no updater: get a newer zip from the releases page and run
`install.ps1` again. To remove it: `.\install.ps1 -Uninstall`.

Licence: GPL-3.0, see `LICENSE`.
