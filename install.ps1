<#
Installs (or removes) the DCS Data Gateway mod and the datalink composer
into DCS Saved Games.
  .\install.ps1                 # install from .\out and .\lua
  .\install.ps1 -Uninstall      # remove it, with the saved stream address and lease
  .\install.ps1 -SavedGames "D:\Saved Games\DCS.openbeta"
  .\install.ps1 -DcsExe "E:\DCS World\bin-mt\DCS.exe"   # DCS not found by itself
  .\install.ps1 -NoShortcut    # no "DCS - TGP stream" desktop shortcut, no Start menu entry
  .\install.ps1 -InstallDriver # install the Parsec virtual display driver without asking
  .\install.ps1 -NoDriver      # don't check for or offer a virtual display driver
  .\install.ps1 -InstallOpenDriver   # no virtual display driver yet: install the open-source one without asking
Lua changes take effect the next time DCS starts.

The release zip of DCS Video Downlink (the video-only edition, marked by
VIDEO-ONLY.txt) uses this script too. It installs the pod video and nothing else,
and does not replace a full gateway unless you add -ReplaceGateway.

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
    [switch]$InstallOpenDriver,
    [string]$OpenDriverStage = '',   # internal: the elevated half of -InstallOpenDriver
    [switch]$Uninstall,
    [switch]$ReplaceGateway,         # video-only edition: remove a full gateway install first
    [switch]$ServerOnly,
    [string]$HubUrl = '',
    [string]$HubPin = '',
    [string]$HubToken = ''
)
$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------- open-source virtual display driver
# The hidden screen for the TGP stream can come from VirtualDrivers/Virtual-Display-Driver
# (MIT licence, SignPath-signed) instead of Parsec's adapter. Pinned release and
# checksums; nefcon (MIT) creates the Root\MttVDD device, as the driver's own
# "Community Scripts/silent-install.ps1" does. Nothing of either is in this repository.
$openDriver = @{
    version      = '26.12.2'
    url          = 'https://github.com/VirtualDrivers/Virtual-Display-Driver/releases/download/26.12.2/VirtualDisplayDriver-x64.Driver.Only.zip'
    sha256       = 'CBD79708437D8B431343F602E48CC80806F6D0238930ADAA5E0F5CA26C2F18CE'
    nefconUrl    = 'https://github.com/nefarius/nefcon/releases/download/v1.14.0/nefcon_v1.14.0.zip'
    nefconSha256 = 'A15557DA24A9EFCA203158DE3B43B0EAF982DB231F0194031F1ED428BC13E669'
    hardwareId   = 'Root\MttVDD'
    config       = 'C:\VirtualDisplayDriver'   # where the driver reads vdd_settings.xml
}
function Test-OpenDriverFiles([string]$dir) {
    foreach ($f in @(@('driver.zip', $openDriver.sha256), @('nefcon.zip', $openDriver.nefconSha256))) {
        $h = (Get-FileHash (Join-Path $dir $f[0]) -Algorithm SHA256).Hash
        if ($h -ne $f[1]) { throw "$($f[0]): SHA256 is $h, expected $($f[1]). Nothing was installed." }
    }
}
if ($OpenDriverStage) {
    # Elevated: check the downloads again, unpack them where only administrators
    # can write, put the settings file in place and create the device.
    $log = Join-Path $OpenDriverStage 'install.log'
    $work = Join-Path $env:SystemRoot ('Temp\armatak-vdd-' + [guid]::NewGuid().ToString('N'))
    $rc = 1
    try {
        Test-OpenDriverFiles $OpenDriverStage
        New-Item -ItemType Directory -Force $work | Out-Null
        Expand-Archive (Join-Path $OpenDriverStage 'driver.zip') (Join-Path $work 'driver') -Force
        Expand-Archive (Join-Path $OpenDriverStage 'nefcon.zip') (Join-Path $work 'nefcon') -Force
        New-Item -ItemType Directory -Force $openDriver.config | Out-Null
        $xml = Join-Path $openDriver.config 'vdd_settings.xml'
        if (-not (Test-Path $xml)) { Copy-Item (Join-Path $work 'driver\vdd_settings.xml') $xml }
        # Windows asks whether to trust the publisher (SignPath Foundation) the first time.
        $ErrorActionPreference = 'Continue'   # its messages on stderr are not errors of this script
        & (Join-Path $work 'nefcon\x64\nefconc.exe') install (Join-Path $work 'driver\MttVDD.inf') $openDriver.hardwareId *>> $log
        $rc = $LASTEXITCODE
    } catch { "$_" | Add-Content $log }
    if (Test-Path $work) { Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue }
    exit $rc
}
# -> $true when the driver is installed
function Install-OpenDriver([string]$vddExe) {
    if ($env:PROCESSOR_ARCHITECTURE -ne 'AMD64') { Write-Host 'Open-source Virtual Display Driver: only the x64 package is set up here.'; return $false }
    $stage = Join-Path $env:TEMP ('armatak-vdd-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force $stage | Out-Null
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        Write-Host "Downloading Virtual Display Driver $($openDriver.version) and nefcon ..."
        Invoke-WebRequest -Uri $openDriver.url -OutFile (Join-Path $stage 'driver.zip') -UseBasicParsing
        Invoke-WebRequest -Uri $openDriver.nefconUrl -OutFile (Join-Path $stage 'nefcon.zip') -UseBasicParsing
        Test-OpenDriverFiles $stage
        Write-Host 'Checksums match. Installing the driver needs administrator rights: approve the Windows prompts.'
        $p = Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') -Verb RunAs -Wait -PassThru `
            -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -File "{0}" -OpenDriverStage "{1}"' -f $PSCommandPath, $stage)
        $log = Join-Path $stage 'install.log'
        if (Test-Path $log) { Get-Content $log | ForEach-Object { Write-Host "  $_" } }
        if ($p.ExitCode -ne 0 -and $p.ExitCode -ne 3010) { Write-Host "Virtual Display Driver not installed (exit code $($p.ExitCode))."; return $false }
        Write-Host "Virtual Display Driver $($openDriver.version) installed$(if ($p.ExitCode -eq 3010) { '; restart Windows to finish' })."
        # The driver always shows one screen. Take it off the desktop until the launcher needs it.
        if (Test-Path $vddExe) { Start-Process -FilePath $vddExe -ArgumentList '--detach' -Wait }
        return $true
    } catch {
        Write-Host "Virtual Display Driver not installed: $_"
        return $false
    } finally { Remove-Item $stage -Recurse -Force -ErrorAction SilentlyContinue }
}
if ($ServerOnly -and -not $PSBoundParameters.ContainsKey('SavedGames')) {
    # A dedicated server has its own folder, e.g. DCS.release_server
    $found = @(Get-ChildItem (Split-Path $SavedGames) -Directory -Filter 'DCS*server*' -ErrorAction SilentlyContinue)
    if ($found.Count -ne 1) {
        throw "found $($found.Count) DCS server folders in $(Split-Path $SavedGames): name it with -SavedGames ""<folder>"""
    }
    $SavedGames = $found[0].FullName
}
$here = $PSScriptRoot
$video = Test-Path (Join-Path $here 'VIDEO-ONLY.txt')
$product = if ($video) { 'DCS Video Downlink' } else { 'DCS Data Gateway' }
if ($video -and $ServerOnly) { throw 'DCS Video Downlink has nothing to install on a server' }
$mod = Join-Path $SavedGames 'Mods\tech\ArmaTAK-SADL'
$hook = Join-Path $SavedGames 'Scripts\Hooks\armatak_sadl_hook.lua'
$composerHook = Join-Path $SavedGames 'Scripts\Hooks\armatak_dl_composer_hook.lua'
# Server side of the gateway hub; idle unless Config\ArmaTAK-SADL-hub.lua sets admin_token.
$hubHook = Join-Path $SavedGames 'Scripts\Hooks\armatak_hub_server_hook.lua'

