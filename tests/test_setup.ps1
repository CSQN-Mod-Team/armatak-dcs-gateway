# Tests setup\DCS-Data-Gateway-Setup.cmd on temp folders only: no window, no
# download, nothing started, no shortcut outside the temp folder.
#   powershell -ExecutionPolicy Bypass -File tests\test_setup.ps1
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
$cmd = [IO.Path]::Combine($root, 'setup', 'DCS-Data-Gateway-Setup.cmd')
$text = [IO.File]::ReadAllText($cmd)
$setup = [scriptblock]::Create($text.Substring($text.IndexOf('#POWERSHELL' + '-PART#')))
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
function Xml([string]$path) { $d = New-Object Xml.XmlDocument; $d.LoadXml([IO.File]::ReadAllText($path)); $d }

$temp = Join ([IO.Path]::GetTempPath()) ('dgs-test-' + [guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($temp) | Out-Null

# A stand-in for the portable Open Mod Manager zip, with backslashes like the real one.
$zip = Join $temp 'omm.zip'
$z = [IO.Compression.ZipFile]::Open($zip, 'Create')
foreach ($n in 'OpenModMan_x64\OpenModMan-p.exe', 'OpenModMan_x64\LICENSE') {
    $w = New-Object IO.StreamWriter($z.CreateEntry($n).Open()); $w.Write("stand-in $n"); $w.Dispose()
}
$z.Dispose()
$zipHash = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant()

# One made-up PC: names with a space, & ' ( ) and an accent.
$odd = "Ren$([char]0xE9) & O'Brien (1)"
function New-Pc([string]$name, [string[]]$dcsFolders = @('DCS')) {
    $pc = Join $temp "$name/$odd"
    $p = @{ Root = $pc; Saved = (Join $pc 'Saved Games'); Docs = (Join $pc 'Documents'); AppData = (Join $pc 'AppData')
            Desktop = (Join $pc 'Desktop'); Programs = (Join $pc 'Programs'); Log = (Join $pc 'setup.log') }
    foreach ($d in $p.Saved, $p.Docs, $p.AppData, $p.Desktop, $p.Programs) { [IO.Directory]::CreateDirectory($d) | Out-Null }
    foreach ($f in $dcsFolders) { Put (Join $p.Saved "$f/Config/options.lua") 'options = {}' }
    $p.Base = Join $p.Docs 'Open Mod Manager'
    $p.Hub = Join $p.Base 'DCS hub/hub.omx'
    $p.Channel = Join $p.Base 'DCS hub/DCS/channel.omx'
    $p.Config = Join $p.Base 'OpenModMan_x64/config.xml'
    $p
}
function Run($pc, [string[]]$answers = @('OK', 'OK'), $more = @{}) {
    if ([IO.File]::Exists($pc.Log)) { [IO.File]::Delete($pc.Log) }
    $a = @{ SavedGames = $pc.Saved; Documents = $pc.Docs; AppData = $pc.AppData; Desktop = $pc.Desktop
            ProgramDirs = @($pc.Programs); LogPath = $pc.Log; OmmZip = $zip; OmmSha256 = $zipHash
            Answers = $answers; GetProcesses = { }; Quiet = $true; NoStart = $true }
    foreach ($k in $more.Keys) { $a[$k] = $more[$k] }
    $code = @(& $setup @a 6>$null)[-1]
    @{ Code = $code; Log = [IO.File]::ReadAllText($pc.Log) }
}
function Snapshot([string]$dir) {
    if (-not [IO.Directory]::Exists($dir)) { return '' }
    (@(Get-ChildItem -LiteralPath $dir -Recurse -Force | ForEach-Object FullName | Sort-Object | ForEach-Object {
        if ([IO.File]::Exists($_)) { "$_ " + [IO.File]::ReadAllText($_) } else { $_ } }) -join "`n")
}
# A hub and channel as Open Mod Manager's own wizard would leave them
function New-Hub([string]$dir, [string]$target, [string]$repository = '') {
    $hub = Join $dir 'hub.omx'
    Put $hub '<?xml version="1.0"?><Open_Mod_Manager_Hub><uuid>1</uuid><title>Mine</title></Open_Mod_Manager_Hub>'
    Put (Join $dir 'My DCS/channel.omx') ("<?xml version=`"1.0`"?>`n<Open_Mod_Manager_Channel>`n  <uuid>2</uuid>`n  <title index=`"0`">My DCS</title>`n" +
        "  <install>$([Security.SecurityElement]::Escape($target))</install>`n  <network>$repository</network>`n</Open_Mod_Manager_Channel>")
    $hub
}
function Set-InstalledConfig($pc, [string]$hub, [string]$list = 'recent_list') {
    Put (Join $pc.AppData 'Open Mod Manager/config.xml') "<?xml version=`"1.0`"?><Open_Mod_Manager_Main><$list><path>$([Security.SecurityElement]::Escape($hub))</path></$list></Open_Mod_Manager_Main>"
}
$ourRepo = '<repository base="https://omm.clearedhot.ca" name="default" title="CSQN mods" />'

try {
    Check 'the file is plain ASCII' ($text -notmatch '[^\x00-\x7F]')
    Check 'the file has Windows line ends' ($text.Contains("`r`n") -and $text -notmatch '(?<!\r)\n')

    # fresh set-up
    $pc = New-Pc 'fresh'
    $dcs = Join $pc.Saved 'DCS'
    $before = Snapshot $dcs
    $r = Run $pc
    Check 'fresh: succeeds' ($r.Code -eq 0) $r.Log
    Check 'fresh: OMM unpacked' ([IO.File]::Exists((Join $pc.Base 'OpenModMan_x64/OpenModMan-p.exe')))
    Check 'fresh: hub parses' ((Xml $pc.Hub).Open_Mod_Manager_Hub.title -eq 'DCS')
    $c = Xml $pc.Channel
    Check 'fresh: channel targets DCS, special characters kept' ($c.Open_Mod_Manager_Channel.install -eq [IO.Path]::GetFullPath($dcs)) $c.Open_Mod_Manager_Channel.install
    Check 'fresh: our repository' ($c.SelectSingleNode('/*/network/repository').GetAttribute('base') -eq 'https://omm.clearedhot.ca')
    Check 'fresh: Library and Backup' ([IO.Directory]::Exists((Join $pc.Base 'DCS hub/DCS/Library')) -and [IO.Directory]::Exists((Join $pc.Base 'DCS hub/DCS/Backup')))
    Check 'fresh: opens the hub at start' ((Xml $pc.Config).SelectSingleNode('/*/start_list[@enable="1"]/path').InnerText -eq $pc.Hub)
    Check 'fresh: DCS folder untouched' ((Snapshot $dcs) -ceq $before)
    Check 'fresh: no leftovers' (@([IO.Directory]::GetDirectories($pc.Base, 'unpack-*')).Count -eq 0)
    if ($onWindows) {
        $link = Join $pc.Desktop 'Open Mod Manager.lnk'
        Check 'fresh: shortcut' ([IO.File]::Exists($link))
        if ([IO.File]::Exists($link)) {
            $l = (New-Object -ComObject WScript.Shell).CreateShortcut($link)
            Check 'fresh: shortcut starts in the OMM folder' ($l.WorkingDirectory -eq (Join $pc.Base 'OpenModMan_x64')) $l.WorkingDirectory
        }
    }

    # second run: nothing changes, no download needed
    $all = Snapshot $pc.Base
    $r = Run $pc @('OK', 'OK') @{ OmmZip = (Join $temp 'not there.zip') }
    Check 'again: succeeds' ($r.Code -eq 0) $r.Log
    Check 'again: nothing changed' ((Snapshot $pc.Base) -ceq $all)
    # ... even while Open Mod Manager runs
    $r = Run $pc @('OK', 'OK') @{ GetProcesses = { New-Object PSObject -Property @{ Name = 'OpenModMan-p'; Path = $null } } }
    Check 'again with OMM running: just opens' ($r.Code -eq 0 -and $r.Log -notlike '*Open Mod Manager is running*') $r.Log

    # cancel, no DCS folder, DCS running
    $pc = New-Pc 'cancel'
    $r = Run $pc @('Cancel')
    Check 'cancel: stops with nothing made' ($r.Code -eq 10 -and -not [IO.Directory]::Exists($pc.Base))
    $pc = New-Pc 'nodcs' @()
    $r = Run $pc
    Check 'no DCS folder: says to start DCS' ($r.Code -eq 10 -and $r.Log -like '*Start DCS once*' -and -not [IO.Directory]::Exists($pc.Base)) $r.Log
    $pc = New-Pc 'running'
    $dcsOn = { New-Object PSObject -Property @{ Name = 'DCS'; Path = $null } }
    $r = Run $pc @('OK', 'Cancel') @{ GetProcesses = $dcsOn }
    Check 'DCS running: cancel stops' ($r.Code -eq 10 -and $r.Log -like '*DCS is running*' -and -not [IO.Directory]::Exists($pc.Base)) $r.Log
    $script:calls = 0
    $once = { $script:calls++; if ($script:calls -eq 1) { New-Object PSObject -Property @{ Name = 'DCS'; Path = $null } } }
    $r = Run $pc @('OK', 'Retry', 'OK') @{ GetProcesses = $once }
    Check 'DCS running: retry goes on' ($r.Code -eq 0) $r.Log

    # several DCS folders, server folder skipped
    $pc = New-Pc 'several' @('DCS', 'DCS.openbeta', 'DCS.release_server')
    Put (Join $pc.Saved 'DCS.openbeta/Logs/dcs.log') 'x'
    $r = Run $pc @('OK', 'No', 'Yes', 'OK')
    Check 'several: asks, the one used last first' ($r.Code -eq 0 -and $r.Log -like '*(used last)?*DCS.openbeta*Yes: use it*') $r.Log
    Check 'several: the chosen one is used' ((Xml $pc.Channel).Open_Mod_Manager_Channel.install -eq [IO.Path]::GetFullPath((Join $pc.Saved 'DCS'))) $r.Log
    Check 'server folder never offered' ($r.Log -notlike '*release_server*')
    $pc = New-Pc 'server' @('DCS', 'DCS.release_server')
    $r = Run $pc
    Check 'one player folder beside a server one: no question' ($r.Code -eq 0 -and $r.Log -notlike '*more than one*') $r.Log

    # an OMM the pilot set up, without our repository
    $pc = New-Pc 'norepo'
    $hub = New-Hub (Join $pc.Root 'My hub') (Join $pc.Saved 'DCS')
    Set-InstalledConfig $pc $hub 'start_list'
    Put (Join $pc.Programs 'Open Mod Manager/OpenModMan.exe') 'installed'
    $channel = Join $pc.Root 'My hub/My DCS/channel.omx'
    $old = [IO.File]::ReadAllText($channel)
    $r = Run $pc @('OK', 'OK') @{ OmmZip = (Join $temp 'not there.zip') }
    Check 'existing hub: succeeds without a download' ($r.Code -eq 0) $r.Log
    Check 'existing hub: repository added' ((Xml $channel).SelectNodes('/*/network/repository').Count -eq 1)
    Check 'existing hub: copy kept' ([IO.File]::ReadAllText("$channel.before-dcs-gateway") -ceq $old)
    Check 'existing hub: no second channel' (-not [IO.Directory]::Exists($pc.Base))
    $all = Snapshot (Join $pc.Root 'My hub')
    $r = Run $pc
    Check 'existing hub with repository: nothing changed' ($r.Code -eq 0 -and (Snapshot (Join $pc.Root 'My hub')) -ceq $all) $r.Log
    # OMM running while a change is needed
    $pc = New-Pc 'ommrunning'
    Set-InstalledConfig $pc (New-Hub (Join $pc.Root 'My hub') (Join $pc.Saved 'DCS'))
    $all = Snapshot (Join $pc.Root 'My hub')
    $r = Run $pc @('OK', 'Cancel') @{ GetProcesses = { New-Object PSObject -Property @{ Name = 'OpenModMan'; Path = $null } } }
    Check 'OMM running: nothing edited' ($r.Code -eq 10 -and (Snapshot (Join $pc.Root 'My hub')) -ceq $all) $r.Log
    # a hub for something else does not count
    $pc = New-Pc 'otherhub'
    Set-InstalledConfig $pc (New-Hub (Join $pc.Root 'Arma hub') (Join $pc.Root 'Arma 3'))
    $r = Run $pc
    Check 'hub for another game: our own channel is made' ($r.Code -eq 0 -and [IO.File]::Exists($pc.Channel)) $r.Log

    # our hub already has a channel for another DCS folder
    $pc = New-Pc 'second' @('DCS')
    $r = Run $pc
    Put (Join $pc.Root 'Moved/DCS/Config/options.lua')
    $r = Run $pc @('OK', 'OK') @{ SavedGames = (Join $pc.Root 'Moved') }
    Check 'another DCS folder: second channel, first kept' ($r.Code -eq 0 -and [IO.File]::Exists((Join $pc.Base 'DCS hub/DCS 2/channel.omx')) -and
        (Xml $pc.Channel).Open_Mod_Manager_Channel.install -eq [IO.Path]::GetFullPath((Join $pc.Saved 'DCS'))) $r.Log

    # a config.xml that is there already keeps what it holds
    $pc = New-Pc 'config'
    Put (Join $pc.Base 'OpenModMan_x64/OpenModMan-p.exe') 'mine'
    Put $pc.Config '<?xml version="1.0"?><Open_Mod_Manager_Main><icon_size pixels="16" /></Open_Mod_Manager_Main>'
    $r = Run $pc @('OK', 'OK') @{ OmmZip = (Join $temp 'not there.zip') }
    $x = Xml $pc.Config
    Check 'existing OMM reused' ($r.Code -eq 0 -and [IO.File]::ReadAllText((Join $pc.Base 'OpenModMan_x64/OpenModMan-p.exe')) -eq 'mine') $r.Log
    Check 'config merged' ($x.SelectSingleNode('/*/icon_size') -and $x.SelectSingleNode('/*/start_list/path').InnerText -eq $pc.Hub)
    $pc = New-Pc 'badconfig'
    Put $pc.Config 'not xml'
    $r = Run $pc
    Check 'unreadable config left alone' ($r.Code -eq 0 -and [IO.File]::ReadAllText($pc.Config) -eq 'not xml') $r.Log

    # an install.ps1 copy
    $pc = New-Pc 'manual'
    $dcs = Join $pc.Saved 'DCS'
    Put (Join $dcs 'Mods/tech/ArmaTAK-SADL/bin/armatak_sadl.dll') 'dll'
    Put (Join $dcs 'Scripts/Hooks/armatak_sadl_hook.lua') 'hook'
    $before = Snapshot $dcs
    $r = Run $pc @('OK', 'No')
    Check 'install.ps1 copy: stops and says how to remove it' ($r.Code -eq 10 -and $r.Log -like '*install.ps1 -Uninstall*') $r.Log
    Check 'install.ps1 copy: nothing made or deleted' (-not [IO.Directory]::Exists($pc.Base) -and (Snapshot $dcs) -ceq $before)
    $r = Run $pc @('OK', 'Yes', 'Cancel')
    Check 'said OMM but no channel found: no new channel' ($r.Code -eq 10 -and -not [IO.File]::Exists($pc.Channel)) $r.Log
    Set-InstalledConfig $pc (New-Hub (Join $pc.Root 'My hub') $dcs $ourRepo)
    Put (Join $pc.Programs 'Open Mod Manager/OpenModMan.exe') 'installed'
    Put (Join $pc.Root 'My hub/My DCS/Backup/ArmaTAK-DCS-Gateway_v0.8.1.ozp.ozb') 'backup'
    $r = Run $pc
    Check 'OMM backup entry: taken as an OMM install' ($r.Code -eq 0 -and $r.Log -notlike '*does not look like*') $r.Log
    $pc = New-Pc 'marker'
    Put (Join $pc.Saved 'DCS/Mods/tech/ArmaTAK-SADL/bin/armatak_sadl.dll') 'dll'
    Put (Join $pc.Saved 'DCS/Mods/tech/ArmaTAK-SADL/installed-by-omm.txt') 'omm'
    $r = Run $pc
    Check 'OMM marker: no question' ($r.Code -eq 0 -and $r.Log -notlike '*does not look like*') $r.Log
    $pc = New-Pc 'leftover'
    Put (Join $pc.Saved 'DCS/Mods/tech/ArmaTAK-SADL/launcher-settings.json') '{}'
    $r = Run $pc
    Check 'only settings left over: no question' ($r.Code -eq 0 -and $r.Log -notlike '*does not look like*') $r.Log

    # a download that is not the expected file
    $pc = New-Pc 'hash'
    $r = Run $pc @('OK') @{ OmmSha256 = '7c6d5ada53851f79894c4a87974d8ba395bb1a817e2d57f624e64f7df60ede1d' }
    Check 'wrong file refused' ($r.Code -eq 10 -and $r.Log -like '*checksum*') $r.Log
    Check 'wrong file: nothing unpacked' (-not [IO.File]::Exists((Join $pc.Base 'OpenModMan_x64/OpenModMan-p.exe')) -and -not [IO.File]::Exists($pc.Hub))
    Check 'the built-in checksum is the pinned one' ($text.Contains("`$OmmSha256 = '7c6d5ada53851f79894c4a87974d8ba395bb1a817e2d57f624e64f7df60ede1d'"))

    # the .cmd itself, from a folder with an awkward name
    if ($onWindows) {
        $copy = Join $temp "Down loads & (x) 'y' $([char]0xE9)/DCS-Data-Gateway-Setup.cmd"
        [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($copy)) | Out-Null
        [IO.File]::Copy($cmd, $copy)
        Set-Content -LiteralPath $copy -Stream Zone.Identifier -Value "[ZoneTransfer]`r`nZoneId=3"
        $env:DGS_SELFTEST = '1'
        try {
            $info = New-Object Diagnostics.ProcessStartInfo
            $info.FileName = $env:ComSpec
            $info.Arguments = '/d /s /c ""' + $copy + '""'
            $info.UseShellExecute = $false
            $info.RedirectStandardOutput = $true
            $info.RedirectStandardInput = $true
            $p = [Diagnostics.Process]::Start($info)
            $p.StandardInput.Close()
            $out = $p.StandardOutput.ReadToEnd()
            $p.WaitForExit()
            Check 'the .cmd runs its PowerShell part' ($p.ExitCode -eq 0 -and $out -like '*self test ok*') $out
        } finally { $env:DGS_SELFTEST = '' }
    }
} finally {
    [IO.Directory]::Delete($temp, $true)
}
Write-Host "setup: $script:passed passed, $script:failed failed"
if ($script:failed -gt 0) { exit 1 }
