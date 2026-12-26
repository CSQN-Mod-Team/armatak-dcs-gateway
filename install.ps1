<#
Installs (or removes) the ArmaTAK SADL gateway mod and the datalink composer
into DCS Saved Games.
  .\install.ps1                 # install from .\out and .\lua
  .\install.ps1 -Uninstall      # remove it
  .\install.ps1 -SavedGames "D:\Saved Games\DCS.openbeta"
  .\install.ps1 -DcsExe "E:\DCS World\bin-mt\DCS.exe"   # DCS not found by itself
  .\install.ps1 -NoShortcut    # no "DCS - TGP stream" desktop shortcut
  .\install.ps1 -InstallDriver # install the Parsec virtual display driver without asking
  .\install.ps1 -NoDriver      # don't check for or offer the Parsec driver
Lua changes take effect the next time DCS starts.

On a DCS server, with the hub on another machine (docs\hub.md):
  .\install.ps1 -ServerOnly -HubUrl "wss://hub.example.org:17300/sadl" -HubPin "<pin>" -HubToken "<admin_token>"
installs only the server's hook, and writes its config unless there is one.
#>
param(
    [string]$SavedGames = (Join-Path $env:USERPROFILE 'Saved Games\DCS'),
    [string]$DcsExe = '',
    [switch]$NoShortcut,
    [switch]$InstallDriver,
    [switch]$NoDriver,
    [switch]$Uninstall,
    [switch]$ServerOnly,
    [string]$HubUrl = '',
    [string]$HubPin = '',
    [string]$HubToken = ''
)
$ErrorActionPreference = 'Stop'
if ($ServerOnly -and -not $PSBoundParameters.ContainsKey('SavedGames')) {
    # A dedicated server has its own folder, e.g. DCS.release_server
    $found = @(Get-ChildItem (Split-Path $SavedGames) -Directory -Filter 'DCS*server*' -ErrorAction SilentlyContinue)
    if ($found.Count -ne 1) {
        throw "found $($found.Count) DCS server folders in $(Split-Path $SavedGames): name it with -SavedGames ""<folder>"""
    }
    $SavedGames = $found[0].FullName
}
$here = $PSScriptRoot
$mod = Join-Path $SavedGames 'Mods\tech\ArmaTAK-SADL'
$hook = Join-Path $SavedGames 'Scripts\Hooks\armatak_sadl_hook.lua'
$composerHook = Join-Path $SavedGames 'Scripts\Hooks\armatak_dl_composer_hook.lua'
# Server side of the SADL hub; idle unless Config\ArmaTAK-SADL-hub.lua sets admin_token.
$hubHook = Join-Path $SavedGames 'Scripts\Hooks\armatak_hub_server_hook.lua'

# A server's service account may have no Desktop
$desktop = [Environment]::GetFolderPath('Desktop')
$shortcut = if ($desktop) { Join-Path $desktop 'DCS - TGP stream.lnk' }
if ($Uninstall) {
    $launcher = Join-Path $mod 'Start-DCS-TGP.ps1'
    if (Test-Path $launcher) { & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $launcher -Restore }
    # The shortcut goes only if it starts this copy: another install on this PC keeps its own.
    if ($shortcut -and (Test-Path $shortcut)) {
        $starts = try { (New-Object -ComObject WScript.Shell).CreateShortcut($shortcut).Arguments } catch { '' }
        if ("$starts".IndexOf("""$launcher""", [StringComparison]::OrdinalIgnoreCase) -lt 0) { $shortcut = $null }
    }
    foreach ($f in $hook, $composerHook, $hubHook, $shortcut) { if ($f -and (Test-Path $f)) { Remove-Item $f } }
    if (Test-Path $mod) { Remove-Item $mod -Recurse }
    Write-Host "Removed ArmaTAK SADL gateway from $SavedGames"
    return
}