# A server's service account may have no Desktop
$desktop = [Environment]::GetFolderPath('Desktop')
$shortcut = if ($desktop) { Join-Path $desktop 'DCS - TGP stream.lnk' }
# The launcher's note that it has set up the shortcut (Start-DCS-TGP.ps1).
$shortcutNote = Join-Path $SavedGames 'Config\ArmaTAK-TGP-shortcut.txt'
# The composer's note that the first-flight message has been shown.
$welcomeNote = Join-Path $SavedGames 'Config\ArmaTAK-SADL-welcome.txt'
$programs = [Environment]::GetFolderPath('Programs')
$helpShortcut = if ($programs) { Join-Path $programs 'DCS Data Gateway help.lnk' }
# the help shortcut's name before the gateway was renamed
$oldHelpShortcut = if ($programs) { Join-Path $programs 'ArmaTAK gateway help.lnk' }
if ($Uninstall) {
    $launcher = Join-Path $mod 'Start-DCS-TGP.ps1'
    if (Test-Path $launcher) { & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $launcher -Restore }
    # A shortcut goes only if it starts this copy: another install on this PC keeps its own.
    function Get-OwnShortcut($link, $script) {
        if (-not $link -or -not (Test-Path $link)) { return }
        $starts = try { (New-Object -ComObject WScript.Shell).CreateShortcut($link).Arguments } catch { '' }
        if ("$starts".IndexOf("""$script""", [StringComparison]::OrdinalIgnoreCase) -ge 0) { $link }
    }
    $shortcut = Get-OwnShortcut $shortcut $launcher
    $helpShortcut = Get-OwnShortcut $helpShortcut (Join-Path $mod 'Gateway-Tools.ps1')
    $oldHelpShortcut = Get-OwnShortcut $oldHelpShortcut (Join-Path $mod 'Gateway-Tools.ps1')
    foreach ($f in $hook, $composerHook, $hubHook, $shortcut, $shortcutNote, $welcomeNote, $helpShortcut, $oldHelpShortcut) { if ($f -and (Test-Path $f)) { Remove-Item $f } }
    if (Test-Path $mod) { Remove-Item $mod -Recurse }
    # What the gateway saved on its own: a stream password, the KLV MARKER
    # choice with its ID, so that a later install does not put the jet's position
    # in the video unasked, and the DISPLAY picks. An install over an old one, or
    # a swap between editions, keeps these.
    foreach ($f in 'Config\ArmaTAK-TGP-address.txt', 'Config\ArmaTAK-TGP-lease.json',
                   'Config\ArmaTAK-TGP-klv.txt', 'Config\ArmaTAK-TGP-klv-id.txt', 'Config\ArmaTAK-TGP-display.txt',
                   'Logs\ArmaTAK-TGP-ffmpeg.log', 'Logs\ArmaTAK-TGP-ffmpeg-klv.log') {
        $p = Join-Path $SavedGames $f
        if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Force; Write-Host "Removed $p" }
    }
    Write-Host "Removed $product from $SavedGames"
    foreach ($f in 'Config\ArmaTAK-SADL.lua', 'Config\ArmaTAK-SADL-hub.lua') {
        $p = Join-Path $SavedGames $f
        if (Test-Path -LiteralPath $p) { Write-Host "Kept your settings: $p (delete it too if you wrote a password or token in it)" }
    }
    return
}

