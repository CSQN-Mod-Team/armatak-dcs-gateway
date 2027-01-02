# Working on this repo

Short rules so the history stays readable. They apply to people and to AI
sessions alike.

## Branches

- `main` always builds and passes the tests. Nothing is committed to it
  directly; every change arrives through a pull request.
- One branch per change, cut from the latest `main`:
  `feature/<topic>`, `fix/<topic>` or `docs/<topic>`. AI sessions may use
  `claude/<topic>`. Use a real topic, not an auto-generated name.
- Base every pull request on `main`, not on another feature branch.
- Delete the branch once its pull request is merged.

## Pull requests

- Title: `Area: what changes`, for example `Hub: answer a JTAC on the port
  the 9-line came from`. Areas in use: Hub, Hook, Composer, TGP video,
  Link 16, IDM, EPLRS, CoT, Installer, Docs, Tests.
- Open as a draft until the tests pass; mark it ready when it should be read.
- Say what was tested and what was not. "Not flown" is a fine answer; a
  missing answer is not.
- Add a line to `CHANGELOG.md` under "Unreleased" if a pilot, JTAC or server
  host would notice the change.

## Before merging

1. `build.cmd` on Windows (it builds the DLL and the test host).
2. The test commands in the README, "Build, test, install".
3. For anything that touches the jet: an in-game check, or a note in the pull
   request that it is still owed.

## Licence

The project is under the [GPL-3.0](LICENSE), and what you contribute is
published under it too. Only add code that you wrote, or whose licence allows
that (MIT and BSD do), and keep its copyright notice. Nothing from DCS itself.

## Releases

1. Set the version in `src/armatak_sadl.cpp` (the `armatak_sadl x.y.z`
   string) and `hub/sadl_hub.py`, and move the "Unreleased" changelog lines
   under the new version.
2. Build and test on Windows from a clean checkout of `main`.
3. Make the zip with `tools\Make-Zip.ps1` and check it with
   `tools\Test-Zip.ps1`. Look through the PDF for private details by eye: the
   check can't read it. Tag `vX.Y.Z` on that commit. Name the zip
   `ArmaTAK-DCS-gateway-vX.Y.Z.zip`: installed gateways build the address from
   the version. It must hold `launcher\Gateway-Tools.ps1`,
   `launcher\Gateway-Lib.ps1`, `Install-Release.ps1` and `LICENSE`.
4. Sign the exact zip that is uploaded, on the PC that holds the update key
   (shared with TABTAK): `TABTAK-Sign.exe armatak-dcs-gateway X.Y.Z <zip>`
   (in `TABTAK-signing` in the user folder). Attach
   `<zip name>.sig.json` to the release, then check both with
   `Install-Release.ps1 <zip> -CheckOnly`. A zip that is built again needs a
   new signature. The private key and its passphrase never go in the repo, a
   log or a chat.
5. Publish release `vX.Y.Z` with the zip and its `.sig.json` in the public
   repository, `CSQN-Mod-Team/armatak-dcs-gateway`. Never replace a published zip.
   Attach two more files, made from the signed zip (its `.sig.json` beside it):
   `python tools/make_omm_repo.py <zip> --package --out <folder>` writes the
   Open Mod Manager package (`.ozp`) and the setup file. Every release carries
   both. DCS Video Downlink releases too (tag `video-vX.Y.Z`, signed as
   `dcs-video-downlink`, never in `latest.json`).
6. Last, because this is what offers the update to everyone: commit
   `<zip name>.sig.json` there as `latest.json`, unchanged, on `main`. Leave
   this out for a version that only testers should have.
7. Run `tools\Check-Published.ps1` (GitHub may serve the old `latest.json` for
   five minutes).
8. If the release needs a matching ArmaTAK build, name the ArmaTAK commit in
   the notes.

This repo has no GitHub workflows, so tags and releases here start nothing.
That is not true of the ArmaTAK repo: read its CONTRIBUTING first.

## What does not belong in the repo

Build output (`out/`), logs, captures with real addresses, screenshots and
promo media, and anything from DCS itself. Put media on the release or in the
project's shared files.
