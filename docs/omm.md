# Open Mod Manager repository

Pilots can install and update DCS Data Gateway with
[Open Mod Manager](https://github.com/iquercorb/OpenModMan/releases) (OMM) from
`https://omm.clearedhot.ca`. It is public: anyone with the address can download
what is published there.

## From a release file

Each release on the
[Releases page](https://github.com/CSQN-Mod-Team/armatak-dcs-gateway/releases)
has an OMM package, `ArmaTAK-DCS-Gateway_v<version>.ozp` or, for DCS Video
Downlink, `DCS-Video-Downlink_v<version>.ozp`. Put it in the `Library` folder of
the OMM channel whose target is your DCS folder in Saved Games, then select it in
Local Library and press Install. Install one of the two editions, not both.

The download server described below, `https://omm.clearedhot.ca`, is closed.

## For pilots

Start DCS once before, so that its folder in Saved Games exists.

### With the setup file

1. Download
   [`DCS-Data-Gateway-Setup.cmd`](https://github.com/CSQN-Mod-Team/armatak-dcs-gateway/blob/main/setup/DCS-Data-Gateway-Setup.cmd)
   (the "Download raw file" button) and double-click it. Windows may warn about
   a file from the internet. It is plain text: open it in Notepad to read what
   it does.
2. Press OK. It finds your DCS folder, downloads OMM into
   `Documents\Open Mod Manager` (only OMM 1.3.6 with the expected checksum is
   used), makes the hub and channel, adds `https://omm.clearedhot.ca` and puts
   an "Open Mod Manager" shortcut on your desktop.
3. In OMM, on the Network Library tab press Query, download
   `ArmaTAK-DCS-Gateway`, then select it in Local Library and press Install.

It needs no administrator rights and changes nothing in your DCS folders. If
OMM already has a channel for your DCS folder, it only adds the download
address there if it is missing, and keeps a copy of the file it changes. It is
safe to run again. Its log is `%TEMP%\dcs-data-gateway-setup.log`.

It looks for an OMM you set up yourself in the installed version's settings, in
`Documents\Open Mod Manager`, and in a portable OMM that is running. If yours is
a portable copy somewhere else, leave it running when you start the setup.

### By hand

1. In OMM, make a channel whose target is your DCS folder in Saved Games.
2. On the Network Library tab, choose Add Repository. In the wizard press Next,
   enter `https://omm.clearedhot.ca` as the address and `default` as the name,
   press Next, wait for it to query, then Finish.
3. Press Query on the Network Library tab to list the mods.
4. Close DCS, download `ArmaTAK-DCS-Gateway` there, then select it in Local
   Library and press Install.

### Updates and notes

To update, close DCS, press Query again and download the newer version.
OMM removes the old one while it downloads, so press Install in Local Library
afterwards or the gateway is not installed.

If you installed with `install.ps1` before, run `install.ps1 -Uninstall` first.
Otherwise OMM saves those files as "originals" and puts them back when you
remove the gateway.

OMM installs the same files as `install.ps1`, except:

- `Config\` is never touched. The gateway runs without a config file; copy
  `ArmaTAK-SADL.example.lua` from the mod folder to change a default.
- Nothing is set up for pod video at install time. Start DCS with
  `Mods\tech\ArmaTAK-SADL\Start-DCS-TGP.cmd`: the first run puts the
  "DCS - TGP stream" shortcut on the desktop, asks for `DCS.exe` if it cannot
  find it, and offers to install a missing virtual display driver or ffmpeg
  with winget. It installs nothing without a Yes.
- `Install-Release.ps1` is left out. Update an OMM install with OMM only.
- There is no Start menu shortcut. Report a bug from Ctrl+Shift+D > HELP.

## Publishing a release

This is for the project's maintainers. The server lists what is attached to
releases in a private repository, `omm-mods`, so only the people added to it can
publish. Publish only a signed gateway release. With the release zip and its
`.sig.json`:

    pip install xxhash
    python tools/make_omm_repo.py ArmaTAK-DCS-gateway-v<version>.zip --out omm-site

The script refuses a zip whose signature does not match. Attach
`omm-site/files/ArmaTAK-DCS-Gateway_v<version>.ozp` to a new release in
`omm-mods`. The release notes are what pilots read, so say there if it has not
been flown. The server picks it up within five minutes.

Do not copy files to the server by hand: it replaces them from the releases.

## What OMM does not check

OMM compares a download with the checksum in `default.xml` and does not verify
the server's certificate. The release signature is checked only when the
package is built. Someone who can change what the server sends, or what a
pilot's network receives, can change the package. A pilot who wants the
signature checked installs from the zip with `Install-Release.ps1`.