$newDll = Join-Path $here 'out\armatak_sadl.dll'
if (-not (Test-Path $newDll)) { throw 'out\armatak_sadl.dll missing: run build.cmd first' }
# The video-only edition takes the place of the full gateway, so that nothing of
# it (above all its updater) is left to act. Only when asked to.
$fullParts = @($composerHook, $hubHook, (Join-Path $mod 'Gateway-Tools.ps1'), (Join-Path $mod 'Gateway-Lib.ps1'),
               (Join-Path $mod 'Install-Release.ps1'), (Join-Path $mod 'installed-by-omm.txt'))
if ($video) {
    if (Test-Path (Join-Path $mod 'installed-by-omm.txt')) {
        throw 'The full gateway here was installed with Open Mod Manager: uninstall it there first.'
    }
    if (-not $ReplaceGateway -and @($fullParts | Where-Object { Test-Path $_ }).Count) {
        throw 'The full DCS Data Gateway is installed here, and DCS Video Downlink would replace it. Run again with -ReplaceGateway to do that.'
    }
}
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
        $text = "-- DCS Data Gateway hub: this DCS server's link to the hub (docs\hub.md). Keep admin_token secret.`r`n" +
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
if ($video) {
    foreach ($f in $fullParts) { if (Test-Path $f) { Remove-Item $f } }
    foreach ($d in 'lua', 'docs') {
        Get-ChildItem (Join-Path $mod $d) -Filter $(if ($d -eq 'lua') { 'armatak_*.lua' } else { 'user-manual.*' }) -ErrorAction SilentlyContinue | Remove-Item
    }
    if ($helpShortcut) {
        foreach ($l in $helpShortcut, $oldHelpShortcut) {
            if (Test-Path $l) {
                $starts = try { (New-Object -ComObject WScript.Shell).CreateShortcut($l).Arguments } catch { '' }
                if ("$starts".IndexOf($mod, [StringComparison]::OrdinalIgnoreCase) -ge 0) { Remove-Item $l }
            }
        }
    }
    foreach ($m in 'armatak_sadl_format.lua', 'armatak_dl_ui.lua', 'armatak_cot_out.lua', 'armatak_spi.lua', 'armatak_tgp_video.lua', 'armatak_tgp_lease.lua', 'armatak_klv.lua', 'armatak_geoid.lua', 'armatak_geoid_data.lua') {
        Copy-Item (Join-Path $here "lua\$m") (Join-Path $mod 'lua') -Force
    }
    Copy-Item (Join-Path $here 'README.md') $mod -Force
    # Under the full gateway's hook name: installing that later replaces it.
    Copy-Item (Join-Path $here 'lua\armatak_video_hook.lua') $hook -Force
} else {
foreach ($m in 'armatak_sadl_format.lua', 'armatak_dl_link.lua', 'armatak_dl_compose.lua', 'armatak_dl_ui.lua', 'armatak_link_in.lua', 'armatak_cot_out.lua', 'armatak_spi.lua', 'armatak_jtac_marks.lua', 'armatak_eplrs.lua', 'armatak_eplrs_proxy.lua', 'armatak_l16.lua', 'armatak_idm.lua', 'armatak_hub_link.lua', 'armatak_hub_server.lua', 'armatak_tgp_video.lua', 'armatak_tgp_lease.lua', 'armatak_klv.lua', 'armatak_pod_fov.lua', 'armatak_manual.lua', 'armatak_wmm.lua', 'armatak_wmm_data.lua', 'armatak_placement.lua', 'armatak_geoid.lua', 'armatak_geoid_data.lua') {
    Copy-Item (Join-Path $here "lua\$m") (Join-Path $mod 'lua') -Force
}
# Checks and installs the next release zip (its key is trusted because it came with this install).
Copy-Item (Join-Path $here 'Install-Release.ps1') $mod -Force
# Bug reports and updates (Ctrl+Shift+D > HELP, or the Start menu).
Copy-Item (Join-Path $here 'launcher\Gateway-Tools.ps1'), (Join-Path $here 'launcher\Gateway-Lib.ps1') $mod -Force
# The user manual, for the composer's MANUAL tab.
New-Item -ItemType Directory -Force (Join-Path $mod 'docs') | Out-Null
Copy-Item (Join-Path $here 'docs\user-manual.md'), (Join-Path $here 'docs\user-manual.pdf') (Join-Path $mod 'docs') -Force
Copy-Item (Join-Path $here 'lua\armatak_sadl_hook.lua') $hook -Force
Copy-Item (Join-Path $here 'lua\armatak_dl_composer_hook.lua') $composerHook -Force
Copy-Item (Join-Path $here 'lua\armatak_hub_server_hook.lua') $hubHook -Force
}
$cfg = Join-Path $SavedGames 'Config\ArmaTAK-SADL.lua'
New-Item -ItemType Directory -Force (Split-Path $cfg) | Out-Null
if (-not (Test-Path $cfg)) { Copy-Item (Join-Path $here 'lua\ArmaTAK-SADL.example.lua') $cfg }
# Monitor setup for the TGP video stream (docs\tgp-video.md); never overwrites a changed copy.
$mon = Join-Path $SavedGames 'Config\MonitorSetup\ArmaTAK-TGP.lua'
New-Item -ItemType Directory -Force (Split-Path $mon) | Out-Null
if (-not (Test-Path $mon)) { Copy-Item (Join-Path $here 'monitor\ArmaTAK-TGP.lua') $mon }
Write-Host "Installed $product$(if (-not $video) { ' + composer' }) to $mod (config: $cfg)"

