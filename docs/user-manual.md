# DCS Data Gateway user manual

Dec 26, 2026

DCS Data Gateway puts a JTAC’s 9-line on the datalink pages of a DCS jet, and sends the jet’s position and targeting pod video back to the JTAC.

This manual is for version 0.9.1. Before version 0.9.0, the gateway was called the ArmaTAK or SADL gateway. Folders, files and the Open Mod Manager package still have those names.

## At a glance

A JTAC can send from ATAK or WinTAK, from Arma 3 with ArmaTAK, or from a window inside DCS. The gateway runs on the pilot’s PC and passes the 9-line to the jet in the form that jet can display.

*Diagram: Three JTAC senders feed one gateway on the pilot PC, which feeds four jets. Position, video and answers go back to the JTAC. (How a 9-line reaches the jet, and what comes back.)*

One gateway takes any JTAC sender to any of the four jets\
ATAK or WinTAK · 9-line to the jet’s contact\
Arma 3 with ArmaTAK · 9-line to a proxy aircraft\
Composer inside DCS · Ctrl+Shift+D\
DCS Data Gateway · on the pilot’s PC\
A-10C II · Text and target on the TAD\
AH-64D · Three texts and a point\
F/A-18C · Yellow track on the SA page\
F-16C · Yellow track on the HSD\
Back to the JTAC: position, answers, and SPI or pod video when the pilot sends them

| Jet | Datalink | What the pilot sees | Answer to the JTAC |
| --- | --- | --- | --- |
| A-10C II | SADL | The 9-line as text, and the target on the TAD as a mission assignment | WILCO or CANTCO from the jet |
| AH-64D | IDM | Three text messages, and a target or threat point on the TSD | Delivered or rejected |
| F/A-18C | Link 16 | A yellow track at the target on the SA page | Delivered or rejected |
| F-16C | Link 16 | A yellow track at the target on the HSD | Delivered or rejected |

In the other direction, the JTAC sees the jet’s position, its SPI while the A-10C II is transmitting one, and its targeting pod video if the pilot starts the stream.

Where to start:

- **Pilots:** Install, then Pilots. Read Targeting pod video if you want to stream.
- **JTACs:** go straight to JTACs. ATAK and WinTAK users install nothing.
- **Server hosts:** read Server hosts if your JTACs and pilots are not all on one local network.

## Install

Install DCS Data Gateway with Open Mod Manager (OMM), a free program that also updates and removes it. Every pilot installs the mod on their own PC. So does a JTAC who sends from the window inside DCS. ATAK and WinTAK users need nothing extra.

A DCS server that runs with the hub is set up from the release zip instead; see Server hosts.

If you ever installed the gateway with `install.ps1`, remove that copy first; see Move over from install.ps1 below.

### Install with the setup file

The setup file gets OMM ready for you. Start DCS once before you use it, so that your DCS folder in Saved Games exists.

