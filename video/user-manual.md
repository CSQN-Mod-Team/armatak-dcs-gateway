# DCS Video Downlink user manual

For version 1.1.0 · Jan 2, 2027

[The PDF](user-manual.pdf) is the same manual with its pictures.

DCS Video Downlink shows your targeting pod picture in ATAK while you fly DCS World, so a JTAC can watch what your pod sees.

## How it works

*Diagram, see the PDF: the pod picture goes from your cockpit display to ATAK. The video goes to one of the last two places. You choose which.*

Your PC\
Pod page · in your cockpit\
Video Downlink · copies the display\
ffmpeg · makes the video\
Your network · ATAK on the same Wi-Fi\
Video server · ATAK anywhere online

While you stream, the program also sends your jet’s position, so that people on your network can tap the jet to watch. In the A-10C and A-10C II it adds the direction the pod looks, while the pod is your SPI. All of this stops when you stop the stream.

It does nothing else. It writes nothing into your jet, takes no messages from anyone and has no 9-lines. For those, use the full [DCS Data Gateway](https://github.com/CSQN-Mod-Team/armatak-dcs-gateway) instead. Install one of the two, not both.

## Aircraft

Viewers see whatever is on the display below, so keep the pod page there while you stream. In the F-16C, any other page shows on top of the pod picture, which may be old. The F-15E and AV-8B send the pod’s own picture. White hot or black hot does not change it.

| Aircraft | Display that is streamed | How the picture is taken | Checked in DCS |
| --- | --- | --- | --- |
| A-10C II | Right MFCD | Copied inside DCS | Yes |
| A-10C | Right MFCD | Copied inside DCS | Yes |
| F/A-18C | Right DDI | Copied inside DCS | Yes, with the Litening pod |
| F-16C | Right MFD | Copied inside DCS | Yes, with the Litening pod |
| AH-64D | The TEDAC, from the front (CPG) seat, with TADS as the sight | Copied inside DCS | Yes |
| F-15E and AV-8B | The pod’s own picture, without symbols | Copied inside DCS | Not yet |
| Ka-50 and Ka-50 III | Shkval | Copied inside DCS | Not yet |
| OH-58D | Right MFD, with the mast mounted sight on it | [Hidden screen](#the-hidden-screen) | Not yet |

Version 1.1.0 does not support other aircraft yet, such as the F-14 and JF-17.

## Install

Each pilot who streams installs the program on their own PC. People who only watch install nothing. DCS must have been started at least once.

1. Close DCS.
2. On the [releases page](https://github.com/CSQN-Mod-Team/armatak-dcs-gateway/releases), find the newest release named **DCS Video Downlink**. Download `DCS-Video-Downlink-Setup.cmd` from it and double-click the file. If your browser or Windows warns you about it, choose **Keep**, **Run**, or **More info** and then **Run anyway**.
3. Check that the window shows your DCS folder, leave both boxes ticked and press **Install**. Windows may ask for permission.

The setup file downloads the newest version and installs it only if our signature on it is genuine. It also installs ffmpeg, the free program that makes the video. You always need it.

If you have the full DCS Data Gateway, the setup file asks before it replaces it. Your video settings are kept. If Open Mod Manager installed it, uninstall it there first.

### Other ways to install

- **Open Mod Manager:** close DCS. If you have this program or the full gateway already, remove it first, the same way you installed it. Download the `.ozp` file from the same release. Put it in the `Library` folder of the channel that targets your `Saved Games\DCS` folder. Select it on the Local Library tab and press Install. Then open PowerShell and run `winget install Gyan.FFmpeg`, unless you already have ffmpeg.
- **By hand:** download `DCS-Video-Downlink-v1.1.0.zip`, not the source code, and follow its [README](https://github.com/CSQN-Mod-Team/armatak-dcs-gateway/blob/main/video/README.md). If your DCS folder is not `Saved Games\DCS`, add `-SavedGames` and its full path to the command. The README also shows how to check our signature. Only the setup file does that for you.

## Stream your pod

1. Start DCS as usual and take a slot. In the OH-58D, start with the [hidden screen](#the-hidden-screen) instead.
2. Put the pod page on the display in the table above. In the F-15E and AV-8B, open it on one of your displays and leave it there.
3. Press **Ctrl+Shift+D**. The DCS VIDEO DOWNLINK window opens.
4. Press **START STREAM**. The status changes to STARTING, then to STREAMING with a running time. If it still says STARTING after 15 seconds, the window says why.
5. Press Ctrl+Shift+D again to close the window. The stream keeps running.
6. Press **STOP STREAM** in the window when you are done. If you leave it on, it stops when you leave the jet and starts again by itself in your next slot or mission, also on another server, until you quit DCS.

The window also shows the video’s address, and what to fix if something is missing.

**Before you fly on a server:** to copy the display, the program hooks into parts of DCS that are not documented. Nobody has tested whether a server’s integrity check accepts it. If you are not sure, ask the server’s host first, or turn the copying off as shown under [The hidden screen](#the-hidden-screen). Once you have pressed START STREAM it stays loaded until you quit DCS, so restart DCS before you join, and leave `autostart` off.

## Watch in ATAK

On the same network as the pilot there is nothing to set. Tap the jet and pick its video, or open the Video tool and choose the entry named after the jet with TGP at the end. For the OH-58D it ends in MMS.

The jet is on the map only while it streams. For the A-10C and A-10C II, ATAK also draws where the pod looks, always 4 degrees wide.

- **Two pilots on one network:** give each their own port, or their videos mix. One of them adds `tgp_video = { url = 'udp://239.255.17.40:17401' }` to the [settings file](#settings).
- **The jet or its video does not arrive over Wi-Fi:** some Wi-Fi blocks or drops this kind of traffic (multicast). The pilot sets `tgp_video = { url = 'udp://<phone IP>:17400' }`, and the video goes to that one phone. If the jet still does not show there, add `udp://<phone IP>:17400` in ATAK’s Video tool by hand.
- **Aim point:** press **KLV MARKER** in the window to put the jet’s position and the pod’s aim point into the video, for a marker in ATAK or WinTAK. The aim point works in the A-10C and A-10C II, while the pod is the SPI. Other aircraft do not send it yet. With a video server, WinTAK has shown the marker, but ATAK may not.

*Picture, see the PDF: an A-10C II targeting pod page with its green symbols, as the viewer sees it*

One frame of the stream from an A-10C II, copied inside DCS.

## Reach people on other networks

You need a video server that you and your viewers can both reach. CloudTAK has one, and hands out addresses on it as video leases. Each pilot needs their own.

1. Ask your CloudTAK admin for a permanent video lease. If it has logins, ask for both: one to stream and one to watch. The address looks like `rtsp://<video server>:8554/<lease path>`.
2. Press Ctrl+Shift+D and paste the address into the box under YOUR OWN STREAM ADDRESS. If pasting does not work, type it.
3. Press **START STREAM**. This also saves the address for later flights. If you are already streaming, press **SAVE ADDRESS** instead. Once the running time passes 10 seconds, the server is taking the video.
4. Send your viewers the address privately, but never the one with the stream login in it: see **Logins** below. They add it in ATAK’s Video tool.

If the window says `Not saved`, it also says why. **CLEAR** removes the saved address. The video then goes to the address in your settings file, or to your own network if there is none.

- **Logins:** if the lease has logins, fill in both boxes before you press START STREAM, SAVE ADDRESS or Enter. Paste the address that has the stream login in it, and type the viewer login as `user:password` in the Viewer login box. Send your viewers the address with the viewer login in it, like `rtsp://<user>:<password>@<video server>:8554/<lease path>`. Never send them the stream login.
- **No jet on their map:** only the video goes to the video server. Your jet’s position stays on your own network, unless KLV MARKER is on. Then the video carries it on every flight.
- **Keep it private:** anyone with the address can watch a lease that has no login. The saved address is plain text in `Saved Games\DCS\Config\ArmaTAK-TGP-address.txt`, with any password in it. Everyone on your own network, or on a VPN you are connected to, also gets the viewers’ address, with the viewer login in it.

## The hidden screen

The program can also film the display on a second screen that exists only inside Windows. Use this in the OH-58D, and in the other jets when the window says that capture inside DCS is not working. The Ka-50, F-15E and AV-8B cannot use it.

1. Quit DCS and start it with the **DCS - TGP stream** shortcut on your desktop. If you do not have it, as after an Open Mod Manager install, double-click `Saved Games\DCS\Mods\tech\ArmaTAK-SADL\Start-DCS-TGP.cmd`. That starts DCS the same way and makes the shortcut.
2. If it offers to install Parsec’s display driver or ffmpeg, press **Yes**. If it asks for `DCS.exe`, choose the one in the `bin-mt` folder of DCS World. If it says that the hidden screen did not come up, press **No**, restart Windows and try again.
3. Stream as above.

The shortcut changes DCS’s display settings for that run and puts them back when DCS closes. After a crash, start DCS with the shortcut again to put them back.

The shortcut alone does not turn off the copying inside DCS: the program still tries that first. To use only the hidden screen, in every jet, add this line at the end of the [settings file](#settings), restart DCS and always start with the shortcut:

```
tgp_video = { capture = 'ddagrab' }
```

If you use another video setting, such as `url`, put both in this one line. In your slot, read the MFCD line in the window before you press START STREAM. If it says “copied inside DCS”, the setting did not work.

## Settings

Most people never need these. The settings are in `Saved Games\DCS\Config\ArmaTAK-SADL.lua`. Restart DCS after a change. If you have no such file, copy `ArmaTAK-SADL.example.lua` from `Saved Games\DCS\Mods\tech\ArmaTAK-SADL` to the `Config` folder and rename it to `ArmaTAK-SADL.lua`.

Open the file with Notepad and add your lines at the very end. Put all video settings in one `tgp_video` line, because only the last one counts. For example: `tgp_video = { height = 640, bitrate_k = 3000 }`. If the settings file has a mistake, the window names the line, and none of your settings count until you fix it.

| Setting | Default | What it does |
| --- | --- | --- |
| `height`, `fps`, `bitrate_k` | 480, 25, 1500 | Picture height, frames per second and network load in kbit/s |
| `autostart` | `false` | Starts the stream by itself when you take a slot. After STOP STREAM it stays off until you press START STREAM or restart DCS |
| `url` | `'udp://239.255.17.40:17400'` | Where the video goes when no address is saved in the window |
| `capture` | `'ingame'` | `'ddagrab'` films the hidden screen instead |
| `klv` | `false` | Adds the aim point data. Once you have used the KLV MARKER button, its choice counts instead |

To start and stop with a key, add `composer = { tgp_hotkey = 'Ctrl+Shift+V' }`.

## Update and remove

The program does not look for updates by itself. Close DCS before you do either.

- **Update:** run the setup file again. It gets the newest version and keeps your saved address and settings. By hand, install the newer zip the same way as before. In Open Mod Manager, uninstall the old version, then install the newer `.ozp`.
- **Remove:** run the setup file and press **Remove**. By hand, run `powershell -ExecutionPolicy Bypass -File .\install.ps1 -Uninstall` in the folder of the unzipped release. Both also delete your saved address. In Open Mod Manager, press Uninstall. Then delete the shortcut yourself, and the files in `Saved Games\DCS\Config` whose names start with `ArmaTAK-TGP`.

Your settings file, ffmpeg, the display driver and the logs stay. Delete the settings file if it has a password or token in it. The logs name your video server.

## If something goes wrong

| What you see | What to do |
| --- | --- |
| The window does not open | Restart DCS after installing. Then look for errors in `Saved Games\DCS\Logs\DCS-Video-Downlink.log` and `dcs.log` |
| ON - WAITING | Take a slot in an aircraft from the table above |
| Waiting for the display picture inside DCS | Power up the display, put the pod page on it and stay in the cockpit view. In the AH-64D, sit in the front seat |
| FAILED | No video goes out. Find the lines below that word in this table |
| Capture inside DCS is not working | Press STOP STREAM, then START STREAM. If the line says “until DCS restarts”, restart DCS. If it keeps coming back, for example after a DCS update, [use the hidden screen](#the-hidden-screen) |
| ffmpeg did not start, or ffmpeg: Not in the usual places | Run `winget install Gyan.FFmpeg` in PowerShell, then press STOP STREAM and START STREAM. Without winget, unzip ffmpeg from gyan.dev into `C:\ffmpeg` |
| MFCD: not set up | In the OH-58D, quit DCS and start it with the DCS - TGP stream shortcut. In the other jets, see “Capture inside DCS is not working”. If that line is not there, your settings file says to film the screen: start DCS with the shortcut, or take `capture`, `region`, `viewport`, `aircraft` and `monitor` out of the file |
| TRYING AGAIN | With a video server: it is away or refuses the stream. Check the address, your connection and the lease. Your network must let the video out on UDP port 8890. On your own network: read `Logs\ArmaTAK-TGP-ffmpeg.log`. The program keeps trying |
| The video shows symbols but no sensor picture | In the AH-64D, choose TADS as the sight. Otherwise turn off the copying inside DCS, as shown under [The hidden screen](#the-hidden-screen) |
| The video stands still | Go back to the cockpit view. In an outside view, and probably on the F10 map, the video holds the last cockpit picture |
| The jet is not on the ATAK map | People on other networks see the video but never the jet. On your own network, check that the stream runs, then see “The jet or its video does not arrive over Wi-Fi” under [Watch in ATAK](#watch-in-atak) |
| The jet is on the map, but its video is black or breaks up | Turn off any VPN on the PC. If that does not help, send the video straight to the phone, as shown under [Watch in ATAK](#watch-in-atak) |

To report a problem, open an issue on [GitHub](https://github.com/CSQN-Mod-Team/armatak-dcs-gateway/issues) and attach `DCS-Video-Downlink.log` and `ArmaTAK-TGP-ffmpeg.log`. Issues are public, so take out server names, addresses, lease paths and user names first.

## Known limits

Copying the display inside DCS is new in 1.1.0 and experimental. It was checked in single player on DCS 2.9.34. It cost 3 to 5 % of the frame rate on the test PC, in three parked jets. A DCS update can stop it, or at worst make DCS crash. Until we release a fix, turn the copying off as shown under [The hidden screen](#the-hidden-screen).

Known issue: the jet’s arrow in ATAK can point up to about 5 degrees off. Its position is right.

Not tested yet, as of 2 January 2027:

- Any stream from the OH-58D, Ka-50, F-15E or AV-8B, and the hidden screen outside the A-10C II.
- Version 1.1.0 with a server’s integrity check, in VR, on a real sortie, or watched in ATAK.
- The setup file or the Open Mod Manager package, used by a pilot.
- A Windows user name with accented or non-Latin letters.