$newDll = Join-Path $here 'out\armatak_sadl.dll'
if (-not (Test-Path $newDll)) { throw 'out\armatak_sadl.dll missing: run build.cmd first' }
if ($ServerOnly) {
    foreach ($v in $HubUrl, $HubPin, $HubToken) { if ($v -match "['\\\r\n]") { throw 'hub settings may not hold quotes or backslashes' } }
    if ($HubUrl -and $HubUrl -notmatch '^wss://[^/\s]+') { throw '-HubUrl must start with wss:// (it carries the admin token)' }
    if ($HubUrl -and -not ($HubPin -and $HubToken)) { throw '-HubUrl needs -HubPin and -HubToken too' }
}
New-Item -ItemType Directory -Force (Join-Path $mod 'bin'), (Join-Path $mod 'lua'), (Split-Path $hook) | Out-Null

$dll = Join-Path $mod 'bin\armatak_sadl.dll'
try { Copy-Item $newDll (Join-Path $mod 'bin') -Force }
catch {
    # DCS keeps the DLL open while it runs; that is fine if it is unchanged.
    if ((Test-Path $dll) -and ((Get-FileHash $dll).Hash -eq (Get-FileHash $newDll).Hash)) { Write-Host 'DLL unchanged (in use by DCS)' }
    else { throw "Cannot replace $dll (close DCS first): $_" }
}
if ($ServerOnly) {
    foreach ($m in 'armatak_sadl_format.lua', 'armatak_hub_link.lua', 'armatak_hub_server.lua') {
        Copy-Item (Join-Path $here "lua\$m") (Join-Path $mod 'lua') -Force
    }
    Copy-Item (Join-Path $here 'lua\armatak_hub_server_hook.lua') $hubHook -Force
    Write-Host "Installed the hub's DCS server hook to $SavedGames"
    $cfg = Join-Path $SavedGames 'Config\ArmaTAK-SADL-hub.lua'
    if (Test-Path $cfg) { Write-Host "Kept your config, unchanged: $cfg" }
    elseif ($HubUrl) {
        New-Item -ItemType Directory -Force (Split-Path $cfg) | Out-Null
        $text = "-- ArmaTAK SADL hub: this DCS server's link to the hub (docs\hub.md). Keep admin_token secret.`r`n" +
                "url = '$HubUrl'`r`npin = '$HubPin'`r`nadmin_token = '$HubToken'`r`n"
        [IO.File]::WriteAllText($cfg, $text)
        Write-Host "Wrote $cfg"
    } else { Write-Host "Now create $cfg from lua\ArmaTAK-SADL-hub.example.lua" }
    Write-Host 'Restart the DCS server. Its log is Logs\ArmaTAK-SADL-hub.log.'
    return
}
# Virtual screen for the hidden TGP MFCD, and its DCS launcher (docs\tgp-video.md).
$vdd = Join-Path $here 'out\armatak_vdd.exe'
if (Test-Path $vdd) {
    try { Copy-Item $vdd (Join-Path $mod 'bin') -Force } catch { Write-Host "armatak_vdd.exe in use, not replaced: $_" }
}
Copy-Item (Join-Path $here 'launcher\Start-DCS-TGP.cmd'), (Join-Path $here 'launcher\Start-DCS-TGP.ps1') $mod -Force
New-Item -ItemType Directory -Force (Join-Path $mod 'monitor') | Out-Null
Copy-Item (Join-Path $here 'monitor\ArmaTAK-TGP.lua') (Join-Path $mod 'monitor') -Force
foreach ($m in 'armatak_sadl_format.lua', 'armatak_dl_link.lua', 'armatak_dl_compose.lua', 'armatak_dl_ui.lua', 'armatak_link_in.lua', 'armatak_cot_out.lua', 'armatak_spi.lua', 'armatak_jtac_marks.lua', 'armatak_eplrs.lua', 'armatak_eplrs_proxy.lua', 'armatak_l16.lua', 'armatak_idm.lua', 'armatak_hub_link.lua', 'armatak_hub_server.lua', 'armatak_tgp_video.lua', 'armatak_tgp_lease.lua', 'armatak_manual.lua', 'armatak_wmm.lua', 'armatak_wmm_data.lua', 'armatak_placement.lua', 'armatak_geoid.lua', 'armatak_geoid_data.lua') {
    Copy-Item (Join-Path $here "lua\$m") (Join-Path $mod 'lua') -Force
}
# Checks and installs the next release zip (its key is trusted because it came with this install).
Copy-Item (Join-Path $here 'Install-Release.ps1') $mod -Force
# The user manual, for the composer's MANUAL tab.
New-Item -ItemType Directory -Force (Join-Path $mod 'docs') | Out-Null
Copy-Item (Join-Path $here 'docs\user-manual.md'), (Join-Path $here 'docs\user-manual.pdf') (Join-Path $mod 'docs') -Force
Copy-Item (Join-Path $here 'lua\armatak_sadl_hook.lua') $hook -Force
Copy-Item (Join-Path $here 'lua\armatak_dl_composer_hook.lua') $composerHook -Force
Copy-Item (Join-Path $here 'lua\armatak_hub_server_hook.lua') $hubHook -Force
$cfg = Join-Path $SavedGames 'Config\ArmaTAK-SADL.lua'
New-Item -ItemType Directory -Force (Split-Path $cfg) | Out-Null
if (-not (Test-Path $cfg)) { Copy-Item (Join-Path $here 'lua\ArmaTAK-SADL.example.lua') $cfg }
# Monitor setup for the TGP video stream (docs\tgp-video.md); never overwrites a changed copy.
$mon = Join-Path $SavedGames 'Config\MonitorSetup\ArmaTAK-TGP.lua'
New-Item -ItemType Directory -Force (Split-Path $mon) | Out-Null
if (-not (Test-Path $mon)) { Copy-Item (Join-Path $here 'monitor\ArmaTAK-TGP.lua') $mon }
Write-Host "Installed ArmaTAK SADL gateway + composer to $mod (config: $cfg)"