1. **Download the file.** Open [DCS-Data-Gateway-Setup.cmd](https://github.com/CSQN-Mod-Team/armatak-dcs-gateway/blob/main/setup/DCS-Data-Gateway-Setup.cmd) on GitHub and press the **Download raw file** button.
2. **Run it.** Close DCS, double-click the file and press OK. Windows may warn you about a file from the internet. It is plain text, so you can open it in Notepad first to read what it does.
3. **Download the gateway.** OMM opens by itself. On the Network Library tab, press Query. Select `ArmaTAK-DCS-Gateway` and press Download.
4. **Install it.** On the Local Library tab, select it and press Install.

The file downloads OMM into `Documents\Open Mod Manager`, points it at your DCS folder, adds the gateway’s download address and puts an “Open Mod Manager” shortcut on your desktop. It needs no administrator rights and changes nothing in your DCS folders. If you have more than one DCS folder, it asks which one to use.

If you already use OMM for that DCS folder, it keeps your set-up and only adds the address if it is missing. If your OMM is a portable copy outside `Documents\Open Mod Manager`, start OMM before you run the file, and close it when the file asks.

If the file does not work for you, use the steps below instead.

### Set up Open Mod Manager by hand

Skip this if you used the setup file. If you already use OMM, add the repository in step 4 to a channel that targets your `Saved Games\DCS` folder, then go on to step 5.

1. **Get OMM.** On its [releases page](https://github.com/iquercorb/OpenModMan/releases/latest), download the file ending in `x64_setup.exe` and run it. It is not signed, so Windows may warn you.
2. **Make a hub.** In OMM, choose File > New > Mod Hub. Name it DCS and pick a folder outside your DCS folders, such as Documents.
3. **Make a channel.** Say Yes when OMM offers to add one. Set its target to `C:\Users\<you>\Saved Games\DCS`, not the folder where DCS is installed. Leave the library and backup folders as they are.
4. **Add the gateway’s repository.** Choose Channel > Add Repository and press Next. Set the base address to `https://omm.clearedhot.ca`, leave the name as `default` and press Next. When it says the repository is valid, press Finish.
5. **Download the gateway.** Close DCS. On the Network Library tab, press Query. Select `ArmaTAK-DCS-Gateway` and press Download.
6. **Install it.** On the Local Library tab, select it and press Install.

OMM does not check the gateway’s release signature. It only checks that the download matches the repository’s list.

### Check the install

1. Start DCS and take a slot in a supported jet.
2. Press **Ctrl+Shift+D**. The gateway window opens. Its title is DCS DATA GATEWAY.
3. Open `Saved Games\DCS\Logs\ArmaTAK-SADL.log`. A working install shows `armatak_sadl 0.9.1 loaded`, then your unit’s name after `player unit:`.

On your first flight, a small “DCS Data Gateway is ready” message also shows at the top of the screen for 15 seconds. It shows only once.

&#91;image: A small message at the top of the cockpit view: DCS Data Gateway is ready, press Ctrl+Shift+D to open it\]

The message on your first flight.

The mod has been tested on DCS 2.9.30 to 2.9.34. After a DCS update, check the log before you rely on it.

### Update or remove it

Close DCS first. If DCS crashed while you were using the pod video shortcut, put its display settings back before you go on; see Stream in flight.

- **Update:** choose Channel > Query Repositories, then download the newer version on the Network Library tab. Select it on the Local Library tab and press Install. The download removes the old version, so the gateway is missing until you press Install.
- **Remove:** on the Local Library tab, select the gateway and press Uninstall. If you have the “DCS - TGP stream” desktop shortcut, delete it by hand, because OMM leaves it behind.

OMM never changes your settings file, `Saved Games\DCS\Config\ArmaTAK-SADL.lua`.

When you remove the gateway, OMM also leaves two small notes in that folder, `ArmaTAK-TGP-shortcut.txt` and `ArmaTAK-SADL-welcome.txt`. They do no harm. If you install again later, delete them first to get the shortcut and the first-flight message again.

### Move over from install.ps1

Remove the old copy before you install with OMM. Otherwise OMM treats the old files as originals and puts them back when you remove the gateway.

1. Close DCS.
2. Open PowerShell in the unzipped release folder you installed from, and run the line below. If you no longer have the folder, unzip the release again. If you installed with `-SavedGames`, add the same option here.

```
powershell -ExecutionPolicy Bypass -File install.ps1 -Uninstall
```

3. Install with OMM as above. Your settings are kept.

This also removes the “DCS - TGP stream” desktop shortcut. If you stream pod video, get a new one by running `Start-DCS-TGP.cmd` once; see Set up once under Targeting pod video. From then on, update with OMM only.

### Install from the release zip

Use this for a DCS server, or if you do not want OMM. Do not use both ways on one PC: to change from OMM to the zip, uninstall the gateway in OMM first.

1. Close DCS.
2. Download the gateway zip from the [releases page](https://github.com/CSQN-Mod-Team/armatak-dcs-gateway/releases). Right-click it, choose Properties, tick **Unblock**, then unzip it.
3. Open PowerShell in the unzipped folder and run:

```
powershell -ExecutionPolicy Bypass -File install.ps1
```

4. Read what the installer reports about DCS, the virtual display driver and ffmpeg. The last two are only needed for targeting pod video.
5. Start DCS and follow Check the install above.

If you work from the source code instead of a release, run `build.cmd` before step 3. It needs the Visual Studio C++ build tools.

The installer keeps an existing settings file, so you can run it again to update. Changes take effect the next time DCS starts.

| Option | Use it when |
| --- | --- |
| `-SavedGames "<path>"` | Your DCS Saved Games folder is not in the usual place |
| `-DcsExe "<path>\bin-mt\DCS.exe"` | The installer cannot find DCS |
| `-NoShortcut` | You do not want the “DCS - TGP stream” desktop shortcut or the Start menu entry |
| `-InstallOpenDriver` | You want the open-source driver for pod video instead of Parsec’s, and have neither yet |
| `-ServerOnly` | You are setting up a DCS server whose hub runs on another machine; see Server hosts |
| `-Uninstall` | You want to remove the mod; your settings file stays |

To update a zip install and check the release signature, close DCS and download two files into the same folder: the gateway zip and the file with the same name ending in `.sig.json`. Do not unzip anything. Then open PowerShell and run:

```
powershell -ExecutionPolicy Bypass -File "$env:USERPROFILE\Saved Games\DCS\Mods\tech\ArmaTAK-SADL\Install-Release.ps1" "<path to the zip>"
```

It says `Genuine: DCS Data Gateway` and the version, then installs it. If you update from 0.8.1, it says `Genuine: ArmaTAK DCS gateway` that one time. If it says `NOT INSTALLED`, the zip is damaged or did not come from us: download it again, and ask before you install it another way. Add `-CheckOnly` to check without installing. It also refuses a release older than the one you have, unless you add `-AllowOlder`. The other options above work too, except `-InstallOpenDriver`, `-Uninstall` and `-ServerOnly`.

The check is part of the mod from version 0.8.1 on, so it cannot check your first install or an update from an older version. For those, use the numbered steps above. An OMM install does not include it. Your settings file is kept either way.

### Update from the HELP tab

From version 0.9.0, a zip install can update itself. This does not work for an OMM install: update that in OMM.

1. Press **Ctrl+Shift+D**, open the **HELP** tab and press **UPDATES**. A window opens outside DCS. You can also open it from the Windows Start menu, as DCS Data Gateway help.
2. Press **Update now**. If it is greyed out, press **Check now** first.
3. Quit DCS and leave the window open. It installs by itself once DCS is closed.

It installs only a signed release and keeps your settings. If a new version gives you trouble, press **Go back** in the same window to return to the one before.

The gateway looks for a new version at most once a day, when DCS starts. The tab reads HELP (!) when there is news. You can turn the check off in the window.

## Pilots

Fly as normal with the datalink on. The gateway needs no action in the cockpit until a 9-line arrives.

### A-10C II

1. Power up the SADL and select the TAD page.
2. When a 9-line arrives, the TAD shows NEW TASKING and the target appears as a mission assignment.
3. Open the MSG page to read the 9-line text.
4. On the TAD, press WILCO (OSB 19) to accept or CNTCO (OSB 7) to refuse. The JTAC gets your answer.
5. To show the JTAC where you are looking, set your SPI and turn SPI on at OSB 6.

&#91;image: A-10C II TAD page with a NEW TASKING banner, WILCO on the left and CNTCO in red on the right\]

A new 9-line on the TAD. WILCO is on the left, CNTCO is in red on the right, and SPI is at the top right.

&#91;image: A-10C II MSG page listing the nine lines of a received 9-line\]

The same kind of 9-line as text on the MSG page.

A JTAC who uses ATAK or WinTAK also appears on your TAD as a friendly ground symbol.

### AH-64D

1. The EUFD shows DL MESSAGE when a 9-line arrives, and TGT/THRT for the point.
2. Open the MSG REC page. The 9-line comes as three messages of four lines each, titled `9L 1/3 T50`, `9L 2/3 T50` and `9L 3/3 T50`.
3. The number at the end of the title is the target point. Find that point on the TSD.

&#91;image: Apache cockpit displays: the message page with lines 5 to 8 of a 9-line on the left, the TSD map on the right\]

Left: one of the three messages, with lines 5 to 8. Right: the TSD, where the target point is drawn.

Line 3 shows the distance in kilometres, for example `3 DIST 5.0 KM`.

Points start at T50 and count down to T41, then start again at T50, so an old point is overwritten after ten new ones. If the target description names an air defence system, the point uses the matching threat symbol. It has no threat ring. The sender field is blank. The Apache sends no WILCO, so answer by radio.

### F/A-18C and F-16C

1. Power up Link 16 and wait about 15 seconds. The gateway cannot send a marker until the jet has sent its first position report.
2. Open the SA page (Hornet) or the HSD (Viper).
3. A yellow track with no movement appears at the target. On the HSD it reads `00` below the symbol.

&#91;image: Hornet SA page with two yellow track symbols left of centre\]

Hornet SA page with the targets of two 9-lines, in yellow.

&#91;image: Viper HSD with yellow square track symbols near the top, each with 00 below it\]

Viper HSD from a test run. The markers are the yellow squares with 00 below them.

The marker stays for 15 minutes. These jets have no page for the 9-line text, so take the 9-line by radio and use the marker to find the target. They cannot send WILCO.

## JTACs

There are three ways to send. Pick the one that matches where you are working.

| You use | Setup | Reaches |
| --- | --- | --- |
| ATAK-MIL or WinTAK | Same local network as the pilot, or a connection to the server’s hub | Any supported jet with the mod |
| Arma 3 with ArmaTAK | One addon setting, plus a proxy aircraft in the mission | The DCS jet the proxy stands for |
| The composer inside DCS | The mod on your PC and on the pilot’s, both on the same side | Any supported jet on your side |

### ATAK-MIL or WinTAK

1. Join the same network as the pilot’s PC. The jet appears on your map as a contact under its mission callsign, such as Hog 1-1.
2. Build the 9-line in the ATAK 9-line tool.
3. Send it to the jet’s contact. Do not broadcast it: in multiplayer the gateway ignores a 9-line that names no aircraft.
4. The answer comes back as a chat message from the jet, for example `Hog 1-1: WILCO after 4 s`. A refused 9-line comes back with the reason.

&#91;image: Two ATAK phone screens showing a target on the map beside the completed lines of a 9-line\]

A 9-line in ATAK on a phone, scrolled to lines 1 to 6 (top) and 5 to 9 (bottom).

The distance in line 3 is in nautical miles for a jet. For a helicopter munition the gateway reads it as kilometres, from a battle position (BP) or a keyhole.

The same 9-line sent twice within 30 seconds is used once.

WinTAK on the same PC as DCS can hold port 6969, which stops the gateway listening. The log then shows `bind failed (10013)`. Close WinTAK, or follow the port 4349 setting under Settings.

### Arma 3 with ArmaTAK

First install the ArmaTAK build that matches the gateway: close Arma and replace your `@armatak` folder with the one in the release zip. It needs 64-bit Windows. Which version each PC needs, under Server hosts, lists the files.

1. In Arma, open Options, Addon Options, ArmaTAK, and find the DCS World gateway settings.
2. Turn on **Send 9-lines to DCS**. It is off by default.
3. Set **Gateway address**. For a server with a hub, use the server’s address. For a pilot on another PC on your network, use that PC’s address, set `listen_host = '0.0.0.0'` in the pilot’s settings file, and allow UDP 17201 through your own firewall. For DCS on the same PC, leave it as it is. Keep the port at 17200.
4. In the mission, give the aircraft that stands for the DCS jet its DCS unit name:

```
this setVariable ["armatak_dcsUnit", "Hog11", true];
this setVariable ["armatak_dcsCallsign", "HOG 11", true];
```

5. Connect your phone or tablet to ArmaTAK. The aircraft appears as a contact. Send the 9-line to it.

The unit name must match the DCS mission editor exactly. The callsign is optional. Your phone must be able to reach the Arma PC on TCP 17100 and up, one port per aircraft, so allow Arma through Windows Firewall. Setting changes apply the next time you connect the phone.

If the Arma and DCS maps do not line up, a map placement moves positions between them, both ways. The server host sets it once on the hub; see Map placement. Without a hub, copy the mission’s `SRS_A3_Map.hpp` beside your settings file and add `placement = 'SRS_A3_Map.hpp'` to the settings. With no placement, positions are used unchanged.

With a hub, the Arma server can create the stand-in aircraft itself, so you can skip step 4. Run ArmaTAK on the Arma server, turn on **Create DCS aircraft from the gateway**, and set the hub address below it. Each jet with the mod linked then gets a hidden stand-in that follows it and leaves with it.

ArmaTAK also sends these to the jet’s contact:

- **Chat** appears as text in an A-10C II or AH-64D. Hornets and Vipers refuse it.
- **Point markers** appear in the jet, and deleting the marker removes the point where the jet allows it.

The jet’s SPI shows on your TAK device and the Arma map as the callsign followed by SPI, while the pilot is sending it.

### The composer inside DCS

1. Press **Ctrl+Shift+D** to open the window, and stay on the DATALINK tab.
2. Choose the jet with **TO < >**. Press REFRESH if it is missing.
3. Choose the message type.
4. Fill in TARGET. It takes `N42 10.000 E042 30.000`, decimal degrees, degrees minutes seconds, or MGRS. MAP CENTRE copies the centre of your view, and PICK copies an F10 mark or a jet’s SPI.
5. Fill in the other lines and press **SEND**. A 9-line’s distance (line 3) is in km for an Apache and in nautical miles for the jets. The label shows which, and a distance already typed is converted when you choose another recipient.
6. Watch the board at the bottom. It shows SENT, DELIVERED, then WILCO or CANTCO from an A-10C II, or REJECTED with a reason.

&#91;image: The DCS DATA GATEWAY window on the DATALINK tab, with a 9-line for an Apache, its distance in km, and a board showing it as delivered\]

A 9-line to an Apache, with the distance in km. The board shows it was delivered.

| Type | A-10C II | AH-64D | F/A-18C, F-16C |
| --- | --- | --- | --- |
| 9-LINE | Text and mission assignment | Three texts and a point | Yellow track |
| TGT/MSN | Mission assignment | Three texts and a point | Yellow track |
| TEXT | Yes | Yes | Rejected |
| POINT | Experimental | Target point | Yellow track |
| APACHE PT | No | Any target, threat, friendly or neutral point | No |

The composer uses hidden DCS chat, so it needs no ports or addresses. Picking F10 marks needs a change on the server, described under Server hosts.

The same window has a **MANUAL** tab with this manual as text. **OPEN PDF WITH PICTURES** opens the full version outside DCS.

The **HELP** tab reports a bug or updates a zip install; see Report a bug under Troubleshooting, and Update from the HELP tab under Install.

&#91;image: The HELP tab with the REPORT A BUG and UPDATES buttons and the installed version, 0.9.0\]

The HELP tab on an Open Mod Manager install. It sends you to OMM for new versions.

### If your 9-line gets no answer

*Diagram: A 9-line is checked for age, addressee and a working datalink before it is shown in the jet. Each failed check has its own result. (The checks on the pilot's PC. If you hear nothing back, the address is the first thing to check.)*

A 9-line must pass three checks to reach the cockpit\
9-line arrives at the gateway\
Is it under two minutes old?\
Is it addressed to this jet?\
Is the jet’s datalink working?\
The jet shows it\
Rejected as stale, and the JTAC is told\
Ignored, with a line in the pilot’s log\
Rejected, and the JTAC gets the reason\
A-10C II only: WILCO or CANTCO goes back\
Yes\
Yes\
Yes\
No\
No\
No

When you send through a server hub with ArmaTAK, you get a chat message if something goes wrong:

| You read | What it means | What to do |
| --- | --- | --- |
| NOT DELIVERED | The hub found no such jet | Check that the proxy aircraft has the exact DCS unit name, and that the pilot is in the slot |
| NOT IN THE COCKPIT | The pilot’s mod is not linked to the hub. The jet only got an F10 mark and text | Ask the pilot to check their mod, and pass the 9-line by radio |
| REJECTED | The jet or the hub refused it | Read the reason in the message |
| CANCELLED | The pilot changed slot or left | Send it to the new jet |
| NO ANSWER | No WILCO or CANTCO within 10 to 15 minutes | Call the pilot by radio. Only the A-10C II can answer from the cockpit |

If you get no message at all, the 9-line did not reach the hub. ATAK and WinTAK users connected straight to the hub get similar messages with slightly different wording.

## Targeting pod video

The gateway can stream what your targeting pod display shows, so a JTAC can watch it in ATAK or in TABTAK, ArmaTAK’s tablet. It works by moving that cockpit display onto a hidden second screen and recording it there.

Streaming supports the A-10C II, A-10C, F/A-18C, F-16C, AH-64D and OH-58D. Only the A-10C II has been proven in the jet so far.

*Diagram: The pod page goes to a hidden screen, ffmpeg records it, and the video goes to the local network or to a video server. (The video goes to one of the two destinations, set in the pilot's settings file.)*

The JTAC sees a copy of the pilot’s pod display\
All on the pilot’s PC\
Pod page · right display\
Hidden screen · virtual display\
ffmpeg · START STREAM\
Local network · JTAC on the same Wi-Fi\
Video server · JTAC anywhere online

### Set up once

1. Close DCS, open `Saved Games\DCS\Mods\tech\ArmaTAK-SADL` and double-click `Start-DCS-TGP.cmd`.
2. If a box asks for `DCS.exe`, choose the one in the `bin-mt` folder of your DCS World folder. It only asks when it cannot find DCS, and it remembers your answer.
3. If it offers to install Parsec’s display driver or ffmpeg, press **Yes**. The driver provides the hidden screen, and ffmpeg records it. Yes also accepts their licence terms. Windows may ask for permission.

DCS then starts, and a “DCS - TGP stream” shortcut is on your desktop. Use the shortcut from then on.

If you pressed No, you can install them yourself in PowerShell with `winget install Parsec.ParsecVDD` and `winget install Gyan.FFmpeg`. It offers the driver again next time, but not ffmpeg.

If you installed from the release zip, `install.ps1` already made the shortcut and offered to install both. Start with the shortcut.

The shortcut is made only once, so it stays gone if you delete it. To get it back, delete `Saved Games\DCS\Config\ArmaTAK-TGP-shortcut.txt` and run `Start-DCS-TGP.cmd` again.

The open-source [Virtual Display Driver](https://github.com/VirtualDrivers/Virtual-Display-Driver) can provide the hidden screen instead of Parsec’s. With the release zip, install it with `install.ps1 -InstallOpenDriver`. With OMM, install it from its own page before step 1, so that you are not offered Parsec’s. If you have both, the gateway uses Parsec’s. The open-source driver can leave an extra, empty screen on your desktop: press Windows+P and choose PC screen only to turn it off.

The video goes to your local network unless you change it. To send it somewhere else, add the setting below to `Saved Games\DCS\Config\ArmaTAK-SADL.lua` and restart DCS. If you have no such file, see Settings.

| Your JTAC is | Setting |
| --- | --- |
| On your local network | Nothing to set. The stream goes to `udp://239.255.17.40:17400`. |
| On your local network, but multicast is blocked | `tgp_video = { url = 'udp://<phone IP>:17400' }` |
| Anywhere else | `tgp_video = { mediamtx = { host = '<video server>', path = '<lease path>' } }` |

The last row needs a video server that pilots and JTACs can both reach. You can also paste the address in the TGP VIDEO tab instead of editing the file. The next section shows how to get a link from CloudTAK.

### Get a video link from CloudTAK

CloudTAK hands out video links as leases. A lease is one stream with its own path on the video server, so each pilot needs their own. There are three ways to get one.

| Way | Best for | Who sets it up | Lasts |
| --- | --- | --- | --- |
| Permanent link | Regular pilots | A CloudTAK admin, once per pilot | Until the admin deletes it |
| From the server hub | Everyone on a server that runs the hub | The server host, once | 24 hours, then a new one the next time the stream starts |
| Your own CloudTAK token | Single player, or a server with no hub | Each pilot, once | 24 hours, then a new one the next time the stream starts |

The hub and token ways are new in version 0.7.1. As of 26 December 2026, a real CloudTAK server has granted a lease for a pilot’s token, but no video has been sent over one. The hub way has not been tried with a real CloudTAK server. The permanent link has been used for a real stream.

When you press START STREAM, the mod uses the first of these it finds: your own link (one saved in the TGP VIDEO tab, then one in the settings file), the hub’s lease, your token. With none of them, it streams to the local network.

**Permanent link**

1. The admin opens Videos in CloudTAK and makes a new lease for the pilot, set to permanent. Only an admin can make a permanent one.
2. The admin sends the pilot the lease’s address privately. It looks like `rtsp://<video server>:8554/<lease path>`.
3. The pilot opens the composer window with Ctrl+Shift+D, picks the TGP VIDEO tab, pastes the address into the box under YOUR OWN STREAM ADDRESS with Ctrl+V, and presses SAVE ADDRESS. There is no restart. If a stream is running, it moves to the new address.

The tab says `Saved` and names the address in use. If it says `Not saved`, it also says what is wrong with the address, and nothing changes. The address is kept for later flights in `Saved Games\DCS\Config\ArmaTAK-TGP-address.txt`, and your settings file is not touched. CLEAR removes it, and the mod goes back to your settings file, the hub’s lease, your token or the local network.

If the lease has logins, paste the address CloudTAK shows for streaming, which has the stream login in it, and type the viewer login as `user:password` in the Viewer login box. After you save, passwords are hidden in the tab and the log. The saved file holds them as plain text.

You can still set the address in `Saved Games\DCS\Config\ArmaTAK-SADL.lua` and restart DCS instead. An address saved in the tab is used before one in the settings file:

```
tgp_video = { mediamtx = { host = '<video server>', path = '<lease path>' } }
```

Anyone who has the path can watch until the admin deletes the lease. For more protection, the admin can turn on the lease’s secure option, which adds logins. The pilot then also sets `publish_user`, `publish_pass`, `read_user` and `read_pass` inside `mediamtx`.

**From the server hub**

1. The server host signs in to CloudTAK with an account made for this purpose, opens Settings, then API Tokens, and makes a token.
2. The host adds it to `sadl-hub.toml` and restarts the hub:

```
[video]
cloudtak_url = "https://<your CloudTAK server>"
cloudtak_token = "<API token>"
```

3. Pilots set nothing. Pressing START STREAM gets the pilot’s lease from the hub. The lease belongs to the pilot, not the jet: it follows them to another jet, and the next pilot in that jet gets their own.

The token stays on the server. Pilots only receive the stream address.

**Your own CloudTAK token**

1. In CloudTAK, open Settings, then API Tokens, and make a token. A normal account is enough, and safer than an admin one.
2. Add it to `Saved Games\DCS\Config\ArmaTAK-SADL.lua` (if you have no such file, see Settings) and restart DCS:

```
tgp_video = { cloudtak = { url = 'https://<your CloudTAK server>', token = '<API token>' } }
```

3. Press START STREAM. The mod asks for a lease and starts streaming when it arrives.

Treat the settings file like a password, because the token can do whatever your CloudTAK login can. Do not share the file or post it when asking for help.

With the hub or a token, the TGP VIDEO tab shows GETTING LEASE while it waits, then the hours left. The same lease is reused until it has less than an hour left, so ATAK normally keeps one address per pilot for the day.

### Stream in flight

1. Start DCS from the **DCS - TGP stream** shortcut, not the normal icon.
2. Take a slot and put the TGP page on the right-hand display. In the Apache the CPG’s TEDAC is streamed. In the OH-58D put the mast mounted sight on the right MFD.
3. Press **Ctrl+Shift+D** and open the TGP VIDEO tab.
4. Press **START STREAM**. The status changes from OFF to STARTING, then to STREAMING with a running time.
5. Leave the TGP page on that display. The JTAC sees whatever it shows.
6. Press **STOP STREAM** when you are done.

&#91;image: The TGP VIDEO tab before streaming, with START STREAM and OFF, and while streaming, with STOP STREAM and a running time\]

The TGP VIDEO tab before and after pressing START STREAM. This stream goes to a test address on the same PC. The pictures are from version 0.9.0, so they do not show the KLV MARKER button.

The shortcut changes DCS’s display settings for that session and puts them back when DCS closes. After a crash, start the shortcut again, or open PowerShell and run the line below. Either one puts them back.

```
& "$env:USERPROFILE\Saved Games\DCS\Mods\tech\ArmaTAK-SADL\Start-DCS-TGP.cmd" -Restore
```

### Mark the pod’s look point in ATAK

The **KLV MARKER** button on the TGP VIDEO tab, new in 0.9.1, adds position data to the video so that ATAK can mark the point the pod is looking at. It is off at first. Nobody has tried it in DCS or with ATAK yet.

1. Open the TGP VIDEO tab and press **KLV MARKER: OFF**. It changes to **KLV MARKER: ON**. If a stream is running, it restarts.
2. Press **START STREAM** if you are not streaming yet.
3. In the A-10C II, make the TGP your SPI. The look point is only sent while it is.

- **Aircraft:** only the A-10C II sends a look point. Other jets send just their own position.
- **Stream address:** it works on the local network (`udp://`) and on a video lease. If you set your own `rtsp://` or `rtmp://` address in the settings file, the video goes out without the data. The tab tells you when that happens.
- **Video lease:** ATAK’s manual describes the marker for live UDP video only, so ATAK may not show it on a lease.

The gateway remembers your choice the next time you start DCS. The button counts before the `klv` setting; see Video settings.

### Watch the video

- **ATAK:** tap the jet and pick its video, or open the Video tool and choose the entry named after the jet with TGP at the end.
- **TABTAK:** tap the jet and choose **Watch video**.
- **Arma 3:** set `armatak_dcsVideoUrl` on the proxy aircraft to the stream’s address, and the contact carries the video.

&#91;image: TABTAK with a map on the left and live A-10C II targeting pod video on the right\]

Live A-10C II pod video in TABTAK, beside the map.

## Server hosts

The DCS Data Gateway hub lets JTACs and pilots work together over the internet. It runs beside the DCS server or on a machine of its own, and each pilot’s mod connects out to it, so pilots need no port forwarding or VPN. On one local network you do not need it.

*Diagram: ATAK connects to the hub on TCP 8087, ArmaTAK on UDP 17200 and pilots on TCP 17300. The hub talks to the DCS server on the same PC on TCP 17302. (Who connects to the hub, and on which port. Port 17302 stays inside the server PC.)*

Everyone connects in to the hub, on three open ports\
The server PC\
Hub · sadl\_hub.py\
DCS server\
ATAK or WinTAK\
ArmaTAK\
Pilot’s PC · encrypted link\
TCP 8087\
UDP 17200\
TCP 17300\
17302

### Set up the hub

Set up the hub and the DCS server from the gateway release zip. The Open Mod Manager package is for pilots and does not include the hub.

The server PC must let you run extra programs. It needs Python 3.11 or later, and openssl to make a certificate. Git for Windows includes openssl.

1. Unzip the gateway release on the server PC and copy its `hub` folder to where you want to run it.
2. In that folder, copy `sadl-hub.example.toml` to `sadl-hub.toml` and set these two lines. Make up your own long random token.

```
[hub]
public_url = "wss://<server address>:17300/sadl"
admin_token = "<long random token>"
```

3. In the same file, list who may send 9-lines. See The allowed list below.
4. Make the certificate. You do this once. On Windows, run it from Git Bash if the normal command prompt cannot find openssl.

```
python sadl_hub.py --gen-cert <server address> -c sadl-hub.toml
```

5. Start the hub and leave it running:

```
python sadl_hub.py -c sadl-hub.toml
```

It is ready when it logs a line starting `gateway hub` with the word `up`.

On Windows, you cannot select text with the mouse in the hub’s window while the hub runs. To copy from it, click the icon in the title bar, then Edit, then Mark.

6. Stop the DCS server, then install the gateway on it by running `install.ps1` from the release folder. If the server uses a different Saved Games folder, add `-SavedGames "<path>"`.
7. Copy `lua\ArmaTAK-SADL-hub.example.lua` from the release to `Config\ArmaTAK-SADL-hub.lua` in the server’s Saved Games folder. Set `admin_token` in it to the same token.
8. Open the ports below in the server’s firewall, and forward them if the server is behind a router.
9. Start the DCS server. The hub logs `server hook authenticated` when the two are connected.

| Port | Open to | Used by |
| --- | --- | --- |
| TCP 17300 | Pilots | The encrypted link from each pilot’s mod |
| TCP 8087 | JTACs | ATAK and WinTAK connected straight to the hub, with no SSL. Leave it closed if all your JTACs use ArmaTAK |
| UDP 17200 | JTACs | ArmaTAK. Answers return the same way, so JTACs forward no ports |
| TCP 17302 | Nobody | The DCS server on the same PC |

### Hub on another machine

The hub and the DCS server can run on different machines. The DCS server then connects out to the hub on TCP 17300, so it opens no extra port and needs no Python. This has not been run on a real dedicated server yet.

1. On the hub, set `remote = true` in the `[server_hook]` part of `sadl-hub.toml`, make sure `admin_token` has at least 16 characters, and restart the hub.
2. Print the hub’s pin, which the DCS server uses to recognise it:

```
python sadl_hub.py --pin -c sadl-hub.toml
```

3. Stop the DCS server, unzip the gateway release on it, open PowerShell in that folder and run:

```
powershell -ExecutionPolicy Bypass -File install.ps1 -ServerOnly -HubUrl "wss://<hub address>:17300/sadl" -HubPin "<pin>" -HubToken "<admin_token>"
```

4. Start the DCS server. `Logs\ArmaTAK-SADL-hub.log` should show the hub state change to `linked`.

This replaces steps 6, 7 and 9 above. If the server has more than one Saved Games folder, name the right one with `-SavedGames "<path>"`. Anyone with the token can act as your DCS server, so send it privately.

### The allowed list

The hub ignores 9-lines from any address that is not on its list. Until you set one, only the server PC and its local network can send. A JTAC at home needs their home’s public IP address on the list.

```
[jtac_udp]
allow = ["127.0.0.1/32", "203.0.113.7/32"]
```

- Put this `allow` line in the `[jtac_udp]` part that is already in the file. Do not add a second `[jtac_udp]`.
- Replace `203.0.113.7` with the JTAC’s public address, and add one entry per JTAC. Each ends in `/32`.
- Your list replaces the default, so add your local network too if JTACs send from it, for example `"192.168.1.0/24"`.
- For JTACs who connect ATAK or WinTAK straight to the hub, set `allow` the same way under `[cot_tcp]`.
- Restart the hub after a change. Home addresses can change, so check this first if a JTAC who used to get through no longer does.

Do not use `["any"]` on a public server, because it lets anyone who finds the port send tasking. By default the traffic on 8087 and 17200 is not encrypted, so the list is its only protection.

JTACs can task blue jets only. To change that, set `coalition` to `"red"` or `"any"` in the `jtac_udp` and `cot_tcp` parts of `sadl-hub.toml`.

### Map placement

Set this when the Arma terrain and the DCS map do not line up. The hub then moves positions both ways for everyone. Copy the mission’s `SRS_A3_Map.hpp` beside `sadl-hub.toml`, set the file name in the `[placement]` part, and restart the hub:

```
[placement]
file = "SRS_A3_Map.hpp"
```

If ATAK users see the Arma map, also set `frame = "arma"` in the `[cot_tcp]` part. Check a point near the edge of the area before you fly.

### TAK Server and encrypted connections

Both are off by default. `docs/hub.md` in the release has the steps.

- **TAK Server:** the hub can connect to your TAK Server, so its users can send 9-lines to the jets without a second connection. Anyone in the groups you give the hub’s certificate can task the jets.
- **Client certificates:** port 8087 can use TLS, with a certificate for each JTAC. TABTAK needs this to connect. It then shows the jets, but a 9-line from TABTAK names no jet, so it waits in the queue.

### What each person does

- **Pilots** set nothing. The server pairs each one when they take a slot, and their log shows the hub state change to `linked`.
- **ATAK and WinTAK users** add the hub as a TAK server: its public name, port 8087, TCP.
- **ArmaTAK users** set Gateway address to the server’s address, keep Gateway port at 17200, and turn on Send 9-lines to DCS.

A 9-line for a jet without the mod becomes an F10 mark and a text message. A 9-line that names no jet waits in a queue, and the JTAC is told.

### Which version each PC needs

Use the 0.9.1 gateway on every PC, with an ArmaTAK build from the 0.8.0 release. Do not mix it with older versions. That ArmaTAK build can get line 3 wrong in a helicopter 9-line that starts from a BP, because it takes the distance as nautical miles. Until there is a newer ArmaTAK build, pass that distance by radio.

| PC | Needs |
| --- | --- |
| Pilot | DCS Data Gateway 0.9.1, from Open Mod Manager or the release zip |
| DCS server and hub | DCS Data Gateway 0.9.1 release zip, which includes the hub |
| JTAC in Arma, standard edition | ArmaTAK from `armatak-1.1.1.0-gw0.8.0.zip` |
| JTAC in Arma, cTab edition | ArmaTAK from `armatak-ctab-1.1.1.0-gw0.8.0.zip` |
| Arma server that checks signatures | The new `.bikey` from that zip’s `keys` folder, copied to the server’s `keys` folder |

The ArmaTAK version number is the same as in earlier builds, so go by the zip’s name. Install one edition, not both: they use the same folder name. Each zip has its own key under the same file name, so a server that takes both editions needs both keys, with one of the files renamed.

### Server settings in autoexec.cfg

Picking F10 marks in the composer needs both of these lines in the server’s `Config\autoexec.cfg`. The hub’s F10 fallback needs the second.

```
net.allow_unsafe_api = { "userhooks" }
net.allow_dostring_in = { "mission" }
```

If you would rather not allow this, load `armatak_jtac_marks.lua` in the mission with a DO SCRIPT FILE trigger. That covers F10 mark picking only.

### Check the hub

```
curl -k -H "Authorization: Bearer <admin_token>" https://<public name>:17300/status
```

The server side logs to `Logs\ArmaTAK-SADL-hub.log`. Targeting pod video does not pass through the hub, so remote viewers need a video server. The hub can get each pilot’s video link from CloudTAK; see Targeting pod video.

### First test on your server

Test the pairing on its own first. Nothing else works without it, and it needs only one pilot.

1. **Prepare the missions.** In DCS, add one A-10C II slot on the blue side and note its unit name. In Arma, place a proxy aircraft on the JTAC’s side and set its `armatak_dcsUnit` to that exact name, as shown under JTACs.
2. **Check the pairing.** Have a pilot with 0.9.1 join and take the slot. Their `ArmaTAK-SADL.log` should show the hub state change to `linked`, normally within a minute. The hub logs `linked` with the unit name too.
3. **Repeat it with pure scripts on**, if your server uses them.
4. **Send one 9-line.** Have a JTAC on a different home connection send it to the proxy aircraft’s contact.
5. **Answer it.** The pilot presses WILCO on the TAD, and the JTAC should get a chat message such as `HOG11: WILCO after 4 s`.

If step 2 or 5 fails, see Hub and server under Troubleshooting.

## Settings

The pilot’s settings are in `Saved Games\DCS\Config\ArmaTAK-SADL.lua`. Most people never need to change them. Delete a line to go back to its default, and restart DCS after any change.

Open Mod Manager does not create this file, and the gateway runs on its defaults without it. To make one, copy `ArmaTAK-SADL.example.lua` from `Saved Games\DCS\Mods\tech\ArmaTAK-SADL` to `Saved Games\DCS\Config` and rename the copy to `ArmaTAK-SADL.lua`.

| Setting | Default | What it does |
| --- | --- | --- |
| `listen_host` | `'127.0.0.1'` | Set to `'0.0.0.0'` when ArmaTAK runs on another PC |
| `listen_port`, `reply_port` | 17200, 17201 | Ports for ArmaTAK 9-lines and answers |
| `accept_broadcast` | `false` | Accept an ArmaTAK 9-line that names no aircraft |
| `cot_unaddressed` | `'single_player'` | Accept an ATAK 9-line sent to everyone: `'single_player'`, `'always'` or `'never'` |
| `input_allow` | `{}` (anyone) | Limits who may send, by address |
| `max_age_s` | 120 | Ignores a 9-line that took longer than this many seconds to reach the jet |
| `pending_timeout_s` | 600 | Tells the JTAC the tasking expired after this long with no answer |
| `cot_output.callsign` | Mission callsign | The jet’s name in ATAK |
| `map_coord` | None | Your own Arma to DCS conversion. It replaces the map placement |
| `chat_same_side`, `chat_allow` | `true`, everyone | Limits which players may send from the composer |
| `l16_life_s` | 900 | How long a Hornet or Viper marker stays, in seconds |
| `composer.hotkey` | `'Ctrl+Shift+D'` | Opens the composer window |
| `composer.callsign` | Player name | The composer’s FROM name |
| `composer.welcome` | `true` | Shows the “ready” message once, on your first flight |
| `hub.enabled` | `true` | Allows the server to pair this PC with its hub |

If WinTAK holds port 6969, add this line, then add a UDP output to this PC’s address on port 4349 in ATAK:

```
cot_udp_input = { host = '0.0.0.0', port = 4349 }
```

### Video settings

These go inside `tgp_video = { }`.

| Setting | Default | What it does |
| --- | --- | --- |
| `enabled` | `true` | Turns the video feature on or off |
| `autostart` | `false` | Starts streaming without pressing START STREAM |
| `mux_delay_s` | `0.1` | Keeps the video delay short. Set it to false if a player stutters |
| `klv` | `false` | Adds the look point data for ATAK to the video. A choice made with the KLV MARKER button is used instead |
| `fps`, `height`, `bitrate_k` | 25, 480, 1500 | Picture quality and network load |
| `viewport` | Right-hand display | Streams another display, for example `{ ['AH-64D_BLK_II'] = { 'RIGHT_MFCD' } }` for the Apache pilot’s seat |

To start and stop the stream with a key, set `composer.tgp_hotkey`, for example `'Ctrl+Shift+V'`.

## Troubleshooting

Start with the pilot’s log, `Saved Games\DCS\Logs\ArmaTAK-SADL.log`. It records every 9-line that arrives and what happened to it. When DCS starts with a log over 5 MB, the old lines move to a file with the same name plus .1, in the same folder.

| What you see | Cause | Fix |
| --- | --- | --- |
| No log file | The mod is not installed, is in the wrong folder, or DCS has not restarted | Close DCS. In OMM, check that the channel’s target is your `Saved Games\DCS` folder and that the gateway is installed on the Local Library tab, then start DCS |
| Jet missing from the ATAK map | Different network, or multicast blocked | Put both on the same network, allow DCS through Windows Firewall, or use the hub |
| `input cot: nothing received in 60 s` | Nothing from ATAK reaches the PC | As above |
| `bind failed (10013)` | WinTAK holds port 6969 | Close WinTAK, or use port 4349 (see Settings) |
| `ignored 9-line for X (player unit is Y)` | The 9-line names another aircraft | Send it to the right contact, or correct `armatak_dcsUnit` |
| `ignored broadcast 9-line` | The 9-line names no aircraft | Send it to the jet’s contact |
| `ignored stale 9-line` | It took over two minutes to arrive, or the sender’s clock is more than an hour behind | Send it again and check the clocks |
| `no Link 16 traffic from the jet yet` | A Hornet or Viper has just powered up its datalink | Check that Link 16 is on, wait 15 seconds and send again |
| `refused (not in input_allow)` | The sender’s address is not allowed | Add it to `input_allow` |
| REJECTED for a TEXT message | Hornets and Vipers cannot show text | Send the 9-line, and pass the text by radio |
| `mark relay not loaded` | The server blocks F10 mark picking | See Server hosts |
| `slow tick` | The gateway held up the game for a moment, for example because the PC was busy. It then pauses, for 5 seconds at most, to give the game time back | Nothing for a single line. If you see many and DCS stutters, report a bug |

### Open Mod Manager

| What you see | Fix |
| --- | --- |
| The setup file stops with a message | Do what the message says and run it again. Its log is `%TEMP%\dcs-data-gateway-setup.log` |
| The gateway is not listed on the Network Library tab | Press Query. If it is still missing, check that the repository’s address is `https://omm.clearedhot.ca` and its name is `default` |
| The gateway is gone after an update | Select the new version on the Local Library tab and press Install |
| An old version comes back after you uninstall | It was installed with `install.ps1` before OMM. Remove it with `install.ps1 -Uninstall`, then install with OMM again |

### Hub and server

| What you see | What to check |
| --- | --- |
| Hub never logs `server hook authenticated` | The hub is running, `ArmaTAK-SADL-hub.lua` is in the Saved Games folder the server really uses, and both files have the same `admin_token` |
| Hub logs `server hook ... bad hello` | The two `admin_token` values differ |
| Pilot’s log never mentions the hub | The pilot has 0.9.1, and the server’s `ArmaTAK-SADL-hub.log` shows `pairing for` that jet. If it does, the pairing message is not reaching the pilot; try with pure scripts off |
| Pilot’s log shows `connecting`, then `retry in` | TCP 17300 is open and forwarded, and `public_url` has the address pilots can reach |
| JTAC gets no message at all | The 9-line never reached the hub. Check Send 9-lines to DCS, the Gateway address, UDP 17200 and the allowed list. If `rejected_inputs` goes up on the hub’s status page, the JTAC’s address is probably not on the list |
| JTAC gets NOT DELIVERED, NOT IN THE COCKPIT, CANCELLED or NO ANSWER | See the message table under JTACs |
| Arma server refuses the JTAC’s ArmaTAK | Copy the new `.bikey` to the server’s `keys` folder |

### Video

| What you see | Fix |
| --- | --- |
| TGP VIDEO tab says the display is not set up, or is on your main screen | Close DCS and start it from the DCS - TGP stream shortcut |
| ffmpeg not found | Run `winget install Gyan.FFmpeg`, then restart DCS |
| ON - WAITING | Take a slot in a supported jet |
| TRYING AGAIN | The video server is away or refuses the stream. Read the reason on the tab, then check the video address and your connection. The mod keeps trying by itself; to try at once, press STOP STREAM, then START STREAM |
| FAILED | Read `Logs\ArmaTAK-TGP-ffmpeg.log`, then check the video address and your connection |
| STREAMING, but the picture is not the pod | Put the TGP page back on the right-hand display |
| DCS opens with the wrong screen size | Close DCS and run `Start-DCS-TGP.cmd -Restore`; see Stream in flight for the full line |
| NO VIDEO LEASE | Read the reason on the tab, then check the CloudTAK address and token in your settings, or ask the server host to check the hub’s |
| The shortcut asks for `DCS.exe` | Choose it in the `bin-mt` folder of your DCS World folder. If you press Cancel, DCS does not start |
| The hidden screen for the TGP stream did not come up | Check that a virtual display driver is installed; see Set up once. If you have just installed it, restart Windows |

### Report a bug

1. Press **Ctrl+Shift+D**, open the **HELP** tab and press **REPORT A BUG**. A window opens outside DCS. If you installed from the zip, it is also in the Windows Start menu as DCS Data Gateway help.
2. Write a title and what happened. Clear the boxes for your settings and the picture of DCS if you do not want to add them.
3. Press **Open on GitHub**. The report is saved as a zip, and a filled-in page opens in your browser.
4. Drag the zip into the page and press Submit. You need a GitHub account.

&#91;image: The DCS Data Gateway help window on the Report a bug page, with boxes for the title and what happened, and buttons Open on GitHub, Save the zip only and Copy the report text\]

The Report a bug page of the help window.

Nothing is sent until you submit it, and reports on GitHub are public. The gateway takes out passwords, tokens, stream paths, server names, public internet addresses, and your Windows user and PC names. In-game names and positions stay in, so check the zip first if that matters.

Without GitHub, press **Save the zip only** or **Copy the report text**, and send that to the people who gave you the gateway. Reports are kept in `Saved Games\DCS\ArmaTAK-Gateway\bugreports`.

## Known limits

The basic 9-line has worked in all four jets. The A-10C II, AH-64D and F/A-18C were confirmed by a pilot, and the F-16C in an automated run. Those tests used versions before 0.8.0.

No pilot has flown 0.9.0 or 0.9.1 yet. Version 0.9.0 passed an automated run in DCS 2.9.34 on 26 December 2026, in the A-10C II, F/A-18C, F-16C and AH-64D, with pod video from the A-10C II.

Not tested yet, as of 27 December 2026:

- Versions 0.8.0, 0.8.1, 0.9.0 and 0.9.1 with a pilot flying, or together with Arma.
- The KLV MARKER button, in DCS or with ATAK. It passed tests outside DCS. ATAK may not show the marker on a video lease.
- An update from the HELP tab with a real release, and sending a real bug report.
- The desktop shortcut that `Start-DCS-TGP.cmd` makes, after an OMM install.
- Installing the display driver and ffmpeg by pressing Yes when `Start-DCS-TGP.cmd` offers them.
- Pod video with the open-source display driver and a pilot flying. It passed automated tests on one PC.
- Answers to a JTAC behind a real home router. They worked through a simulated one.
- The composer between two players on a multiplayer server.
- The hub with a real DCS server, on the same machine or another one, including whether pilots pair with it when pure scripts are on.
- Video playback in ATAK on a phone. Playback in TABTAK works.
- Video from any aircraft other than the A-10C II. For the OH-58D, the display names and the picture’s shape come from forum posts, not from the module.
- Pasting your stream address with Ctrl+V in the TGP VIDEO tab. The box, SAVE ADDRESS and CLEAR work in DCS. If pasting fails, set the address in the settings file.
- Two A-10C II 9-lines answered out of order, and a 9-line sent just after a respawn.
- Pod video through an automatic CloudTAK lease, from the hub or a pilot’s own token.
- The distance in a helicopter 9-line that starts from a battle position (BP). The gateway reads it as kilometres.
- The hub with a real TAK Server, and ATAK, WinTAK or TABTAK connected to it with certificates.
- Map placement, automatic stand-in aircraft, and chat and markers from ArmaTAK, in a real mission.
- TRYING AGAIN and the shorter video delay, with a real video server.

Open Mod Manager, as of 26 December 2026: downloading, installing and removing version 0.8.1 worked on Windows with the portable version of OMM 1.3.6. An update from 0.8.1 to 0.9.0 worked in test folders. The gateway’s setup file worked with the real OMM in test folders, but no pilot has run it yet. OMM’s own setup program, and a pilot flying with an OMM install, have not been tested.

Limits of DCS itself:

- Hornets and Vipers cannot draw a ground target from Link 16, so the target is a yellow air track. They show no 9-line text and send no WILCO.
- The Apache draws no threat rings on received points and accepts no enemy control measures. Enemies are sent as target or threat points.

The mod works by adding messages to the jet’s datalink while DCS runs, so a DCS update can stop it. It is built to reject the 9-line and write the reason in the log rather than crash the game.

This manual does not cover position sync between Arma and DCS, ground fire or smoke. Those belong to a separate mod.
