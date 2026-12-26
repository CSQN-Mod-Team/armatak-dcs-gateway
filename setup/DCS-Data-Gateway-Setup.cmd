@echo off
rem DCS Data Gateway setup. Double-click this file.
rem
rem It gets Open Mod Manager ready, so that you only have to Download and
rem Install the gateway there. It needs no administrator rights and changes
rem nothing in your DCS folders. This is a plain text file: everything it does
rem is written below, in PowerShell.
rem
rem Part of https://github.com/CSQN-Mod-Team/armatak-dcs-gateway (GPL-3.0).
setlocal DisableDelayedExpansion
set "DGS_SELF=%~f0"
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -STA -Command "$t = [IO.File]::ReadAllText($env:DGS_SELF); $s = [scriptblock]::Create($t.Substring($t.IndexOf('#POWERSHELL' + '-PART#'))); exit [int](@(& $s)[-1])"
if "%errorlevel%"=="0" exit /b 0
if "%errorlevel%"=="10" exit /b 10
echo.
echo Setup could not run. Take a picture of this window and send it with your bug report.
pause
exit /b 1

#POWERSHELL-PART#
# The parameters are for tests (tests\test_setup.ps1). A double-click passes none.
param(
    [string]$SavedGames = '',       # the Saved Games folder
    [string]$Documents = '',
    [string]$AppData = '',
    [string]$Desktop = '',
    [string]$LogPath = '',
    [string[]]$ProgramDirs = @(),   # where an installed Open Mod Manager is looked for
    [string]$OmmZip = '',           # use this zip instead of downloading
    [string]$OmmSha256 = '7c6d5ada53851f79894c4a87974d8ba395bb1a817e2d57f624e64f7df60ede1d',
    [string[]]$Answers = @(),       # with -Quiet: the buttons to "press", in order
    [scriptblock]$GetProcesses = { Get-Process | Select-Object Name, Path },
    [switch]$Quiet,
    [switch]$NoStart
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'   # the progress bar makes downloads very slow

if ($env:DGS_SELFTEST) { Write-Host 'DCS Data Gateway setup: self test ok'; return 0 }

$product  = 'DCS Data Gateway'
$repoBase = 'https://omm.clearedhot.ca'
$ommUrl   = 'https://github.com/iquercorb/OpenModMan/releases/download/1.3.6/OpenModMan_1-3-6-x64_Portable.zip'
$utf8     = New-Object Text.UTF8Encoding($false)
if (-not $LogPath) { $LogPath = [IO.Path]::Combine([IO.Path]::GetTempPath(), 'dcs-data-gateway-setup.log') }
$answerQueue = New-Object Collections.Queue
foreach ($a in $Answers) { $answerQueue.Enqueue($a) }
$script:stopMessage = ''

# ---------------------------------------------------------------- log and windows
function Log([string]$text) {
    try { [IO.File]::AppendAllText($LogPath, ('{0:yyyy-MM-dd HH:mm:ss}  {1}{2}' -f (Get-Date), $text, [Environment]::NewLine), $utf8) } catch {}
}
function Say([string]$text) { Write-Host $text; Log $text }

# Shows a message and returns the button pressed: OK, Cancel, Yes, No or Retry.
function Ask([string]$text, [string]$buttons = 'OK', [string]$icon = 'Information', [switch]$DefaultSecond) {
    Log "ASK [$buttons] $text"
    if ($Quiet) {
        Write-Host $text
        if ($answerQueue.Count) { $answer = [string]$answerQueue.Dequeue() }
        else { $answer = @{ OK = 'OK'; OKCancel = 'Cancel'; YesNo = 'No'; YesNoCancel = 'Cancel'; RetryCancel = 'Cancel' }[$buttons] }
    } else {
        Add-Type -AssemblyName System.Windows.Forms
        $owner = New-Object Windows.Forms.Form -Property @{ TopMost = $true }   # so the box is not hidden
        $default = 'Button1'
        if ($DefaultSecond) { $default = 'Button2' }
        try { $answer = [string][Windows.Forms.MessageBox]::Show($owner, $text, "$product setup", $buttons, $icon, $default) }
        finally { $owner.Dispose() }
    }
    Log "ANSWER $answer"
    return $answer
}
# Ends the setup with a message that says why.
function Stop-Setup([string]$message) {
    $script:stopMessage = $message
    throw $message
}

# ---------------------------------------------------------------- folders
function Get-SavedGamesFolder {
    try {   # the Windows "known folder", so a moved Saved Games is found
        $p = (New-Object -ComObject Shell.Application).NameSpace('shell:SavedGames').Self.Path
        if ($p) { return $p }
    } catch { Log "Saved Games lookup: $_" }
    try {
        $key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders'
        $p = (Get-ItemProperty -Path $key).'{4C5C32FF-BB9D-43B0-B5B4-2D72E54EAAA4}'
        if ($p) { return [Environment]::ExpandEnvironmentVariables($p) }
    } catch { Log "Saved Games registry: $_" }
    return [IO.Path]::Combine($env:USERPROFILE, 'Saved Games')
}
# The player's DCS folders, the one used last first. Server folders are left out.
function Find-DcsFolders([string]$folder) {
    if (-not [IO.Directory]::Exists($folder)) { return }
    $found = foreach ($d in [IO.Directory]::GetDirectories($folder)) {
        $name = [IO.Path]::GetFileName($d)
        if ($name -notmatch '^DCS(\..+)?$' -or $name -like '*server*') { continue }
        $logs = [IO.Path]::Combine($d, 'Logs')
        if (-not ([IO.Directory]::Exists($logs) -or [IO.Directory]::Exists([IO.Path]::Combine($d, 'Config')))) { continue }
        $log = [IO.Path]::Combine($logs, 'dcs.log')
        $used = [datetime]::MinValue
        if ([IO.File]::Exists($log)) { $used = [IO.File]::GetLastWriteTimeUtc($log) }
        New-Object PSObject -Property @{ Path = $d; Used = $used }
    }
    $found | Sort-Object Used -Descending | ForEach-Object { $_.Path }
}
function Get-FullName([string]$path) {
    try { return [IO.Path]::GetFullPath($path).TrimEnd('\', '/') } catch { return $path }
}

# ---------------------------------------------------------------- XML
# -> the document, or $null when the file is missing, unreadable or of another kind
function Read-Xml([string]$path, [string]$root) {
    if (-not [IO.File]::Exists($path)) { return $null }
    try {
        $doc = New-Object Xml.XmlDocument
        $doc.PreserveWhitespace = $true
        $stream = [IO.File]::OpenRead($path)
        try { $doc.Load($stream) } finally { $stream.Dispose() }
        if ($doc.DocumentElement.Name -ne $root) { return $null }
        return $doc
    } catch { Log "cannot read $path : $_"; return $null }
}
function Write-Xml([Xml.XmlDocument]$doc, [string]$path) {
    $settings = New-Object Xml.XmlWriterSettings
    $settings.Encoding = $utf8
    $settings.Indent = $true
    $temp = "$path.new"
    $writer = [Xml.XmlWriter]::Create($temp, $settings)
    try { $doc.Save($writer) } finally { $writer.Close() }
    [IO.File]::Copy($temp, $path, $true)
    [IO.File]::Delete($temp)
}
function ConvertTo-XmlText([string]$text) { return [Security.SecurityElement]::Escape($text) }
function New-Xml([string]$text) {
    $doc = New-Object Xml.XmlDocument
    $doc.LoadXml('<?xml version="1.0"?>' + $text)
    return $doc
}
# A copy of a file that is about to change. An earlier copy is never replaced.
function Backup-File([string]$path) {
    $copy = "$path.before-dcs-gateway"
    $n = 1
    while ([IO.File]::Exists($copy)) { $n++; $copy = "$path.before-dcs-gateway-$n" }
    [IO.File]::Copy($path, $copy)
    Log "copy of $path kept as $copy"
}

# ---------------------------------------------------------------- Open Mod Manager
function Get-OmmProcesses { @(& $GetProcesses | Where-Object { $_.Name -like 'OpenModMan*' }) }
function Test-DcsRunning { @(& $GetProcesses | Where-Object { $_.Name -eq 'DCS' }).Count -gt 0 }

# The portable Open Mod Manager in Documents\Open Mod Manager, if there is one
function Find-OwnOmm([string]$base) {
    foreach ($p in [IO.Path]::Combine($base, 'OpenModMan_x64', 'OpenModMan-p.exe'), [IO.Path]::Combine($base, 'OpenModMan-p.exe')) {
        if ([IO.File]::Exists($p)) { return $p }
    }
}
function Find-InstalledOmm {
    foreach ($d in $ProgramDirs) {
        if (-not $d) { continue }
        $p = [IO.Path]::Combine($d, 'Open Mod Manager', 'OpenModMan.exe')
        if ([IO.File]::Exists($p)) { return $p }
    }
}
# The hubs named in an Open Mod Manager config.xml (opened at start, or lately)
function Get-ConfigHubs([string]$config) {
    $doc = Read-Xml $config 'Open_Mod_Manager_Main'
    if (-not $doc) { return }
    foreach ($node in $doc.SelectNodes('/*/start_list/path | /*/recent_list/path')) {
        if ($node.InnerText) { $node.InnerText }
    }
}
# The channels of a hub
function Get-Channels([string]$hub) {
    if (-not (Read-Xml $hub 'Open_Mod_Manager_Hub')) { return }
    foreach ($d in [IO.Directory]::GetDirectories([IO.Path]::GetDirectoryName($hub))) {
        foreach ($f in [IO.Directory]::GetFiles($d, '*.omx')) {
            $doc = Read-Xml $f 'Open_Mod_Manager_Channel'
            if (-not $doc) { continue }
            $install = $doc.SelectSingleNode('/*/install')
            if (-not $install) { continue }
            $backup = [IO.Path]::Combine($d, 'Backup')
            $custom = $doc.SelectSingleNode('/*/backup')
            if ($custom -and $custom.InnerText) { $backup = $custom.InnerText }
            $repo = $false
            foreach ($r in $doc.SelectNodes('/*/network/repository')) {
                if ($r.GetAttribute('base').TrimEnd('/') -eq $repoBase) { $repo = $true }
            }
            New-Object PSObject -Property @{ Hub = $hub; File = $f; Target = (Get-FullName $install.InnerText); Backup = $backup; HasRepo = $repo }
        }
    }
}
# Every channel, in any hub we know of, whose target is this DCS folder.
# $running: the paths of Open Mod Manager programs seen running.
function Find-Channels([string]$target, [string]$base, [string[]]$running) {
    $own = Find-OwnOmm $base
    $installed = Find-InstalledOmm
    $places = New-Object Collections.ArrayList
    # our own folder first
    $ownHub = [IO.Path]::Combine($base, 'DCS hub', 'hub.omx')
    [void]$places.Add(@{ Hub = $ownHub; Exe = $own })
    if ($own) {
        foreach ($h in Get-ConfigHubs ([IO.Path]::Combine([IO.Path]::GetDirectoryName($own), 'config.xml'))) { [void]$places.Add(@{ Hub = $h; Exe = $own }) }
    }
    foreach ($h in Get-ConfigHubs ([IO.Path]::Combine($AppData, 'Open Mod Manager', 'config.xml'))) { [void]$places.Add(@{ Hub = $h; Exe = $installed }) }
    foreach ($exe in $running) {
        if ([IO.Path]::GetFileName($exe) -ne 'OpenModMan-p.exe') { continue }
        foreach ($h in Get-ConfigHubs ([IO.Path]::Combine([IO.Path]::GetDirectoryName($exe), 'config.xml'))) { [void]$places.Add(@{ Hub = $h; Exe = $exe }) }
    }
    $seen = @{}
    foreach ($place in $places) {
        $hub = Get-FullName $place.Hub
        if ($seen.ContainsKey($hub.ToLowerInvariant())) { continue }
        $seen[$hub.ToLowerInvariant()] = $true
        foreach ($c in Get-Channels $hub) {
            if ($c.Target -ne $target) { continue }
            $c | Add-Member -NotePropertyName Exe -NotePropertyValue $place.Exe -PassThru
        }
    }
}
# True when the gateway is in the DCS folder and nothing shows that Open Mod Manager put it there.
function Test-ManualInstall([string]$dcs, $channels) {
    $here = $false
    foreach ($f in 'Mods/tech/ArmaTAK-SADL/bin/armatak_sadl.dll', 'Scripts/Hooks/armatak_sadl_hook.lua') {
        if ([IO.File]::Exists([IO.Path]::Combine($dcs, $f))) { $here = $true }
    }
    if (-not $here) { return $false }
    if ([IO.File]::Exists([IO.Path]::Combine($dcs, 'Mods/tech/ArmaTAK-SADL/installed-by-omm.txt'))) { return $false }
    # Open Mod Manager keeps a backup entry, named after the package, for what it installed.
    foreach ($c in $channels) {
        if ([IO.Directory]::Exists($c.Backup) -and @([IO.Directory]::GetFileSystemEntries($c.Backup, 'ArmaTAK-DCS-Gateway*')).Count) { return $false }
    }
    return $true
}
function Get-Sha256([string]$path) {
    $sha = [Security.Cryptography.SHA256]::Create()
    $stream = [IO.File]::OpenRead($path)
    try { return ([BitConverter]::ToString($sha.ComputeHash($stream)) -replace '-', '').ToLowerInvariant() }
    finally { $stream.Dispose(); $sha.Dispose() }
}
# Downloads the portable Open Mod Manager, checks it and unpacks it. -> the path of its exe
function Install-Omm([string]$base) {
    [IO.Directory]::CreateDirectory($base) | Out-Null
    $id = [guid]::NewGuid().ToString('N')
    $work = [IO.Path]::Combine($base, "unpack-$id")
    $download = ''
    try {
        $zip = $OmmZip
        if (-not $zip) {
            $download = [IO.Path]::Combine([IO.Path]::GetTempPath(), "OpenModMan-$id.zip")
            $zip = $download
            Say 'Downloading Open Mod Manager 1.3.6 from github.com/iquercorb/OpenModMan ...'
            try {
                [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
                Invoke-WebRequest -Uri $ommUrl -OutFile $zip -UseBasicParsing
            } catch { Stop-Setup "Open Mod Manager could not be downloaded. Check your internet connection and run setup again.`n`n$($_.Exception.Message)" }
        }
        $hash = Get-Sha256 $zip
        if ($hash -ne $OmmSha256) {
            Log "SHA-256 is $hash, expected $OmmSha256"
            Stop-Setup 'The downloaded Open Mod Manager is not the file this setup expects (its checksum is different), so it was not used. Try again later, and report it if it happens again.'
        }
        Say 'Checksum matches. Unpacking ...'
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $archive = [IO.Compression.ZipFile]::OpenRead($zip)
        try {
            foreach ($entry in $archive.Entries) {
                $name = $entry.FullName.Replace('\', '/')
                if ($name.EndsWith('/')) { continue }
                if ($name -match '(^|/)\.\.(/|$)' -or $name -match '^/|:') { Stop-Setup "The Open Mod Manager zip holds an unsafe file name: $name" }
                # Nothing that is already there is replaced.
                $to = [IO.Path]::Combine($work, $name)
                [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($to)) | Out-Null
                [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $to)
            }
        } finally { $archive.Dispose() }
        foreach ($from in [IO.Directory]::GetFiles($work, '*', 'AllDirectories')) {
            $to = [IO.Path]::Combine($base, $from.Substring($work.Length + 1))
            if ([IO.File]::Exists($to)) { continue }
            [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($to)) | Out-Null
            [IO.File]::Move($from, $to)
        }
    } finally {
        if ([IO.Directory]::Exists($work)) { try { [IO.Directory]::Delete($work, $true) } catch {} }
        if ($download -and [IO.File]::Exists($download)) { try { [IO.File]::Delete($download) } catch {} }
    }
    $exe = Find-OwnOmm $base
    if (-not $exe) { Stop-Setup "Open Mod Manager was unpacked but its program is not in $base. Your antivirus may have removed it." }
    return $exe
}
# Makes the hub and a channel for the DCS folder. -> the hub file
function New-Channel([string]$base, [string]$dcs) {
    $hubDir = [IO.Path]::Combine($base, 'DCS hub')
    $hub = [IO.Path]::Combine($hubDir, 'hub.omx')
    [IO.Directory]::CreateDirectory($hubDir) | Out-Null
    if (-not [IO.File]::Exists($hub)) {
        Write-Xml (New-Xml ("<Open_Mod_Manager_Hub><uuid>$([guid]::NewGuid())</uuid><title>DCS</title>" +
            '<batches_quietmode enable="1" /></Open_Mod_Manager_Hub>')) $hub
    } elseif (-not (Read-Xml $hub 'Open_Mod_Manager_Hub')) {
        Stop-Setup "There is a file this setup cannot read, and it will not replace it:`n$hub`nMove it away and run setup again."
    }
    # Another channel may have the name already (for another DCS folder).
    $leaf = [IO.Path]::GetFileName($dcs)
    $title = $leaf
    $n = 1
    while ([IO.File]::Exists([IO.Path]::Combine($hubDir, $title, 'channel.omx'))) { $n++; $title = "$leaf $n" }
    $dir = [IO.Path]::Combine($hubDir, $title)
    [IO.Directory]::CreateDirectory([IO.Path]::Combine($dir, 'Library')) | Out-Null
    [IO.Directory]::CreateDirectory([IO.Path]::Combine($dir, 'Backup')) | Out-Null
    $index = @(Get-Channels $hub).Count
    Write-Xml (New-Xml @"
<Open_Mod_Manager_Channel>
  <uuid>$([guid]::NewGuid())</uuid>
  <title index="$index">$(ConvertTo-XmlText $title)</title>
  <install>$(ConvertTo-XmlText $dcs)</install>
  <backup_comp method="93" level="2" />
  <backup_overlap enable="0" />
  <library_sort sort="2" />
  <library_devmode enable="1" />
  <library_showhidden enable="0" />
  <library_cleanunins enable="0" />
  <remotes_sort sort="2" />
  <warn_options><warn_overlaps enable="1" /><warn_extra_inst enable="1" /><warn_miss_deps enable="1" /><warn_extra_unin enable="1" /></warn_options>
  <network>
    <warn_extra_dnld enable="1" /><warn_miss_dnld enable="1" /><warn_upgd_brk_deps enable="1" />
    <down_limits rate="0" thread="0" />
    <repository base="$repoBase" name="default" title="CSQN mods" />
  </network>
  <layout><repositories span="70" /></layout>
  <tools><sources_path></sources_path></tools>
</Open_Mod_Manager_Channel>
"@) ([IO.Path]::Combine($dir, 'channel.omx'))
    return $hub
}
function Add-Repository([string]$channel) {
    $doc = Read-Xml $channel 'Open_Mod_Manager_Channel'
    Backup-File $channel
    $network = $doc.SelectSingleNode('/*/network')
    if (-not $network) { $network = $doc.DocumentElement.AppendChild($doc.CreateElement('network')) }
    $repo = $doc.CreateElement('repository')
    $repo.SetAttribute('base', $repoBase)
    $repo.SetAttribute('name', 'default')
    $repo.SetAttribute('title', 'CSQN mods')
    [void]$network.AppendChild($repo)
    Write-Xml $doc $channel
}
# Has the portable Open Mod Manager open the hub when it starts.
function Set-StartHub([string]$exe, [string]$hub) {
    $config = [IO.Path]::Combine([IO.Path]::GetDirectoryName($exe), 'config.xml')
    if (-not [IO.File]::Exists($config)) {
        Write-Xml (New-Xml "<Open_Mod_Manager_Main><start_list enable=`"1`"><path>$(ConvertTo-XmlText $hub)</path></start_list></Open_Mod_Manager_Main>") $config
        return
    }
    $doc = Read-Xml $config 'Open_Mod_Manager_Main'
    if (-not $doc) { Log "left $config as it is"; return }
    $list = $doc.SelectSingleNode('/*/start_list')
    if (-not $list) { $list = $doc.DocumentElement.AppendChild($doc.CreateElement('start_list')) }
    $listed = @($list.SelectNodes('path') | Where-Object { $_.InnerText -eq $hub }).Count
    if ($listed -and $list.GetAttribute('enable') -eq '1') { return }
    Backup-File $config
    $list.SetAttribute('enable', '1')
    if (-not $listed) {
        $node = $doc.CreateElement('path')
        $node.InnerText = $hub
        [void]$list.AppendChild($node)
    }
    Write-Xml $doc $config
}
# One "Open Mod Manager" shortcut on the desktop. -> what to tell the pilot, if anything
function Add-Shortcut([string]$exe) {
    if (-not $Desktop) { return '' }
    $link = [IO.Path]::Combine($Desktop, 'Open Mod Manager.lnk')
    if ([IO.File]::Exists($link)) { Log "kept the shortcut $link"; return '' }
    try {
        $shortcut = (New-Object -ComObject WScript.Shell).CreateShortcut($link)
        $shortcut.TargetPath = $exe
        $shortcut.WorkingDirectory = [IO.Path]::GetDirectoryName($exe)   # the portable version keeps its settings there
        $shortcut.Save()
        Say 'Made the "Open Mod Manager" desktop shortcut.'
        return ''
    } catch {
        Log "shortcut: $_"
        return "`n`nNo desktop shortcut could be made. Open Mod Manager is here:`n$exe"
    }
}
function Start-Omm([string]$exe, [string]$hub) {
    $info = New-Object Diagnostics.ProcessStartInfo
    $info.FileName = $exe
    $info.Arguments = '"' + $hub + '"'
    $info.WorkingDirectory = [IO.Path]::GetDirectoryName($exe)
    $info.UseShellExecute = $false
    [void][Diagnostics.Process]::Start($info)
}

# ---------------------------------------------------------------- the setup
try {
    Log '---- setup started ----'
    $intro = @"
This sets up Open Mod Manager, so that you can install $product with it.

It will:
 - find your DCS folder in Saved Games
 - download Open Mod Manager (free, open source, from its GitHub page) into Documents\Open Mod Manager, unless you have it set up already
 - add the gateway's download address, $repoBase
 - put an Open Mod Manager shortcut on your desktop

It needs no administrator rights and changes nothing in your DCS folders.

Continue?
"@
    if ((Ask $intro 'OKCancel') -ne 'OK') { Stop-Setup 'Cancelled. Nothing was changed.' }

    if (-not $SavedGames) { $SavedGames = Get-SavedGamesFolder }
    if (-not $Documents) { $Documents = [Environment]::GetFolderPath('MyDocuments') }
    if (-not $AppData) { $AppData = [Environment]::GetFolderPath('ApplicationData') }
    if (-not $PSBoundParameters.ContainsKey('Desktop')) { $Desktop = [Environment]::GetFolderPath('Desktop') }
    if (-not $PSBoundParameters.ContainsKey('ProgramDirs')) { $ProgramDirs = @($env:ProgramFiles, ${env:ProgramFiles(x86)}) }
    if (-not $Documents) { Stop-Setup 'Windows did not say where your Documents folder is.' }
    Log "Saved Games: $SavedGames ; Documents: $Documents"

    # which DCS
    $folders = @(Find-DcsFolders $SavedGames)
    if ($folders.Count -eq 0) {
        Stop-Setup "No DCS folder was found in $SavedGames.`n`nStart DCS once, close it, and run this setup again."
    }
    $dcs = ''
    if ($folders.Count -eq 1) { $dcs = $folders[0] }
    else {
        for ($i = 0; $i -lt $folders.Count -and -not $dcs; $i++) {
            $note = ''
            if ($i -eq 0) { $note = ' (used last)' }
            $a = Ask "You have more than one DCS folder. Install the gateway into this one$note`?`n`n$($folders[$i])`n`nYes: use it. No: show the next one." 'YesNoCancel' 'Question'
            if ($a -eq 'Yes') { $dcs = $folders[$i] }
            elseif ($a -ne 'No') { Stop-Setup 'Cancelled. Nothing was changed.' }
        }
        if (-not $dcs) { Stop-Setup 'No DCS folder was chosen. Nothing was changed.' }
    }
    $dcs = Get-FullName $dcs
    Say "DCS folder: $dcs"

    while (Test-DcsRunning) {
        if ((Ask 'DCS is running. Close it, then press Retry.' 'RetryCancel' 'Warning') -ne 'Retry') { Stop-Setup 'Cancelled. Nothing was changed.' }
    }

    # what is there already
    $base = [IO.Path]::Combine($Documents, 'Open Mod Manager')
    $running = @(Get-OmmProcesses | ForEach-Object { $_.Path } | Where-Object { $_ })
    $channels = @(Find-Channels $dcs $base $running)

    if (Test-ManualInstall $dcs $channels) {
        $remove = @"
Remove the old copy first. Otherwise Open Mod Manager keeps its files as "originals" and puts them back when you remove the gateway.

1. Unzip the gateway zip you installed from (download it again if you deleted it).
2. Open PowerShell in that folder and run:
   powershell -ExecutionPolicy Bypass -File install.ps1 -Uninstall -SavedGames "$dcs"
3. Run this setup again.

Your settings are kept. This setup has changed nothing.
"@
        $a = Ask "The gateway is already in this DCS folder, and it does not look like Open Mod Manager put it there.`n`nDid you install it with Open Mod Manager? If you are not sure, press No." 'YesNo' 'Question' -DefaultSecond
        if ($a -ne 'Yes') { Stop-Setup $remove }
        # It did, so there is a channel already: find it, rather than make a second one.
        while (-not @($channels).Count) {
            $a = Ask 'Setup cannot find the Open Mod Manager you used. Start it, leave it open, and press Retry.' 'RetryCancel' 'Warning'
            if ($a -ne 'Retry') { Stop-Setup "Setup did not find your Open Mod Manager. If you no longer have it:`n`n$remove" }
            $running = @($running) + @(Get-OmmProcesses | ForEach-Object { $_.Path } | Where-Object { $_ })
            $channels = @(Find-Channels $dcs $base $running)
        }
    }

    $match = @($channels | Where-Object { $_.HasRepo }) + @($channels | Where-Object { -not $_.HasRepo }) | Select-Object -First 1

    # Open Mod Manager writes its files when it closes, so it has to be closed before anything changes.
    if (-not ($match -and $match.HasRepo)) {
        while (@(Get-OmmProcesses).Count) {
            if ((Ask 'Open Mod Manager is running. Close it, then press Retry.' 'RetryCancel' 'Warning') -ne 'Retry') { Stop-Setup 'Cancelled. Nothing was changed.' }
        }
        $channels = @(Find-Channels $dcs $base $running)
        $match = @($channels | Where-Object { $_.HasRepo }) + @($channels | Where-Object { -not $_.HasRepo }) | Select-Object -First 1
    }

    $ownHubDir = Get-FullName ([IO.Path]::Combine($base, 'DCS hub'))
    $exe = ''
    $ours = $true   # our own portable copy, which gets the shortcut
    if ($match) {
        $hub = $match.Hub
        Say "Open Mod Manager already has a channel for this DCS folder: $($match.File)"
        if (-not $match.HasRepo) {
            Add-Repository $match.File
            Say "Added the gateway's download address to it."
        }
        $exe = $match.Exe
        $ours = $hub.StartsWith($ownHubDir + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)
        if (-not $exe) { $exe = Find-OwnOmm $base }
        if (-not $exe) { $exe = Find-InstalledOmm }
        if (-not $exe) {
            $exe = Install-Omm $base
            $ours = $true
            Set-StartHub $exe $hub
        }
    } else {
        $exe = Find-OwnOmm $base
        if ($exe) { Say "Using the Open Mod Manager in $base" }
        else { $exe = Install-Omm $base }
        $hub = New-Channel $base $dcs
        Set-StartHub $exe $hub
        Say "Made the hub: $hub"
    }

    $extra = ''
    if ($ours -and $exe -eq (Find-OwnOmm $base)) { $extra = Add-Shortcut $exe }

    $opened = 'Open Mod Manager is set up.'
    if (-not $NoStart) {
        Start-Omm $exe $hub
        $opened = 'Open Mod Manager is opening.'
    }
    Say $opened
    [void](Ask @"
$opened Last steps, there:

1. Network Library tab: press Query. Select ArmaTAK-DCS-Gateway and press Download.
2. Local Library tab: select it and press Install.
3. Start DCS and press Ctrl+Shift+D.

To update later, close DCS and do steps 1 and 2 again.$extra
"@)
    Log '---- setup finished ----'
    return 0
} catch {
    if ($script:stopMessage) { $message = $script:stopMessage }
    else { $message = "Setup stopped because something went wrong:`n$($_.Exception.Message)" }
    Log "STOPPED: $_ $($_.ScriptStackTrace)"
    try { [void](Ask "$message`n`nDetails are in:`n$LogPath" 'OK' 'Warning') }
    catch { Write-Host $message; Write-Host "Details are in: $LogPath"; Start-Sleep -Seconds 60 }
    return 10
}