# ---------------------------------------------------------------- TGP video one-click set-up
# DCS for the launcher
$dcsFound = $null
$cands = @()
if ($DcsExe) { $cands += $DcsExe }
$settingsFile = Join-Path $mod 'launcher-settings.json'
if (Test-Path $settingsFile) { try { $cands += (Get-Content $settingsFile -Raw | ConvertFrom-Json).dcs_exe } catch {} }
foreach ($k in 'HKCU:\Software\Eagle Dynamics\DCS World', 'HKCU:\Software\Eagle Dynamics\DCS World OpenBeta') {
    $p = (Get-ItemProperty -Path $k -Name Path -ErrorAction SilentlyContinue).Path
    if ($p) { $cands += (Join-Path $p 'bin-mt\DCS.exe'), (Join-Path $p 'bin\DCS.exe') }
}
foreach ($p in 'D:\DCS World', 'C:\Program Files\Eagle Dynamics\DCS World', 'C:\DCS World') {
    $cands += (Join-Path $p 'bin-mt\DCS.exe'), (Join-Path $p 'bin\DCS.exe')
}
foreach ($c in $cands) { if ($c -and (Test-Path $c)) { $dcsFound = (Resolve-Path $c).Path; break } }
if ($dcsFound) {
    @{ dcs_exe = $dcsFound; width = 1920; height = 1080 } | ConvertTo-Json | Set-Content -Path $settingsFile -Encoding UTF8
    Write-Host "TGP stream launcher: DCS = $dcsFound"
} else {
    Write-Host 'TGP stream launcher: DCS.exe not found; run install.ps1 -DcsExe "<path to DCS.exe>"'
}
if ($shortcut -and -not $NoShortcut) {
    $ws = New-Object -ComObject WScript.Shell
    $lnk = $ws.CreateShortcut($shortcut)
    $lnk.TargetPath = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $lnk.Arguments = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + (Join-Path $mod 'Start-DCS-TGP.ps1') + '"'
    $lnk.WorkingDirectory = $mod
    $lnk.Description = 'DCS with a hidden screen for the ArmaTAK TGP video stream'
    if ($dcsFound) { $lnk.IconLocation = "$dcsFound,0" }
    $lnk.Save()
    Write-Host "Desktop shortcut: $shortcut"
}
# Parsec Virtual Display Adapter (the hidden screen)
$vda = Get-PnpDevice -ErrorAction SilentlyContinue | Where-Object { $_.FriendlyName -like '*Parsec Virtual Display*' }
if ($vda) { Write-Host 'Parsec Virtual Display Adapter: installed' }
elseif (-not $NoDriver) {
    Write-Host 'Parsec Virtual Display Adapter not found: the TGP MFCD cannot be hidden until it is installed (docs\tgp-video.md).'
    # Parsec's driver is free but not ours to ship, so winget fetches it from Parsec.
    # Its setup asks for admin rights once (UAC prompt).
    if ((Get-Command winget -ErrorAction SilentlyContinue) -and ($InstallDriver -or ([Environment]::UserInteractive -and -not [Console]::IsInputRedirected))) {
        $a = if ($InstallDriver) { 'y' } else { Read-Host 'Install it now with winget (Parsec.ParsecVDD, asks for admin rights once)? [Y/n]' }
        if ($a -eq '' -or $a -match '^[Yy]') {
            winget install --id Parsec.ParsecVDD -e --accept-source-agreements --accept-package-agreements
            $vda = Get-PnpDevice -ErrorAction SilentlyContinue | Where-Object { $_.FriendlyName -like '*Parsec Virtual Display*' }
            if ($vda) { Write-Host 'Parsec Virtual Display Adapter: installed' }
            else { Write-Host 'The Parsec driver did not show up yet; a restart of Windows may be needed, then run install.ps1 again to check.' }
        }
    } else { Write-Host 'Install it: winget install Parsec.ParsecVDD (or the Parsec VDD setup from parsec.app)' }
}
# ffmpeg (the gateway finds it by itself: tgp_video.ffmpeg = 'auto')
$ff = @('C:\ffmpeg\bin\ffmpeg.exe') + @(Get-ChildItem 'C:\ffmpeg\ffmpeg*\bin\ffmpeg.exe' -ErrorAction SilentlyContinue | ForEach-Object FullName) +
      @(Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links\ffmpeg.exe') +
      @(Get-ChildItem (Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Packages\*FFmpeg*\ffmpeg*\bin\ffmpeg.exe') -ErrorAction SilentlyContinue | ForEach-Object FullName)
$ffFound = $ff | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
if (-not $ffFound) { $ffFound = (Get-Command ffmpeg -ErrorAction SilentlyContinue).Source }
if ($ffFound) { Write-Host "ffmpeg: $ffFound" }
else {
    Write-Host 'ffmpeg not found (needed for the TGP video stream).'
    if ((Get-Command winget -ErrorAction SilentlyContinue) -and [Environment]::UserInteractive -and -not [Console]::IsInputRedirected) {
        $a = Read-Host 'Install it now with winget (Gyan.FFmpeg)? [Y/n]'
        if ($a -eq '' -or $a -match '^[Yy]') { winget install --id Gyan.FFmpeg -e --accept-source-agreements --accept-package-agreements }
    } else { Write-Host 'Install it: winget install Gyan.FFmpeg (or a build from gyan.dev into C:\ffmpeg)' }
}
Write-Host 'TGP video: start DCS with the "DCS - TGP stream" desktop shortcut; in the cockpit press Ctrl+Shift+D > TGP VIDEO > START STREAM.'
