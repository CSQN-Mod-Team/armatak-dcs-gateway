# install.ps1 -ServerOnly: what a DCS server without the hub on it gets.
# usage: powershell -ExecutionPolicy Bypass -File tests\test_install_server.ps1
# Works on copies in a temp folder, with a stand-in for the DLL.
$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot
$tmp = Join-Path ([IO.Path]::GetTempPath()) ('sadl-server-' + [guid]::NewGuid().ToString('N'))
$script:failed = 0; $script:passed = 0
function Check($name, $ok) { if ($ok) { $script:passed++ } else { $script:failed++; Write-Host "FAIL $name" } }
function Fails($block) { try { & $block *> $null; return $false } catch { return $true } }
try {
    $src = Join-Path $tmp 'src'
    New-Item -ItemType Directory -Force $src, (Join-Path $src 'out') | Out-Null
    Copy-Item (Join-Path $repo 'install.ps1') $src
    Copy-Item (Join-Path $repo 'lua') $src -Recurse
    Set-Content (Join-Path $src 'out/armatak_sadl.dll') 'stand-in'
    $install = Join-Path $src 'install.ps1'
    $old = $env:USERPROFILE; $env:USERPROFILE = Join-Path $tmp 'user'
    $games = Join-Path $env:USERPROFILE 'Saved Games'
    New-Item -ItemType Directory -Force (Join-Path $games 'DCS'), (Join-Path $games 'DCS.release_server') | Out-Null
    $sg = Join-Path $games 'DCS.release_server'
    $token = 'a-long-secret-token-0123456789'

    Check 'http address refused' (Fails { & $install -ServerOnly -HubUrl 'ws://hub.example:17300/sadl' -HubPin 'p' -HubToken $token })
    Check 'address without a pin refused' (Fails { & $install -ServerOnly -HubUrl 'wss://hub.example:17300/sadl' -HubToken $token })
    Check 'quote in a value refused' (Fails { & $install -ServerOnly -HubUrl 'wss://hub.example:17300/sadl' -HubPin "p'x" -HubToken $token })
    Check 'nothing installed yet' (-not (Test-Path (Join-Path $sg 'Mods')))

    & $install -ServerOnly -HubUrl 'wss://hub.example:17300/sadl' -HubPin 'PIN-_1' -HubToken $token *> $null
    $files = @(Get-ChildItem $sg -Recurse -File | ForEach-Object { $_.FullName.Substring($sg.Length + 1).Replace('\', '/') } | Sort-Object)
    $want = @('Config/ArmaTAK-SADL-hub.lua', 'Mods/tech/ArmaTAK-SADL/bin/armatak_sadl.dll', 'Mods/tech/ArmaTAK-SADL/lua/armatak_hub_link.lua',
              'Mods/tech/ArmaTAK-SADL/lua/armatak_hub_server.lua', 'Mods/tech/ArmaTAK-SADL/lua/armatak_sadl_format.lua',
              'Scripts/Hooks/armatak_hub_server_hook.lua') | Sort-Object
    Check "only the server's files, in the server's folder ($files)" (($files -join ' ') -eq ($want -join ' '))
    $cfg = Join-Path $sg 'Config/ArmaTAK-SADL-hub.lua'
    $text = Get-Content $cfg -Raw
    Check 'config filled in' ($text -match "(?m)^url = 'wss://hub.example:17300/sadl'" -and $text -match "(?m)^pin = 'PIN-_1'" -and $text -match "(?m)^admin_token = '$token'")
    Check 'the other DCS folder is untouched' (@(Get-ChildItem (Join-Path $games 'DCS')).Count -eq 0)

    Add-Content $cfg '-- mine'
    & $install -ServerOnly -HubUrl 'wss://other.example/sadl' -HubPin 'x' -HubToken $token *> $null
    Check 'an existing config is kept' ((Get-Content $cfg -Raw) -match '-- mine' -and (Get-Content $cfg -Raw) -match 'hub.example')

    & $install -ServerOnly -Uninstall *> $null
    Check 'uninstall works without a Desktop and keeps the config' (-not (Test-Path (Join-Path $sg 'Mods/tech/ArmaTAK-SADL')) -and
        -not (Test-Path (Join-Path $sg 'Scripts/Hooks/armatak_hub_server_hook.lua')) -and (Test-Path $cfg))

    # The desktop shortcut belongs to the copy it starts. Only when Windows gives the temp Desktop, never the real one.
    # New processes, because Windows remembers the first answer about the Desktop for as long as a process runs.
    $desk = Join-Path $env:USERPROFILE 'Desktop'
    New-Item -ItemType Directory -Force $desk | Out-Null
    if ("$(powershell.exe -NoProfile -Command "[Environment]::GetFolderPath('Desktop')")".Trim() -eq $desk) {
        $link = Join-Path $desk 'DCS - TGP stream.lnk'
        function Make-Link($games) {
            $l = (New-Object -ComObject WScript.Shell).CreateShortcut($link)
            $l.TargetPath = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
            $l.Arguments = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + (Join-Path $games 'Mods\tech\ArmaTAK-SADL\Start-DCS-TGP.ps1') + '"'
            $l.Save()
        }
        Make-Link (Join-Path $games 'DCS')
        powershell.exe -NoProfile -ExecutionPolicy Bypass -File $install -ServerOnly -Uninstall *> $null
        Check "uninstall keeps another copy's shortcut" (Test-Path $link)
        Make-Link $sg
        powershell.exe -NoProfile -ExecutionPolicy Bypass -File $install -ServerOnly -Uninstall *> $null
        Check 'uninstall removes its own shortcut' (-not (Test-Path $link))
    } else { Write-Host 'skipped: the shortcut checks (Windows does not give the temp Desktop here)' }

    New-Item -ItemType Directory -Force (Join-Path $games 'DCS.openbeta_server') | Out-Null
    Check 'two server folders: asks which' (Fails { & $install -ServerOnly })
    & $install -ServerOnly -SavedGames (Join-Path $games 'DCS.openbeta_server') *> $null
    Check 'the named folder is used' (Test-Path (Join-Path $games 'DCS.openbeta_server/Scripts/Hooks/armatak_hub_server_hook.lua'))
} finally {
    if ($old) { $env:USERPROFILE = $old }
    Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
}
Write-Host "test_install_server: $script:passed passed, $script:failed failed"
if ($script:failed) { exit 1 }
