# Tests setup\DCS-Data-Gateway-Pilot-Setup.cmd on temp folders only: no download, nothing
# installed outside the temp folder, and a stand-in install.ps1 signed with a test key.
#   powershell -ExecutionPolicy Bypass -File tests\test_pilot_setup.ps1
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
$cmd = [IO.Path]::Combine($root, 'setup', 'DCS-Data-Gateway-Pilot-Setup.cmd')
$text = [IO.File]::ReadAllText($cmd)
$body = $text.Substring($text.IndexOf('#POWERSHELL' + '-PART#'))
$onWindows = [Environment]::OSVersion.Platform -eq 'Win32NT'
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

$script:passed = 0; $script:failed = 0
function Check([string]$name, [bool]$ok, $detail = '') {
    if ($ok) { $script:passed++ } else { $script:failed++; Write-Host "FAIL $name $detail" }
}
function Join([string]$a, [string]$b) { [IO.Path]::Combine($a, $b.Replace('/', [IO.Path]::DirectorySeparatorChar)) }
function Put([string]$path, [string]$content = '') {
    [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path)) | Out-Null
    [IO.File]::WriteAllText($path, $content)
}

Check 'the file is plain ASCII' ($text -notmatch '[^\x00-\x7F]')
Check 'the file has Windows line ends' ($text.Contains("`r`n") -and $text -notmatch '(?<!\r)\n')

# the keys and the checks are Install-Release.ps1's, to the letter
$release = [IO.File]::ReadAllText((Join $root 'Install-Release.ps1')) -replace "`r", ''
$mine = $text -replace "`r", ''
$keys = [regex]'(?ms)^\$PublicKeys = @\(.*?^\)'
Check 'the same release keys' ($keys.Match($release).Value -and $keys.Match($mine).Value -ceq $keys.Match($release).Value)
foreach ($n in 'Get-SignedText', 'Test-Signature', 'Read-SignedFile', 'Confirm-Release', 'Get-InstalledVersion') {
    $f = [regex]"(?ms)^function $n\b.*?^\}"
    Check "the same $n" ($f.Match($release).Value -and $f.Match($mine).Value -ceq $f.Match($release).Value)
}

