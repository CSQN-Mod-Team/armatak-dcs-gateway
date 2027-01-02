# Installs the video-only zip and the repo's full gateway into a made-up user folder, in turn.
#   powershell -ExecutionPolicy Bypass -File tests\test_video_install.ps1 -Zip <DCS-Video-Downlink-vX.zip>
# Needs build.cmd's out\ for the full install. Installs no driver, makes no shortcut.
param([Parameter(Mandatory = $true)][string]$Zip)
$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot
$script:bad = 0
function Check($name, [bool]$ok, $detail = '') { if ($ok) { Write-Host "ok    $name" } else { $script:bad++; Write-Host "FAIL  $name  $detail" } }
$tmp = Join-Path ([IO.Path]::GetTempPath()) ('armatak-videotest-' + [guid]::NewGuid().ToString('N'))
$user = Join-Path $tmp 'user'; $dcs = Join-Path $user 'Saved Games\DCS'
New-Item -ItemType Directory -Force $dcs | Out-Null
Expand-Archive -LiteralPath (Resolve-Path -LiteralPath $Zip).ProviderPath -DestinationPath (Join-Path $tmp 'zip')
$src = (Get-ChildItem (Join-Path $tmp 'zip') -Directory | Select-Object -First 1).FullName
function Run([string]$file, [string]$arguments) {
    $si = New-Object Diagnostics.ProcessStartInfo 'powershell.exe', "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$file`" $arguments"
    $si.UseShellExecute = $false; $si.CreateNoWindow = $true
    $si.RedirectStandardInput = $true; $si.RedirectStandardOutput = $true; $si.RedirectStandardError = $true
    $si.EnvironmentVariables['USERPROFILE'] = $user
    $p = [Diagnostics.Process]::Start($si)
    $p.StandardInput.Close()
    $err = $p.StandardError.ReadToEndAsync(); $out = $p.StandardOutput.ReadToEnd(); $p.WaitForExit()
    $all = ($out + $err.Result).Trim()
    Write-Host ($all -replace '(?m)^', '   | ')
    [pscustomobject]@{ code = $p.ExitCode; text = $all }
}
$mod = Join-Path $dcs 'Mods\tech\ArmaTAK-SADL'
$hook = Join-Path $dcs 'Scripts\Hooks\armatak_sadl_hook.lua'
$composer = Join-Path $dcs 'Scripts\Hooks\armatak_dl_composer_hook.lua'
$hubHook = Join-Path $dcs 'Scripts\Hooks\armatak_hub_server_hook.lua'
$args0 = "-SavedGames `"$dcs`" -NoShortcut -NoDriver"
function Hash($p) { (Get-FileHash -LiteralPath $p).Hash }
function Test-VideoOnly {
    Check 'one hook, the video one' ((Hash $hook) -eq (Hash (Join-Path $src 'lua\armatak_video_hook.lua')) -and
        @(Get-ChildItem (Split-Path $hook)).Count -eq 1)
    Check 'the video DLL' ((Hash (Join-Path $mod 'bin\armatak_sadl.dll')) -eq (Hash (Join-Path $src 'out\armatak_sadl.dll')))
    $odd = @(Get-ChildItem (Join-Path $mod 'lua') | Where-Object { -not (Test-Path (Join-Path $src "lua\$($_.Name)")) } | ForEach-Object Name)
    Check 'only the edition''s modules' ($odd.Count -eq 0) ($odd -join ', ')
    Check 'no updater' (-not (Test-Path (Join-Path $mod 'Gateway-Tools.ps1')) -and -not (Test-Path (Join-Path $mod 'Install-Release.ps1')))
}

# What the gateway saves by itself, and the pilot's own settings.
$saved = 'Config\ArmaTAK-TGP-address.txt', 'Config\ArmaTAK-TGP-lease.json', 'Logs\ArmaTAK-TGP-ffmpeg.log',
         'Logs\ArmaTAK-TGP-ffmpeg-klv.log', 'Config\ArmaTAK-TAK-server.lua', 'Config\ArmaTAK-TAK\client.p12',
         'Logs\ArmaTAK-TGP-lease-curl.cfg', 'Logs\ArmaTAK-TGP-lease-reply.json', 'Logs\ArmaTAK-TGP-lease-status.txt',
         'Config\ArmaTAK-TAK\password.txt', 'Config\ArmaTAK-TGP-cloudtak.lua' | ForEach-Object { Join-Path $dcs $_ }
$own = Join-Path $dcs 'Config\ArmaTAK-SADL.lua'
function Test-Kept { @($saved | Where-Object { -not (Test-Path -LiteralPath $_) }).Count -eq 0 }

Write-Host '== fresh install'
$r = Run (Join-Path $src 'install.ps1') $args0
Check 'exits 0' ($r.code -eq 0)
Test-VideoOnly
foreach ($p in $saved) { New-Item -ItemType Directory -Force (Split-Path $p) | Out-Null; Set-Content -LiteralPath $p 'x' }
$r = Run (Join-Path $src 'install.ps1') $args0
Check 'installs again over itself' ($r.code -eq 0)
Check 'an upgrade keeps the saved address and lease' (Test-Kept)

Write-Host '== full gateway over it'
$r = Run (Join-Path $repo 'install.ps1') $args0
Check 'full install exits 0' ($r.code -eq 0)
Check 'full hooks' ((Hash $hook) -eq (Hash (Join-Path $repo 'lua\armatak_sadl_hook.lua')) -and (Test-Path $composer) -and (Test-Path $hubHook))

Write-Host '== video over the full gateway'
$r = Run (Join-Path $src 'install.ps1') $args0
Check 'refused without -ReplaceGateway' ($r.code -ne 0 -and (Test-Path $composer) -and (Test-Path (Join-Path $mod 'Gateway-Tools.ps1')))
$r = Run (Join-Path $src 'install.ps1') "$args0 -ReplaceGateway"
Check 'replaces when asked' ($r.code -eq 0)
Test-VideoOnly
Check 'a swap between editions keeps them' (Test-Kept)

Write-Host '== uninstall'
# install.ps1 -Uninstall looks at the real Desktop only for a shortcut that starts this copy.
$r = Run (Join-Path $src 'install.ps1') "-SavedGames `"$dcs`" -Uninstall"
Check 'uninstall exits 0' ($r.code -eq 0)
Check 'nothing left' (-not (Test-Path $mod) -and -not (Test-Path $hook))
Check 'no saved address, lease, ffmpeg log or TAK Server file left' (@($saved | Where-Object { Test-Path -LiteralPath $_ }).Count -eq 0 -and
    -not (Test-Path -LiteralPath (Join-Path $dcs 'Config\ArmaTAK-TAK')))
Check 'settings kept, and said so' ((Test-Path -LiteralPath $own) -and $r.text -match 'Kept your settings')

Remove-Item -LiteralPath $tmp -Recurse -Force
Write-Host "== $script:bad failed"
if ($script:bad) { exit 1 }
