# Tests launcher\Gateway-Lib.ps1 (bug reports, updates, undo) in temporary folders, with
# throwaway signing keys. Doesn't touch the installed gateway, and needs no network.
#   powershell -ExecutionPolicy Bypass -File tests\test_gateway_tools.ps1 [-Window]
# -Window also builds the real window (Windows only) and says where its pictures are.
param([switch]$Window)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
$script:passed = 0; $script:failed = 0
function Check([string]$name, [bool]$ok, $detail = '') {
    if ($ok) { $script:passed++ } else { $script:failed++; Write-Host "FAIL $name $detail" }
}
function Error-Of([scriptblock]$b) { try { $null = & $b; 'ok' } catch { $_.Exception.Message } }
. (Join-Path $root 'launcher/Gateway-Lib.ps1')
$BusyProcesses = @('no-such-process')                               # DCS may be running on this PC
Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
$tmp = Join-Path ([IO.Path]::GetTempPath()) ('armatak-tooltest-' + [Guid]::NewGuid().ToString('N'))
$sg = Join-Path $tmp 'Rob''s Saved Games/DCS'
$paths = Get-GatewayPaths ([IO.Directory]::CreateDirectory($sg).FullName)
function Put([string]$rel, [string]$text) { Write-Text (Join-Path $sg $rel) $text }
function Get-Text([string]$rel) { Read-Shared (Join-Path $sg $rel) }
# Every file below the folder with its hash, without the tool's own data.
function Get-All { @(Get-ChildItem $sg -Recurse -File | Where-Object { $_.FullName -notlike '*ArmaTAK-Gateway*' } | Sort-Object FullName |
    ForEach-Object { $_.FullName + ' ' + (Get-FileHash -LiteralPath $_.FullName).Hash }) -join "`n" }