$temp = Join ([IO.Path]::GetTempPath()) ('dgs-pilot-test-' + [guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($temp) | Out-Null
try {
    function New-Key {
        $k = New-Object System.Security.Cryptography.RSACryptoServiceProvider 3072
        $k.PersistKeyInCsp = $false
        $k
    }
    $key = New-Key; $other = New-Key
    $public = [Convert]::ToBase64String($key.ExportParameters($false).Modulus)
    $setup = [scriptblock]::Create($keys.Replace(($body -replace "`r", ''), "`$PublicKeys = @('$public')"))
    function Sign([string]$zip, [string]$to, [string]$version, $with = $key) {
        $size = (Get-Item -LiteralPath $zip).Length
        $sha = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant()
        $signed = "product=armatak-dcs-gateway`nversion=$version`nsize=$size`nsha256=$sha`n"
        $sig = $with.SignData([Text.Encoding]::UTF8.GetBytes($signed), [System.Security.Cryptography.HashAlgorithmName]::SHA256, [System.Security.Cryptography.RSASignaturePadding]::Pkcs1)
        Put $to ([ordered]@{ product = 'armatak-dcs-gateway'; version = $version; size = $size; sha256 = $sha; signature = [Convert]::ToBase64String($sig) } | ConvertTo-Json)
    }

    # A release whose installer writes down what it was given.
    $rel = Join $temp 'build/ArmaTAK-DCS-gateway-v0.9.1'
    Put (Join $rel 'install.ps1') @'
param([string]$SavedGames, [string]$DcsExe, [switch]$NoShortcut, [switch]$NoDriver, [switch]$InstallDriver, [switch]$Uninstall)
[IO.File]::WriteAllText((Join-Path $SavedGames 'ran.txt'), "uninstall=$Uninstall noshortcut=$NoShortcut nodriver=$NoDriver driver=$InstallDriver exe=$DcsExe keyboard=$(-not [Console]::IsInputRedirected)")
'@
    $zip = Join $temp 'release.zip'
    [IO.Compression.ZipFile]::CreateFromDirectory((Join $temp 'build'), $zip)
    $json = Join $temp 'latest.json'
    Sign $zip $json '0.9.1'

    # names with a space, & ' ( ) and an accent
    $odd = "Ren$([char]0xE9) & O'Brien (1)"
    function New-Pc([string]$name, [string[]]$dcsFolders = @('DCS')) {
        $pc = Join $temp "$name/$odd"
        $p = @{ Saved = (Join $pc 'Saved Games'); Docs = (Join $pc 'Documents'); AppData = (Join $pc 'AppData'); Log = (Join $pc 'setup.log') }
        foreach ($d in $p.Saved, $p.Docs, $p.AppData) { [IO.Directory]::CreateDirectory($d) | Out-Null }
        foreach ($f in $dcsFolders) { Put (Join $p.Saved "$f/Config/options.lua") 'options = {}' }
        $p.Dcs = Join $p.Saved 'DCS'
        $p
    }
    function Run($pc, [hashtable]$more = @{}, [scriptblock]$script = $setup) {
        if ([IO.File]::Exists($pc.Log)) { [IO.File]::Delete($pc.Log) }
        $ran = Join $pc.Dcs 'ran.txt'
        if ([IO.File]::Exists($ran)) { [IO.File]::Delete($ran) }
        $a = @{ SavedGames = $pc.Saved; Documents = $pc.Docs; AppData = $pc.AppData; LogPath = $pc.Log
                LatestJson = $json; Zip = $zip; NoTgp = $true; GetProcesses = { }; Quiet = $true }
        foreach ($k in $more.Keys) { $a[$k] = $more[$k] }
        $code = @(& $script @a 6>$null)[-1]
        @{ Code = $code; Log = [IO.File]::ReadAllText($pc.Log); Ran = $(if ([IO.File]::Exists($ran)) { [IO.File]::ReadAllText($ran) }) }
    }
    # the installed gateway, as far as the setup looks at it
    function Set-Installed($pc, [string]$version) { Put (Join $pc.Dcs 'Mods/tech/ArmaTAK-SADL/bin/armatak_sadl.dll') "stand-in armatak_sadl $version" }

    $pc = New-Pc 'fresh' @('DCS', 'DCS.release_server')
    $r = Run $pc @{ NoShortcut = $true; DcsExe = 'E:\DCS World\bin\DCS.exe' }
    Check 'a new install' ($r.Code -eq 0) $r.Log
    Check 'the installer got the choices, and no keyboard' ($r.Ran -ceq 'uninstall=False noshortcut=True nodriver=True driver=False exe=E:\DCS World\bin\DCS.exe keyboard=False') $r.Ran
    Check 'the server folder is left alone' (-not [IO.File]::Exists((Join $pc.Saved 'DCS.release_server/ran.txt')))
    $r = Run $pc @{ Remove = $true }
    Check 'remove' ($r.Code -eq 0 -and $r.Ran -like 'uninstall=True *nodriver=False driver=False*') $r.Ran

    $pc = New-Pc 'older'; Set-Installed $pc '0.9.0'
    $r = Run $pc
    Check 'an update' ($r.Code -eq 0 -and $r.Ran) $r.Log

    $pc = New-Pc 'newer'; Set-Installed $pc '0.10.0'
    $r = Run $pc
    Check 'a newer copy is kept' ($r.Code -eq 10 -and -not $r.Ran -and $r.Log -like '*Kept the version you have*')
    $r = Run $pc @{ Answers = @('Yes') }
    Check 'unless the pilot says so' ($r.Code -eq 0 -and $r.Ran)

    $pc = New-Pc 'omm'; Set-Installed $pc '0.9.0'
    Put (Join $pc.Dcs 'Mods/tech/ArmaTAK-SADL/installed-by-omm.txt') 'omm'
    $r = Run $pc
    Check 'an Open Mod Manager copy (marker)' ($r.Code -eq 10 -and -not $r.Ran -and $r.Log -like '*press Uninstall*')
    $r = Run $pc @{ Remove = $true }
    Check 'and it is not removed behind its back' ($r.Code -eq 10 -and -not $r.Ran)

    $pc = New-Pc 'omm081'; Set-Installed $pc '0.8.1'
    $hub = Join $pc.Docs 'Open Mod Manager/DCS hub'
    Put (Join $hub 'hub.omx') '<?xml version="1.0"?><Open_Mod_Manager_Hub><uuid>1</uuid></Open_Mod_Manager_Hub>'
    Put (Join $hub 'DCS/channel.omx') "<?xml version=`"1.0`"?><Open_Mod_Manager_Channel><install>$([Security.SecurityElement]::Escape($pc.Dcs))</install></Open_Mod_Manager_Channel>"
    $backup = Join $hub 'DCS/Backup/ArmaTAK-DCS-Gateway_v0.8.1'
    [IO.Directory]::CreateDirectory($backup) | Out-Null
    $r = Run $pc
    Check 'an Open Mod Manager copy (0.8.1, no marker)' ($r.Code -eq 10 -and -not $r.Ran -and $r.Log -like '*press Uninstall*') $r.Log
    [IO.Directory]::Delete($backup)
    $r = Run $pc
    Check 'after uninstalling there' ($r.Code -eq 0 -and $r.Ran)

    $pc = New-Pc 'running'
    $r = Run $pc @{ GetProcesses = { New-Object PSObject -Property @{ Name = 'DCS'; Path = '' } } }
    Check 'DCS is running' ($r.Code -eq 10 -and -not $r.Ran -and $r.Log -like '*DCS is running*')

    $pc = New-Pc 'none' @()
    $r = Run $pc
    Check 'no DCS folder' ($r.Code -eq 10 -and $r.Log -like '*No DCS folder*')

    $pc = New-Pc 'changed'
    $bad = Join $temp 'bad.zip'
    [byte[]]$b = [IO.File]::ReadAllBytes($zip); $b[40] = $b[40] -bxor 1; [IO.File]::WriteAllBytes($bad, $b)
    $r = Run $pc @{ Zip = $bad }
    Check 'a changed zip is not run' ($r.Code -eq 10 -and -not $r.Ran -and $r.Log -like '*not the file that was signed*')
    $forged = Join $temp 'forged.json'
    Sign $zip $forged '0.9.1' $other
    $r = Run $pc @{ LatestJson = $forged }
    Check 'another key' ($r.Code -eq 10 -and -not $r.Ran -and $r.Log -like '*not made with*')
    $r = Run $pc @{} ([scriptblock]::Create($body))
    Check 'the real keys refuse a test release' ($r.Code -eq 10 -and -not $r.Ran -and $r.Log -like '*not made with*')

    $failing = Join $temp 'failing/ArmaTAK-DCS-gateway-v0.9.1'
    Put (Join $failing 'install.ps1') 'throw "Cannot replace the DLL (close DCS first)"'
    $failZip = Join $temp 'failing.zip'; $failJson = Join $temp 'failing.json'
    [IO.Compression.ZipFile]::CreateFromDirectory((Join $temp 'failing'), $failZip)
    Sign $failZip $failJson '0.9.1'
    $r = Run (New-Pc 'fails') @{ Zip = $failZip; LatestJson = $failJson }
    Check 'the installer fails' ($r.Code -eq 10 -and $r.Log -like '*installer in the release failed*') $r.Log

    # DCS Video Downlink: the same file saying 'video', its own signed name and release tags
    $videoSetup = [scriptblock]::Create($setup.ToString().Replace("`$edition = 'gateway'", "`$edition = 'video'"))
    $vrel = Join $temp 'video/DCS-Video-Downlink-v1.1.0'
    Put (Join $vrel 'install.ps1') @'
param([string]$SavedGames, [string]$DcsExe, [switch]$NoShortcut, [switch]$NoDriver, [switch]$InstallDriver, [switch]$Uninstall, [switch]$ReplaceGateway)
[IO.File]::WriteAllText((Join-Path $SavedGames 'ran.txt'), "uninstall=$Uninstall replace=$ReplaceGateway")
'@
    $vzip = Join $temp 'video.zip'; $vjson = Join $temp 'video.json'; $list = Join $temp 'releases.json'
    [IO.Compression.ZipFile]::CreateFromDirectory((Join $temp 'video'), $vzip)
    function Sign-Video([string]$version, [string]$to) {
        $size = (Get-Item -LiteralPath $vzip).Length
        $sha = (Get-FileHash -LiteralPath $vzip -Algorithm SHA256).Hash.ToLowerInvariant()
        $signed = "product=dcs-video-downlink`nversion=$version`nsize=$size`nsha256=$sha`n"
        $sig = $key.SignData([Text.Encoding]::UTF8.GetBytes($signed), [System.Security.Cryptography.HashAlgorithmName]::SHA256, [System.Security.Cryptography.RSASignaturePadding]::Pkcs1)
        Put $to ([ordered]@{ product = 'dcs-video-downlink'; version = $version; size = $size; sha256 = $sha; signature = [Convert]::ToBase64String($sig) } | ConvertTo-Json)
    }
    Sign-Video '1.10.0' $vjson
    Put $list '[{"tag_name":"v9.0.0","draft":false},{"tag_name":"video-v1.9.0","draft":false},{"tag_name":"video-v1.10.0","draft":false},{"tag_name":"video-v2.0.0","draft":true}]'
    $v = @{ Zip = $vzip; LatestJson = $vjson; ReleasesJson = $list }
    $pc = New-Pc 'video'
    $r = Run $pc $v $videoSetup
    Check 'video: the newest video release, not a draft or the gateway' ($r.Code -eq 0 -and $r.Log -like '*Newest release: 1.10.0*' -and $r.Ran -ceq 'uninstall=False replace=False') $r.Log
    $r = Run $pc ($v + @{ Remove = $true }) $videoSetup
    Check 'video: nothing to remove' ($r.Code -eq 10 -and -not $r.Ran)
    Put (Join $pc.Dcs 'Mods/tech/ArmaTAK-SADL/bin/armatak_sadl.dll') 'stand-in video_downlink 1.9.0'
    $r = Run $pc ($v + @{ Remove = $true }) $videoSetup
    Check 'video: remove' ($r.Code -eq 0 -and $r.Ran -like 'uninstall=True*') $r.Log
    Put (Join $pc.Dcs 'Scripts/Hooks/armatak_dl_composer_hook.lua') 'full'
    $r = Run $pc $v $videoSetup
    Check 'video: the full gateway is kept' ($r.Code -eq 10 -and -not $r.Ran -and $r.Log -like '*Kept the gateway*')
    $r = Run $pc ($v + @{ Answers = @('Yes') }) $videoSetup
    Check 'video: or replaced on a Yes' ($r.Code -eq 0 -and $r.Ran -ceq 'uninstall=False replace=True') $r.Log
    $r = Run (New-Pc 'crossed') @{ Zip = $vzip; LatestJson = $vjson }
    Check 'the gateway setup refuses a video release' ($r.Code -eq 10 -and -not $r.Ran -and $r.Log -like "*for 'dcs-video-downlink'*")
    $r = Run (New-Pc 'crossed2') @{ ReleasesJson = $list } $videoSetup
    Check 'the video setup refuses a gateway release' ($r.Code -eq 10 -and -not $r.Ran) $r.Log
    Sign-Video '1.0.0' (Join $temp 'old.json')
    $v.LatestJson = Join $temp 'old.json'
    $r = Run (New-Pc 'relabelled') $v $videoSetup
    Check 'video: an old signature under a new tag' ($r.Code -eq 10 -and -not $r.Ran -and $r.Log -like '*carries the signature of*')

    if ($onWindows) {
        # the file as a double-click runs it, as far as the self test
        $env:DGS_SELFTEST = '1'
        try { $out = "$(& $env:ComSpec /c "`"$cmd`"")" } finally { Remove-Item Env:DGS_SELFTEST }
        Check 'the .cmd starts its PowerShell part' ($LASTEXITCODE -eq 0 -and $out -like '*self test ok*') $out
    }
} finally { Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue }
Write-Host "$script:passed passed, $script:failed failed"
if ($script:failed) { exit 1 }
