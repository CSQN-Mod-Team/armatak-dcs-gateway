# Gateway test suite

One command that checks the gateway against the DCS version on this PC. Use it
after every DCS update and before a release.

```
python tests\suite\run_suite.py
```

It needs Python 3.9+ and, for the offline stage, Visual Studio Build Tools (only
when `out\` has no build yet). It tests the gateway that is **installed** in
`Saved Games\DCS`; run `install.ps1` first to test a checkout.

| Stage | Needs DCS running? | What it checks |
|---|---|---|
| `static` | no | Every DCS function the DLL looks up by name is still exported by the DCS DLLs (`check_dcs_exports.py`). A missing one means the update removed or renamed something the gateway calls. |
| `offline` | no | `build.cmd` when needed, every `tests\test_*.lua` on DCS's own `lua.dll`, the hub tests, the launcher test. Each Lua test is told the DCS folder (`DCS_DIR`), so the one that needs DCS's own LuaSocket fails when it is not there; a test that says it skipped counts as failed. |
| `ingame` | starts it itself | For the A-10C II, F/A-18C, F-16C and AH-64D in turn: starts DCS, hosts `armatak_suite.miz` as a private local server, takes the slot and runs the checks below, then closes DCS. About 4 minutes per aircraft. |
| `tgp` | starts it itself | A-10C II through the "DCS - TGP stream" launcher: START STREAM, the stream stays up, display settings are put back. Not in the default run because it changes the display layout while it runs. |

```
python tests\suite\run_suite.py --stages static,offline
python tests\suite\run_suite.py --stages ingame --aircraft hornet,viper
python tests\suite\run_suite.py --stages static,offline,ingame,tgp
```

## In-game checks

Per aircraft, from inside DCS (`suite_hook.lua` drives the composer window against the player's own jet):

- the slot is taken and the cockpit is the expected type
- 9-LINE, POINT and (A-10C II, AH-64D) TEXT are DELIVERED; the Link 16 jets must refuse TEXT
- A-10C II: TGT/MSN mission assignment delivered, the task board lists the 9-line
- AH-64D: APACHE PT points FU, CP, ZU and BP delivered

From outside DCS (`run_suite.py`, as ArmaTAK and ATAK would send it):

- the jet's own position arrives as CoT on 239.2.3.1:6969
- a `cas_request` on UDP 17200 is answered `delivered` on 17201; one addressed to another unit is ignored
- a recorded ATAK CoT 9-line on the multicast is translated (reported for information when the gateway holds it back, for example `cot_unaddressed`)
- A-10C II: an ATAK JTAC position becomes a ground PPLI in the SADL store and on the TAD
- A-10C II: WILCO. The suite presses the left MFCD's OSB 19 after the tasking arrives and looks for the `WILCO` reply. When no reply comes it reports "not confirmed" rather than a failure, because the press depends on the TAD being on the left MFCD.

From the logs: the DLL loaded, the hooks went in (WILCO hook, Link 16 `send_msg` hooks), the Link 16 marker and IDM injections returned true, no gateway errors, no crash.

## What it cannot check

Whether the symbol is drawn correctly on the TAD, SA page, HSD or TSD. The suite
saves screenshots (`suite_*.jpg`) in the results folder for a person to look at.
Arma 3, ArmaTAK and a real ATAK tablet are not part of the run.

## Results

`tests\suite\results\<time>\report.md` (and `report.json`), plus one folder per
aircraft with `armatak_suite.log`, `ArmaTAK-SADL.log`, `dcs.log` and the
screenshots. Exit code 0 when nothing failed.

## Safety

- Refuses to start the in-game stages while DCS is running or while
  `Saved Games\DCS\dcs_in_use.txt` exists; it writes that file itself for the run.
- The hook does nothing without `Saved Games\DCS\armatak_suite.enable`; the suite
  removes the hook, the enable file and the lock when each run ends.
- It only ever closes the DCS it started.

## Files

- `run_suite.py`: the runner
- `check_dcs_exports.py`: the static check, usable on its own
- `suite_hook.lua`: the in-game half (copied to `Scripts\Hooks` for the run)
- `armatak_suite.miz`: Caucasus, air start, one client slot per aircraft (unit ids 1, 11, 12, 13); rebuilt by `make_suite_mission.py`