try {
    # ------------------------------------------------------------ privacy
    $config = @'
-- cloudtak = { url = 'https://video.example.org', token = 'etl.SECRETTOKEN1' },
tgp_video = { mediamtx = { host = "tak.squad.example", path = 'LEASEPATH99' } }
hub = { url = 'wss://hub.squad.example:17300/sadl', pin = 'PINPINPIN', code = 'CODE-1234' }
other = { ["password"] = "p\"w quoted", my_api_key='KEYKEYKEY', passphrase = [[long
passphrase]] }
callsign = 'HOG 11'
listen_port = 17200
'@
    $private = Get-PrivateValues $config
    $log = @'
08:45:42.903 video: TGP streaming ready, to MediaMTX tak.squad.example LEASEPATH99
08:45:43.000 hub: state idle -> open (wss://hub.squad.example:17300/sadl)
08:45:43.100 cot from 203.0.113.77:4242 (xml): uid=ANDROID-1 callsign=REAPER
08:45:43.200 cot from 203.0.113.77:4243, 198.51.100.4:1 and 192.168.1.20:6969, 239.2.3.1
08:45:43.300 cmd ffmpeg -i x srt://1.2.3.4:8890?streamid=publish:abc:user:PASSWORD123
08:45:43.400 read C:\Users\Bobby Tables\Saved Games, C:\\Users\\bobby tables\\x and c:/users/Bobby Tables/y
08:45:43.500 SymInit: UserName: 'Bobby Tables' on BOBS-PC, DCS 2.9.34.31370
08:45:43.600 {"token":"JSONTOKEN","id":"1"} Authorization: Bearer abcdefghijklmnop
08:45:43.700 lease granted "x" (8d8e30cb-202b-4772-b50e-687651b317e3) from other.unknown-server.com
08:45:43.800 peer 2001:db8:85a3::8a2e:370:7334 at C:\Users\someone\file.lua
'@
    $all = (Protect-Text ($config + "`n" + $log) $private 'Bobby Tables' 'BOBS-PC' 'C:\Users\Bobby Tables')
    foreach ($s in 'SECRETTOKEN1', 'LEASEPATH99', 'PINPINPIN', 'CODE-1234', 'quoted', 'KEYKEYKEY', 'long', 'example', 'PASSWORD123', 'JSONTOKEN',
        'abcdefghijkl', 'Bobby', 'BOBS-PC', '203.0', '198.51', '1.2.3.4', '8d8e30cb', 'unknown-server', '2001:db8', 'someone') {
        Check "removed: $s" ($all -notmatch [regex]::Escape($s)) (($all -split "`n" | Select-String -SimpleMatch $s) -join ' / ')
    }
    foreach ($s in "callsign = 'HOG 11'", 'listen_port = 17200', '08:45:43.100 cot from (address 1):4242', '(address 1):4243, (address 2):1 and 192.168.1.20:6969, 239.2.3.1',
        '%USERPROFILE%\Saved Games', '%USERPROFILE%\\x', '%USERPROFILE%/y', 'DCS 2.9.34.31370', 'callsign=REAPER', 'C:\Users\(user)\file.lua', 'armatak') {
        if ($s -ne 'armatak') { Check "kept: $s" $all.Contains($s) $all }
    }
    $example = [IO.File]::ReadAllText((Join-Path $root 'lua/ArmaTAK-SADL.example.lua'))
    $clean = Protect-Text $example (Get-PrivateValues $example) 'nobody' 'NOPC' 'C:\Users\nobody'
    Check 'the example settings stay readable' (($clean -split "`n").Count -eq ($example -split "`n").Count -and $clean.Contains('listen_port = 17200') -and $clean.Contains("cot_output = { host = '239.2.3.1'"))
    Check 'nothing in, nothing out' ((Protect-Text '') -eq '')

    # ------------------------------------------------------------ report
    Put 'Config/ArmaTAK-SADL.lua' $config
    Put 'Logs/ArmaTAK-SADL.log' (((1..400 | ForEach-Object { "08:00:00.000 line $_ " + ('x' * 60) }) -join "`n") + "`n" + $log)
    Put 'Logs/dcs.log' "=== Log opened UTC 2026-12-22 23:43:47`n2026 INFO APP (Main): DCS/2.9.34.31370 (x86_64)`n2026 INFO player chat private words`n2026 ERROR ARMATAK_DL: broken`n"
    Put 'Logs/dcs.20261222-100000.crash' "# ---- 1`nDCS/2.9`nSymInit: UserName: 'somebody'`n# C0000005 ACCESS_VIOLATION`n0x01 (armatak_sadl): x + 1`n"
    Put 'Mods/tech/ArmaTAK-SADL/bin/armatak_sadl.dll' "MZ`0armatak_sadl 0.9.0`0"
    $facts = Get-ReportFacts $paths
    $r = New-Report @{ Title = ''; What = "It broke`nat password=hunter2"; Steps = ''; Expected = ''; Settings = $true } $facts
    $zip = Save-Report $paths $r ([byte[]](1, 2, 3))
    $link = Get-IssueUrl 'Some/repo' $r
    $z = [IO.Compression.ZipFile]::OpenRead($zip)
    $names = @($z.Entries | ForEach-Object FullName)
    $texts = ($z.Entries | Where-Object { $_.Name -notlike '*.jpg' } | ForEach-Object { $s = New-Object IO.StreamReader $_.Open(); $s.ReadToEnd(); $s.Dispose() }) -join "`n"
    $z.Dispose()
    Check 'zip has the parts' (-not (Compare-Object @('report.md', 'logs/ArmaTAK-SADL.log', 'logs/dcs-gateway-lines.txt', 'settings/ArmaTAK-SADL.lua', 'screenshot.jpg') $names | Where-Object SideIndicator -eq '<=')) ($names -join ' ')
    foreach ($s in 'hunter2', 'SECRETTOKEN1', 'KEYKEYKEY', 'LEASEPATH99', 'CODE-1234', '203.0.113', 'private words') {
        Check "not in the zip or link: $s" (-not $texts.Contains($s) -and -not $link.Contains($s))
    }
    $body = [uri]::UnescapeDataString(($link -split '&body=')[1])
    Check 'marker first' ($body.StartsWith($ReportMarker) -and $texts.StartsWith($ReportMarker))
    Check 'facts' ($body.Contains('- Gateway: 0.9.0') -and $body.Contains('- DCS: 2.9.34.31370') -and $body.Contains('ACCESS_VIOLATION') -and $body.Contains('(armatak_sadl)')) $body
    Check 'newest log lines in the link' ($body.Contains('08:45:43.800'))
    Check 'title made from the text' ($link.Contains('title=%5BBug%5D%20It%20broke'))
    Check 'no label in the link' (-not $link.Contains('labels='))
    Check 'link length' ($link.Length -lt 6200) $link.Length
    $again = Save-Report $paths $r $null
    Check 'a second report gets its own file' ($again -ne $zip)
    foreach ($long in ('a' * 9000), ([char]::ConvertFromUtf32(0x1F600) * 4000), (([string][char]0x4E2D) * 9000)) {
        $l = New-Report @{ Title = $long; What = $long; Steps = $long; Expected = $long } $facts
        $u = Get-IssueUrl 'Some/repo' $l
        Check 'long report still fits' ($u.Length -lt 8000 -and $u.Contains('body=%3C%21--%20armatak') -or $u.Contains('body=%3C!--%20armatak')) $u.Length
    }
    $n = New-Report @{ Title = 'x'; What = ''; Settings = $false } $facts
    Check 'settings left out' ($n.Config.Count -eq 0)
    Check 'no repository' ((Error-Of { Get-IssueUrl '' $n }) -like '*no repository*')
    Check 'bad repository' (-not (Test-Repo "a/b`n") -and -not (Test-Repo 'a/b/c') -and -not (Test-Repo 'https://x') -and (Test-Repo 'Roborob1234/x-y.z'))

    # ------------------------------------------------------------ versions
    foreach ($v in @('0.10.0', '0.9.0', $true), @('0.9', '0.9.0', $false), @('0.9.0', '0.10', $false), @('1.0', '0.99.9.9', $true), @('0.9.0.1', '0.9.0', $true), @('', '0.9', $false)) {
        Check "$($v[0]) newer than $($v[1])" ((Test-Newer $v[0] $v[1]) -eq $v[2])
    }
    Check 'release address' ((Get-ReleaseUrl 'O/R' '1.2.0') -eq 'https://github.com/O/R/releases/download/v1.2.0/ArmaTAK-DCS-gateway-v1.2.0.zip')
    Check 'https only' ((Error-Of { Get-WebFile 'http://github.com/x' (Join-Path $tmp 'x') 10 }) -like '*https*')

    # ------------------------------------------------------------ update
    $key = New-Object System.Security.Cryptography.RSACryptoServiceProvider 3072; $key.PersistKeyInCsp = $false
    $other = New-Object System.Security.Cryptography.RSACryptoServiceProvider 3072; $other.PersistKeyInCsp = $false
    $source = [IO.File]::ReadAllText((Join-Path $root 'Install-Release.ps1'))
    $line = [regex]"(?m)^\`$PublicKeys = @\([^)]*\)"
    $checker = $line.Replace($source, "`$PublicKeys = @('$([Convert]::ToBase64String($key.ExportParameters($false).Modulus))')")
    # An install of 0.9.0 with settings, an add-on and another hook.
    function Reset-Install {
        Get-ChildItem $sg | Remove-Item -Recurse -Force
        Put 'Mods/tech/ArmaTAK-SADL/bin/armatak_sadl.dll' "MZ`0armatak_sadl 0.9.0`0"
        Put 'Mods/tech/ArmaTAK-SADL/lua/a.lua' 'old a'
        Put 'Mods/tech/ArmaTAK-SADL/lua/same.lua' 'same'
        Put 'Mods/tech/ArmaTAK-SADL/lua/my_addon.lua' 'my add-on'
        Put 'Mods/tech/ArmaTAK-SADL/launcher-settings.json' '{"dcs_exe":"mine"}'
        Put 'Mods/tech/ArmaTAK-SADL/Install-Release.ps1' $checker
        Put 'Scripts/Hooks/armatak_sadl_hook.lua' 'old hook'
        Put 'Scripts/Hooks/someone_else.lua' 'not ours'
        Put 'Config/ArmaTAK-SADL.lua' 'my settings'
    }
    # A release. $extra: more lines for its install.ps1. -> announcement and zip
    function New-Release([string]$version, [string]$extra = '', $with = $key, [string]$dll = $version) {
        $d = Join-Path $tmp ('rel-' + [Guid]::NewGuid().ToString('N'))
        $in = Join-Path $d 'ArmaTAK-DCS-gateway'
        $null = New-Item -ItemType Directory $in
        Set-Content (Join-Path $in 'install.ps1') (@'
param([string]$SavedGames, [string]$DcsExe, [switch]$NoShortcut)
$ErrorActionPreference = 'Stop'
$m = Join-Path $SavedGames 'Mods/tech/ArmaTAK-SADL'
Set-Content (Join-Path $m 'lua/a.lua') 'new a' -NoNewline
Set-Content (Join-Path $m 'lua/added.lua') 'added' -NoNewline
Set-Content (Join-Path $SavedGames 'Scripts/Hooks/armatak_sadl_hook.lua') 'new hook' -NoNewline
[IO.File]::WriteAllText((Join-Path $m 'bin/armatak_sadl.dll'), "MZ armatak_sadl DLLVERSION ")
'@.Replace('DLLVERSION', $dll) + "`n" + $extra)
        $zip = Join-Path $d "ArmaTAK-DCS-gateway-v$version.zip"
        Compress-Archive $in $zip
        $size = (Get-Item $zip).Length; $sha = (Get-FileHash $zip).Hash.ToLowerInvariant()
        $sig = $with.SignData([Text.Encoding]::UTF8.GetBytes("product=armatak-dcs-gateway`nversion=$version`nsize=$size`nsha256=$sha`n"),
            [System.Security.Cryptography.HashAlgorithmName]::SHA256, [System.Security.Cryptography.RSASignaturePadding]::Pkcs1)
        $json = Join-Path $d 'latest.json'
        [ordered]@{ product = 'armatak-dcs-gateway'; version = $version; size = $size; sha256 = $sha; signature = [Convert]::ToBase64String($sig) } | ConvertTo-Json | Set-Content $json
        @{ Json = $json; Zip = $zip }
    }
    function Announce($rel) { Read-Announcement $rel.Json (Join-Path $paths.Mod 'Install-Release.ps1') }
    # Must fail and leave every file as it was.
    function Check-Refused([string]$name, $rel, [string]$why, $a = $null) {
        Reset-Install
        if (-not $a) { $a = Announce $rel }
        $before = Get-All
        $m = Error-Of { Install-Update $paths $a $rel.Zip $true $null }
        Check "$name is refused" ($m -like "*$why*") $m
        Check "$name changes nothing" ((Get-All) -ceq $before)
        Check "$name leaves no undo" (-not (Get-UndoInfo $paths))
    }

    Reset-Install
    $good = New-Release '0.10.0'
    $a = Announce $good
    Check 'signed release' ($a.Signed -and $a.Version -eq '0.10.0' -and $a.Size -gt 0)
    Check 'no undo before the first update' (-not (Get-UndoInfo $paths))
    $before = Get-All
    $m = Error-Of { Install-Update $paths $a $good.Zip $true $null }
    Check 'update installs' ($m -eq 'ok' -and (Get-InstalledVersion $paths) -eq '0.10.0') $m
    Check 'new files are in' ((Get-Text 'Mods/tech/ArmaTAK-SADL/lua/a.lua') -eq 'new a' -and (Get-Text 'Scripts/Hooks/armatak_sadl_hook.lua') -eq 'new hook')
    Check 'user files are untouched' ((Get-Text 'Config/ArmaTAK-SADL.lua') -eq 'my settings' -and (Get-Text 'Mods/tech/ArmaTAK-SADL/lua/my_addon.lua') -eq 'my add-on' -and
        (Get-Text 'Scripts/Hooks/someone_else.lua') -eq 'not ours' -and (Get-Text 'Mods/tech/ArmaTAK-SADL/launcher-settings.json') -eq '{"dcs_exe":"mine"}')
    $u = Get-UndoInfo $paths
    Check 'undo offered' ($u -and $u.From -eq '0.9.0' -and $u.To -eq '0.10.0' -and $u.Added.Count -eq 1) ($u | ConvertTo-Json -Compress)

    # did the new version start in DCS?
    $opened = { param($min) Put 'Logs/dcs.log' "=== Log opened UTC $([DateTime]::UtcNow.AddMinutes($min).ToString('yyyy-MM-dd HH:mm:ss'))`n" }
    & $opened -60
    Check 'DCS not run since the update' (-not (Test-UpdateDidNotStart $paths))
    $j = Read-Json $paths.LastUpdate; $j.installed = [DateTime]::UtcNow.AddHours(-2).ToString('o'); Write-Json $paths.LastUpdate $j
    Check 'the new version did not start' (Test-UpdateDidNotStart $paths)
    Put 'Logs/ArmaTAK-SADL.log' "08:00:00.000 armatak_sadl 0.10.0 loaded`n"
    Check 'the new version started' (-not (Test-UpdateDidNotStart $paths))
    & $opened -1
    Check 'DCS is still starting' (-not (Test-UpdateDidNotStart $paths))
    Remove-Item (Join-Path $sg 'Logs') -Recurse

    Put 'Config/ArmaTAK-SADL.lua' 'my newer settings'
    Put 'Mods/tech/ArmaTAK-SADL/lua/later_addon.lua' 'added by hand'
    Check 'go back' ((Undo-Update $paths) -eq '0.9.0' -and (Get-InstalledVersion $paths) -eq '0.9.0')
    Check 'go back keeps newer user files' ((Get-Text 'Config/ArmaTAK-SADL.lua') -eq 'my newer settings' -and (Get-Text 'Mods/tech/ArmaTAK-SADL/lua/later_addon.lua') -eq 'added by hand')
    Put 'Config/ArmaTAK-SADL.lua' 'my settings'; Remove-Item (Join-Path $sg 'Mods/tech/ArmaTAK-SADL/lua/later_addon.lua')
    Check 'go back restores every file' ((Get-All) -ceq $before)
    Check 'go back only once' ((Error-Of { Undo-Update $paths }) -like '*no earlier version*')
    $null = Install-Update $paths (Announce $good) $good.Zip $true $null
    Put 'Mods/tech/ArmaTAK-SADL/bin/armatak_sadl.dll' "MZ armatak_sadl 0.11.0 "
    Check 'no undo after another install by hand' (-not (Get-UndoInfo $paths))

    Check-Refused 'an older release' (New-Release '0.8.0') 'not newer'
    Check-Refused 'the same version' (New-Release '0.9.0') 'not newer'
    Check-Refused 'a release signed with another key' (New-Release '0.10.0' '' $other) 'not signed'
    $e = New-Release '0.10.0'; [IO.File]::WriteAllText($e.Json, [IO.File]::ReadAllText($e.Json).Replace('0.10.0', '0.12.0'))
    Check-Refused 'an edited version' $e 'not signed'
    # the version file is right but the zip is not; with the check above skipped, the installer still refuses
    $e = New-Release '0.10.0' '' $other; $fake = @{ Version = '0.10.0'; Size = 1; Signed = $true; Json = [IO.File]::ReadAllText($e.Json) }
    Check-Refused 'a wrong signature, checked again' $e 'not made with' $fake
    $e = New-Release '0.10.0'; $b = [IO.File]::ReadAllBytes($e.Zip); $b[60] = $b[60] -bxor 1; [IO.File]::WriteAllBytes($e.Zip, $b)
    Check-Refused 'a changed zip' $e 'not the file that was signed'
    $e = New-Release '0.10.0'; $b = [IO.File]::ReadAllBytes($e.Zip); [IO.File]::WriteAllBytes($e.Zip, $b[0..200])
    Check-Refused 'a cut-off zip' $e 'not the file that was signed'
    Check-Refused 'an installer that fails halfway' (New-Release '0.10.0' 'throw "disk full"') 'disk full'
    Check-Refused 'an installer that asks a question' (New-Release '0.10.0' '$x = Read-Host "well"; if (-not $x) { throw "no answer" }') 'no answer'
    Check-Refused 'a release with another DLL' (New-Release '0.10.0' '' $key '0.9.5') 'says it is 0.9.5'
    Check-Refused 'a release that spoils the settings and fails' (New-Release '0.10.0' 'Set-Content (Join-Path $SavedGames "Config/ArmaTAK-SADL.lua") "gone"; throw "spoiled"') 'spoiled'
    $rude = New-Release '0.10.0' 'Set-Content (Join-Path $SavedGames "Config/ArmaTAK-SADL.lua") "gone"'
    Reset-Install
    $null = Install-Update $paths (Announce $rude) $rude.Zip $true $null
    Check 'settings go back when an installer changes them' ((Get-Text 'Config/ArmaTAK-SADL.lua') -eq 'my settings')
    $BusyProcesses = @((Get-Process -Id $PID).Name)
    Check-Refused 'an update while DCS runs' $good 'close'
    $BusyProcesses = @('no-such-process')

    # a file that another program holds (only Windows locks files like this)
    if ($env:OS -eq 'Windows_NT') {
        Reset-Install
        $before = Get-All
        $f = [IO.File]::Open((Join-Path $sg 'Scripts/Hooks/armatak_sadl_hook.lua'), 'Open', 'Read', 'Read')
        try { $m = Error-Of { Install-Update $paths (Announce $good) $good.Zip $true $null } } finally { $f.Dispose() }
        Check 'a locked file puts everything back' ($m -like 'Nothing was changed*' -and (Get-All) -ceq $before) $m
        Install-Update $paths (Announce $good) $good.Zip $true $null
        $before = Get-All
        $f = [IO.File]::Open((Join-Path $sg 'Scripts/Hooks/armatak_sadl_hook.lua'), 'Open', 'Read', 'Read')
        try { $m = Error-Of { Undo-Update $paths } } finally { $f.Dispose() }
        Check 'a locked file stops go back' ($m -like 'Nothing was changed*' -and (Get-All) -ceq $before) $m
        Check 'go back works after that' ((Undo-Update $paths) -eq '0.9.0')
    }

    # Open Mod Manager installed it: no update and no go back, whatever is there to install
    $marker = Join-Path $sg 'Mods/tech/ArmaTAK-SADL/installed-by-omm.txt'
    Reset-Install
    Write-Text $marker 'x'
    $before = Get-All
    $m = Error-Of { Install-Update $paths (Announce $good) $good.Zip $true $null }
    Check 'an OMM install is not updated' ($m -like '*Open Mod Manager*' -and (Get-All) -ceq $before) $m
    Remove-Item $marker
    Install-Update $paths (Announce $good) $good.Zip $true $null
    Check 'go back is offered without OMM' ([bool](Get-UndoInfo $paths))
    Write-Text $marker 'x'
    $before = Get-All
    $m = Error-Of { Undo-Update $paths }
    Check 'no go back on an OMM install' ($m -like '*no earlier version*' -and -not (Get-UndoInfo $paths) -and (Get-All) -ceq $before) $m

    # ------------------------------------------------------------ status.json for the HELP tab
    Reset-Install
    function Get-Announcement { $script:asked++; if ($script:offline) { throw 'no network' }; @{ Version = '0.10.0'; Signed = $true } }
    $script:asked = 0; $script:offline = $true
    Update-Status $paths 'O/R'
    $s = Read-Json $paths.Status
    Check 'offline is quiet' ($s.current -eq '0.9.0' -and $s.latest -eq '' -and $s.checked -eq 0 -and -not $s.crash)
    $script:offline = $false
    Update-Status $paths 'O/R'; $s = Read-Json $paths.Status
    Check 'new version found' ($s.latest -eq '0.10.0' -and $s.signed)
    Move-Item $paths.Status "$($paths.Status).seen"
    Update-Status $paths 'O/R'; $s = Read-Json $paths.Status
    Check 'asks once a day' ($script:asked -eq 2 -and $s.latest -eq '0.10.0')
    Put 'Logs/dcs.20261222-100000.crash' "# x`n(armatak_sadl): y"
    Update-Status $paths 'O/R'
    Check 'crash offered' (Read-Json $paths.Status).crash
    Update-Status $paths 'O/R'
    Check 'crash offered once' (-not (Read-Json $paths.Status).crash)
    Set-Setting $paths 'auto_check' $false
    Remove-Item $paths.Status, "$($paths.Status).seen"
    Update-Status $paths 'O/R'
    Check 'switched off' ($script:asked -eq 2 -and -not (Read-Json $paths.Status).auto)
    Put 'Logs/dcs.20261222-110000.crash' "# x`n(DCS): y"
    Update-Status $paths ''
    Check 'a crash without the gateway is not offered' (-not (Read-Json $paths.Status).crash)

    # An OMM install: nothing is looked up or announced, crashes are still offered, reports say it
    Set-Setting $paths 'auto_check' $true
    Write-Json $paths.Status @{ latest = '0.10.0'; signed = $true; checked = 0 }
    Put 'Logs/dcs.20261222-120000.crash' "# x`n(armatak_sadl): y"
    Check 'reports of other installs do not name OMM' (-not ((Get-ReportFacts $paths).State -match 'Open Mod Manager'))
    Put 'Mods/tech/ArmaTAK-SADL/installed-by-omm.txt' 'x'
    Update-Status $paths 'O/R'; $s = Read-Json $paths.Status
    Check 'OMM install: no update check' ($s.omm -and $script:asked -eq 2 -and $s.latest -eq '' -and $s.crash) ($s | ConvertTo-Json)
    $f = Get-ReportFacts $paths
    Check 'OMM install: the report says so' ($f.State[0] -like 'Gateway: 0.9.0, installed by Open Mod Manager') $f.State[0]
    $zip = Save-Report $paths (New-Report @{ Title = 'T'; What = 'W'; Settings = $true } $f) $null
    Check 'OMM install: a report is saved' (Test-Path -LiteralPath $zip)
    Remove-Item (Join-Path $sg 'Mods/tech/ArmaTAK-SADL/installed-by-omm.txt')

    # ------------------------------------------------------------ what install.ps1 puts in place
    $ps = [IO.File]::ReadAllText((Join-Path $root 'install.ps1'))
    Check 'install.ps1 copies the tools' ($ps.Contains('Gateway-Tools.ps1') -and $ps.Contains('Gateway-Lib.ps1') -and $ps.Contains('Install-Release.ps1'))

    if ($Window) {
        $shots = Join-Path ([IO.Path]::GetTempPath()) 'armatak-tools-window'
        $null = New-Item -ItemType Directory -Force $shots
        $r = Invoke-Script (Join-Path $root 'launcher/Gateway-Tools.ps1') @('-SavedGames', $sg, '-SelfTest', $shots) $null 60
        Check 'the window opens' ($r.Code -eq 0 -and (Test-Path (Join-Path $shots 'Updates.png'))) $r.Output
        $ommShots = Join-Path $shots 'omm'
        $null = New-Item -ItemType Directory -Force $ommShots
        Put 'Mods/tech/ArmaTAK-SADL/installed-by-omm.txt' 'x'
        $r = Invoke-Script (Join-Path $root 'launcher/Gateway-Tools.ps1') @('-SavedGames', $sg, '-SelfTest', $ommShots) $null 60
        Check 'the window opens for an OMM install' ($r.Code -eq 0 -and (Test-Path (Join-Path $ommShots 'Updates.png'))) $r.Output
        Write-Host "window pictures: $shots"
    }
    $left = @(Get-ChildItem ([IO.Path]::GetTempPath()) -Filter 'armatak-tools-*' | Where-Object Name -ne 'armatak-tools-window')
    Check 'temp files removed' ($left.Count -eq 0)
}
finally { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue }
Write-Host "$script:passed passed, $script:failed failed"
if ($script:failed) { exit 1 }