# ---------------------------------------------------------------- TGP video one-click set-up
# DCS for the launcher
$dcsFound = $null
$cands = @()
if ($DcsExe) { $cands += $DcsExe }
$settingsFile = Join-Path $mod 'launcher-settings.json'
if (Test-Path $settingsFile) { try { $cands += (Get-Content $settingsFile -Raw | ConvertFrom-Json).dcs_exe } catch {} }
# [IO.Path]::Combine, not Join-Path: Join-Path fails on a drive that is not there.
foreach ($k in 'HKCU:\Software\Eagle Dynamics\DCS World', 'HKCU:\Software\Eagle Dynamics\DCS World OpenBeta') {
    $p = (Get-ItemProperty -Path $k -Name Path -ErrorAction SilentlyContinue).Path
    if ($p) { $cands += [IO.Path]::Combine($p, 'bin-mt\DCS.exe'), [IO.Path]::Combine($p, 'bin\DCS.exe') }
}
foreach ($p in 'D:\DCS World', 'C:\Program Files\Eagle Dynamics\DCS World', 'C:\DCS World') {
    $cands += [IO.Path]::Combine($p, 'bin-mt\DCS.exe'), [IO.Path]::Combine($p, 'bin\DCS.exe')
}
foreach ($c in $cands) { if ($c -and (Test-Path $c)) { $dcsFound = (Resolve-Path $c).Path; break } }
if ($dcsFound) {
    @{ dcs_exe = $dcsFound; width = 1920; height = 1080 } | ConvertTo-Json | Set-Content -Path $settingsFile -Encoding UTF8
    Write-Host "TGP stream launcher: DCS = $dcsFound"
} else {
    Write-Host 'TGP stream launcher: DCS.exe not found; run install.ps1 -DcsExe "<path to DCS.exe>"'
}
# The launcher makes the shortcut, so that a mod manager install gets the same one.
if ($NoShortcut) {   # and the launcher is not to add it later
    Set-Content -Path $shortcutNote -Value 'No "DCS - TGP stream" desktop shortcut (install.ps1 -NoShortcut). Delete this file to have the next start make it.'
} elseif ($shortcut) {
    $launcherArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $mod 'Start-DCS-TGP.ps1'), '-MakeShortcut')
    if ($dcsFound) { $launcherArgs += '-DcsExe', $dcsFound }
    & powershell.exe @launcherArgs
}
if ($helpShortcut -and -not $NoShortcut -and -not $video) {
    $ws = New-Object -ComObject WScript.Shell
    $lnk = $ws.CreateShortcut($helpShortcut)
    $lnk.TargetPath = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $lnk.Arguments = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + (Join-Path $mod 'Gateway-Tools.ps1') + '"'
    $lnk.WorkingDirectory = $mod
    $lnk.Description = 'Report a bug in the DCS Data Gateway, or update it'
    $lnk.Save()
    if (Test-Path $oldHelpShortcut) {
        $old = try { $ws.CreateShortcut($oldHelpShortcut).Arguments } catch { '' }
        if ("$old".IndexOf($mod, [StringComparison]::OrdinalIgnoreCase) -ge 0) { Remove-Item $oldHelpShortcut }
    }
    Write-Host "Start menu: DCS Data Gateway help"
}
# The hidden screen: the Parsec Virtual Display Adapter, or the open-source Virtual Display Driver
$pnp = @(Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue)
$vda = $pnp | Where-Object { $_.FriendlyName -like '*Parsec Virtual Display*' }
$ovd = $pnp | Where-Object { ($_.HardwareID -contains $openDriver.hardwareId) -or ($_.HardwareID -contains 'MttVDD') }
$interactive = [Environment]::UserInteractive -and -not [Console]::IsInputRedirected
if ($vda) { Write-Host 'Hidden screen: Parsec Virtual Display Adapter.' }
elseif ($ovd) { Write-Host 'Hidden screen: open-source Virtual Display Driver.' }
elseif ($InstallOpenDriver) { Install-OpenDriver (Join-Path $mod 'bin\armatak_vdd.exe') | Out-Null }
elseif (-not $NoDriver) {
    # DCS Video Downlink copies the picture inside DCS: the hidden screen is only for the OH-58D
    # and for when that does not work, so there it is not the default answer.
    if ($video) { Write-Host 'No virtual display driver. One is needed only for the OH-58D, or if the window says the screen is captured (README.md).' }
    else { Write-Host 'No virtual display driver found: the TGP MFCD cannot be hidden until one is installed (docs\tgp-video.md).' }
    # 1) Parsec's driver: free but not ours to ship, so winget fetches it from Parsec (one UAC prompt).
    if ((Get-Command winget -ErrorAction SilentlyContinue) -and ($InstallDriver -or $interactive)) {
        $a = if ($InstallDriver) { 'y' } else { Read-Host "Install the Parsec Virtual Display Adapter now with winget (Parsec.ParsecVDD, asks for admin rights once)? $(if ($video) { '[y/N]' } else { '[Y/n]' })" }
        if (($a -eq '' -and -not $video) -or $a -match '^[Yy]') {
            winget install --id Parsec.ParsecVDD -e --accept-source-agreements --accept-package-agreements
            $vda = Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue | Where-Object { $_.FriendlyName -like '*Parsec Virtual Display*' }
            if ($vda) { Write-Host 'Hidden screen: Parsec Virtual Display Adapter.' }
            else { Write-Host 'The Parsec driver did not show up yet; a restart of Windows may be needed, then run install.ps1 again to check.' }
        }
    }
    # 2) Otherwise the open-source Virtual Display Driver (MIT), from its pinned GitHub release.
    if (-not $vda -and -not $InstallDriver -and $interactive) {
        $a = Read-Host "Install the open-source Virtual Display Driver $($openDriver.version) instead (MIT licence, download from GitHub, needs administrator rights)? [y/N]"
        if ($a -match '^[Yy]') { Install-OpenDriver (Join-Path $mod 'bin\armatak_vdd.exe') | Out-Null }
    } elseif (-not $vda) { Write-Host 'Install one: .\install.ps1 -InstallDriver (Parsec, via winget) or .\install.ps1 -InstallOpenDriver (open-source).' }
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
$tgpStart = if ($NoShortcut) { "$mod\Start-DCS-TGP.cmd" } else { 'the "DCS - TGP stream" desktop shortcut' }
if ($video) { Write-Host "Video: start DCS as usual (OH-58D: with $tgpStart); in the cockpit press Ctrl+Shift+D, then START STREAM." }
else { Write-Host "TGP video: start DCS with $tgpStart; in the cockpit press Ctrl+Shift+D > TGP VIDEO > START STREAM." }
