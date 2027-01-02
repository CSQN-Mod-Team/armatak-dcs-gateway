@echo off
rem DCS Data Gateway setup for pilots. Double-click this file.
rem
rem It downloads the newest gateway release, checks its signature and installs it
rem into your DCS Saved Games folder. It can also update or remove it. This is a
rem plain text file: everything it does is written below, in PowerShell.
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
# The parameters are for tests (tests\test_pilot_setup.ps1). A double-click passes none.
param(
    [string]$SavedGames = '',       # the Saved Games folder
    [string]$Documents = '',
    [string]$AppData = '',
    [string]$LogPath = '',
    [string]$LatestJson = '',       # use this file instead of downloading latest.json
    [string]$Zip = '',              # use this zip instead of downloading the release
    [string]$ReleasesJson = '',     # video edition: use this file as GitHub's release list
    [string]$DcsFolder = '',        # with -Quiet: the DCS folder to use
    [string]$DcsExe = '',
    [string]$FormPicture = '',      # save a picture of the window and stop
    [switch]$NoShortcut,
    [switch]$NoTgp,
    [switch]$Remove,
    [string[]]$Answers = @(),       # with -Quiet: the buttons to "press", in order
    [scriptblock]$GetProcesses = { Get-Process | Select-Object Name, Path },
    [switch]$Quiet
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'   # the progress bar makes downloads very slow

if ($env:DGS_SELFTEST) { Write-Host 'DCS Data Gateway pilot setup: self test ok'; return 0 }

# The copy for DCS Video Downlink releases says 'video' here (tools\make_omm_repo.py --package).
$edition = 'gateway'
$video = $edition -eq 'video'
$title = if ($video) { 'DCS Video Downlink' } else { 'DCS Data Gateway' }
$repo  = 'CSQN-Mod-Team/armatak-dcs-gateway'
$utf8  = New-Object Text.UTF8Encoding($false)
if (-not $LogPath) { $LogPath = [IO.Path]::Combine([IO.Path]::GetTempPath(), 'dcs-data-gateway-pilot-setup.log') }
$answerQueue = New-Object Collections.Queue
foreach ($a in $Answers) { $answerQueue.Enqueue($a) }
$script:stopMessage = ''

# ---------------------------------------------------------------- the release key
# The same keys and checks as Install-Release.ps1 (tests\test_pilot_setup.ps1 compares them).
$Product = 'armatak-dcs-gateway'
# Public halves of the update key and its spare: the RSA-3072 modulus, base64 (exponent 65537).
# A release signed with either is accepted. With no key here, every release is refused.
$PublicKeys = @(
    'ttkJgQi09weZ03yrPZh8VZET/WJylIN5/cg+b8tIncR5YRsfIbkUMGztZsaT6KuKbuOwu9q9h8PPPa4fYMmZotGlZKEIklBKI3OzjI3p3zag5K+jfj6RLp3ifZ2kbR0hb85xMwlODRU99f+YtZ0Y+sNlx8uEj5AzdlGtud8GJuC73aoSwHYhPcV+TOzL4aT4BNWQtzOF1EwGUHXq5lDVin0w6j4iCks+lNuwOEj7hN1W5WYZA4nvAWJC/lxHsXlSK0sRQYyNCI+XxsaOC+7N0/zim0CBanPBXidwzLCCrfGzgtRlDLhQhvXinMHvcHCmrHRlQ/qKgJ8gutd6bhUXQ3qJFLXaS43mBOO/vECCWu7zueOkwAM8/O5Ab0nNHg7F5hJivcxaTrzqBJ8f/vHa/oXeWAnLkq4hFFjLDXzDspZgEwVV0qQz5cAnDblu1X+LUFb3awTNN+Js7fnc77EVqy90wM+qQcYl0sy6EzTH48AohYN+KS1uTsw6apCitPxt'   # release key, C7AB-773F-E7A8-0F9B
    'mugDQh7f71PDqAWxSUIMU4p3F0ZBQxipiXNsEtxn0sUXpHMa9HtxoTombF9VFiRJ3+L5Ze+9TXQdc05nvE2hrtMYsIs1Zn1oZ9+N8eIBbtZtMlEbQhuTyhKPtFlIKu6rzvxKE7vQ4nQEJnCBX3WFDsIx9/8NkeUp63Z/sRHoOlqrNYlkuNLBC5IiCYe7v2vracGa7S0tvNQY7eaI91cD5An0QnRdFowazGjQ2HgnrwKWPF5D7iVfyts+FNH+x3bcpfYP+EnYLGTmKczFXOL5RA021zYh5mI0P8fh5k73ic6++YZ3t6PVW97CKscxbpZrBbP5wSexxknLYdNgNTJJ/238gZFCUoQS1dOca6U4tTsU1F9nwVliyhfpuETGHb3TwzVtVYtGWQenThv5ZKiJKPjZMYzOonlAnuHM7ub+wRLKYU3YkKk0LmD/8lh8kmYJFGab11KwsHbwcmPtaRqeog3hQpRbgs09IJiRrCToPpjkd4TlJckiXxPI4m1qJAnt'   # spare key, 35D7-B0B3-2C3A-C61C
)

function Get-SignedText([string]$product, [string]$version, [long]$size, [string]$sha256) {
    "product=$product`nversion=$version`nsize=$size`nsha256=$sha256`n"
}
function Test-Signature([string]$text, [string]$signature, [string]$publicKey) {
    [byte[]]$modulus = [Convert]::FromBase64String($publicKey)
    if ($modulus.Length -ne 384 -or $modulus[0] -lt 128) { throw 'a public key in this script is not an RSA-3072 key' }
    try { [byte[]]$sig = [Convert]::FromBase64String($signature) } catch { return $false }
    if ($sig.Length -ne 384) { return $false }
    $p = New-Object System.Security.Cryptography.RSAParameters
    $p.Modulus = $modulus
    $p.Exponent = [byte[]](1, 0, 1)
    $key = New-Object System.Security.Cryptography.RSACryptoServiceProvider
    try {
        $key.PersistKeyInCsp = $false
        $key.ImportParameters($p)
        return $key.VerifyData([Text.Encoding]::UTF8.GetBytes($text), $sig,
            [System.Security.Cryptography.HashAlgorithmName]::SHA256, [System.Security.Cryptography.RSASignaturePadding]::Pkcs1)
    }
    finally { $key.Dispose() }
}
function Read-SignedFile([string]$sigFile, [string]$product, [string[]]$publicKeys) {
    if (-not $publicKeys) { throw 'this copy of the script has no public key in it, so it cannot check any release' }
    if (-not (Test-Path -LiteralPath $sigFile)) { throw "the signature file is missing: $sigFile" }
    try { $s = Get-Content -LiteralPath $sigFile -Raw | ConvertFrom-Json } catch { throw 'the signature file cannot be read' }
    if ("$($s.product)" -cne $product) { throw "the signature is for '$($s.product)', not the gateway" }
    if ("$($s.version)" -notmatch '\A[0-9]+(\.[0-9]+){1,3}\z') { throw 'the signature has no usable version' }
    if ("$($s.size)" -notmatch '\A[0-9]{1,12}\z' -or "$($s.sha256)" -cnotmatch '\A[0-9a-f]{64}\z') { throw 'the signature has no usable size or SHA-256' }
    $text = Get-SignedText $product "$($s.version)" ([long]"$($s.size)") "$($s.sha256)"
    if (-not ($publicKeys | Where-Object { Test-Signature $text "$($s.signature)" $_ })) { throw 'the signature was not made with the gateway''s release key' }
    $s
}
function Confirm-Release([string]$zip, [string]$sigFile, [string]$product, [string[]]$publicKeys) {
    $s = Read-SignedFile $sigFile $product $publicKeys
    $sha = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant()
    if ("$($s.size)" -ne "$((Get-Item -LiteralPath $zip).Length)" -or "$($s.sha256)" -cne $sha) {
        throw 'the zip is not the file that was signed (damaged, changed, or another build)'
    }
    "$($s.version)"
}
function Get-InstalledVersion([string]$savedGames) {
    $dll = Join-Path $savedGames 'Mods\tech\ArmaTAK-SADL\bin\armatak_sadl.dll'
    if (-not (Test-Path -LiteralPath $dll)) { return $null }
    # Shared read: DCS keeps the DLL open while it runs.
    $f = New-Object IO.FileStream $dll, 'Open', 'Read', 'ReadWrite, Delete'
    try { $text = (New-Object IO.StreamReader $f, ([Text.Encoding]::ASCII)).ReadToEnd() } finally { $f.Dispose() }
    if ($text -match 'armatak_sadl ([0-9]+(\.[0-9]+){1,3})') { $Matches[1] } else { $null }
}

# DCS Video Downlink is signed under its own name, so neither edition's file passes for the other's.
$signedAs = if ($video) { 'dcs-video-downlink' } else { $Product }
$zipName = if ($video) { 'DCS-Video-Downlink' } else { 'ArmaTAK-DCS-gateway' }

# The installed version of this setup's edition, or $null.
function Get-Installed([string]$dcs) {
    if (-not $video) { return Get-InstalledVersion $dcs }
    $dll = Join-Path $dcs 'Mods\tech\ArmaTAK-SADL\bin\armatak_sadl.dll'
    if (-not (Test-Path -LiteralPath $dll)) { return $null }
    $f = New-Object IO.FileStream $dll, 'Open', 'Read', 'ReadWrite, Delete'
    try { $text = (New-Object IO.StreamReader $f, ([Text.Encoding]::ASCII)).ReadToEnd() } finally { $f.Dispose() }
    if ($text -match 'video_downlink ([0-9]+(\.[0-9]+){1,3})') { $Matches[1] } else { $null }
}
# True when parts of the full gateway are there (install.ps1 in the video zip looks at the same).
function Test-FullGateway([string]$dcs) {
    foreach ($f in 'Scripts/Hooks/armatak_dl_composer_hook.lua', 'Scripts/Hooks/armatak_hub_server_hook.lua',
                   'Mods/tech/ArmaTAK-SADL/Gateway-Tools.ps1', 'Mods/tech/ArmaTAK-SADL/Install-Release.ps1') {
        if ([IO.File]::Exists([IO.Path]::Combine($dcs, $f))) { return $true }
    }
    return $false
}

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
        else { $answer = @{ OK = 'OK'; YesNo = 'No'; RetryCancel = 'Cancel' }[$buttons] }
    } else {
        Add-Type -AssemblyName System.Windows.Forms
        $owner = New-Object Windows.Forms.Form -Property @{ TopMost = $true }   # so the box is not hidden
        $default = 'Button1'
        if ($DefaultSecond) { $default = 'Button2' }
        try { $answer = [string][Windows.Forms.MessageBox]::Show($owner, $text, "$title setup", $buttons, $icon, $default) }
        finally { $owner.Dispose() }
    }
    Log "ANSWER $answer"
    return $answer
}
function Stop-Setup([string]$message) { $script:stopMessage = $message; throw $message }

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

# ---------------------------------------------------------------- a copy Open Mod Manager installed
# Open Mod Manager puts back what it saved when it removes a mod, so this setup
# must not install over its copy.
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
function Find-OwnOmm([string]$base) {
    foreach ($p in [IO.Path]::Combine($base, 'OpenModMan_x64', 'OpenModMan-p.exe'), [IO.Path]::Combine($base, 'OpenModMan-p.exe')) {
        if ([IO.File]::Exists($p)) { return $p }
    }
}
function Get-ConfigHubs([string]$config) {
    $doc = Read-Xml $config 'Open_Mod_Manager_Main'
    if (-not $doc) { return }
    foreach ($node in $doc.SelectNodes('/*/start_list/path | /*/recent_list/path')) {
        if ($node.InnerText) { $node.InnerText }
    }
}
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
            New-Object PSObject -Property @{ Hub = $hub; File = $f; Target = (Get-FullName $install.InnerText); Backup = $backup }
        }
    }
}
function Find-Channels([string]$target, [string]$base, [string[]]$running) {
    $own = Find-OwnOmm $base
    $places = New-Object Collections.ArrayList
    # our own folder first
    $ownHub = [IO.Path]::Combine($base, 'DCS hub', 'hub.omx')
    [void]$places.Add(@{ Hub = $ownHub; Exe = $own })
    if ($own) {
        foreach ($h in Get-ConfigHubs ([IO.Path]::Combine([IO.Path]::GetDirectoryName($own), 'config.xml'))) { [void]$places.Add(@{ Hub = $h; Exe = $own }) }
    }
    foreach ($h in Get-ConfigHubs ([IO.Path]::Combine($AppData, 'Open Mod Manager', 'config.xml'))) { [void]$places.Add(@{ Hub = $h; Exe = $null }) }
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
function Test-OmmInstall([string]$dcs, [string]$base, [string[]]$running) {
    if ([IO.File]::Exists([IO.Path]::Combine($dcs, 'Mods/tech/ArmaTAK-SADL/installed-by-omm.txt'))) { return $true }
    # 0.8.1 has no marker: Open Mod Manager keeps a backup entry, named after the package.
    foreach ($c in Find-Channels $dcs $base $running) {
        if (-not [IO.Directory]::Exists($c.Backup)) { continue }
        foreach ($name in 'ArmaTAK-DCS-Gateway*', 'DCS-Video-Downlink*') {
            if (@([IO.Directory]::GetFileSystemEntries($c.Backup, $name)).Count) { return $true }
        }
    }
    return $false
}

# ---------------------------------------------------------------- the release
function Get-WebFile([string]$url, [string]$to) {
    Log "GET $url"
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        Invoke-WebRequest -Uri $url -OutFile $to -UseBasicParsing
    } catch { Stop-Setup "The download failed. Check your internet connection and run setup again.`n`n$url`n$($_.Exception.Message)" }
}

# Runs the release's own install.ps1 with no keyboard, so it asks nothing. -> exit code and output
function Invoke-Installer([string]$script, [string[]]$arguments) {
    $info = New-Object Diagnostics.ProcessStartInfo
    $info.FileName = (Get-Process -Id $PID).Path
    $info.Arguments = (@('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $script) + $arguments |
        ForEach-Object { if ($_ -match '\s|[&()'']') { "`"$_`"" } else { $_ } }) -join ' '
    $info.WorkingDirectory = [IO.Path]::GetDirectoryName($script)
    $info.UseShellExecute = $false
    $info.RedirectStandardInput = $true; $info.RedirectStandardOutput = $true; $info.RedirectStandardError = $true
    $p = [Diagnostics.Process]::Start($info)
    $p.StandardInput.Close()
    $err = $p.StandardError.ReadToEndAsync()
    $text = New-Object Collections.ArrayList
    while ($null -ne ($line = $p.StandardOutput.ReadLine())) { Say "  $line"; [void]$text.Add($line) }
    $p.WaitForExit()
    if ($err.Result.Trim()) { Say $err.Result.Trim(); [void]$text.Add($err.Result.Trim()) }
    @{ Code = $p.ExitCode; Text = ($text -join "`n") }
}

# The newest DCS Video Downlink release, from GitHub's list (tags video-v*). The
# gateway's releases have other tags, and latest.json is theirs alone.
function Find-VideoVersion([string]$listFile) {
    $list = [IO.File]::ReadAllText($listFile) | ConvertFrom-Json
    $found = foreach ($r in $list) {
        if (-not $r.draft -and "$($r.tag_name)" -cmatch '\Avideo-v([0-9]+(\.[0-9]+){1,3})\z') { [version]$Matches[1] }
    }
    if (-not $found) { Stop-Setup 'No DCS Video Downlink release was found.' }
    "$($found | Sort-Object -Descending | Select-Object -First 1)"
}

# ---------------------------------------------------------------- the window
function Get-StateText([string]$dcs, [string]$latest) {
    $have = Get-Installed $dcs
    if (-not $have) { return "Not installed in this folder. This installs $title $latest." }
    if ([version]$have -lt [version]$latest) { return "Version $have is installed. This updates it to $latest." }
    if ([version]$have -eq [version]$latest) { return "Version $have is installed, the newest release. Install repairs it." }
    return "Version $have is installed, newer than the latest release ($latest)."
}
# -> @{ Action = 'install', 'remove' or ''; Folder; NoShortcut; NoTgp }. Returned, not set in
# place: a $script: variable set here is not the one the setup below reads.
function Read-Choices([string[]]$folders, [string]$latest) {
    Add-Type -AssemblyName System.Windows.Forms, System.Drawing
    [Windows.Forms.Application]::EnableVisualStyles()
    $form = New-Object Windows.Forms.Form -Property @{
        Text = "$title setup"; FormBorderStyle = 'FixedDialog'; MaximizeBox = $false; StartPosition = 'CenterScreen'
        TopMost = $true; AutoScaleMode = 'Font'; Font = New-Object Drawing.Font('Segoe UI', 9)
        AutoSize = $true; AutoSizeMode = 'GrowAndShrink' }
    $panel = New-Object Windows.Forms.FlowLayoutPanel -Property @{
        FlowDirection = 'TopDown'; WrapContents = $false; AutoSize = $true; Padding = New-Object Windows.Forms.Padding(12) }
    $form.Controls.Add($panel)
    function Add-Control($type, $properties) {
        $c = New-Object "Windows.Forms.$type" -Property $properties
        if ($type -ne 'ComboBox') { $c.AutoSize = $true }
        $panel.Controls.Add($c)
        $c
    }
    function Add-Label([string]$text) { Add-Control Label @{ Text = $text; MaximumSize = New-Object Drawing.Size(520, 0); Margin = New-Object Windows.Forms.Padding(3, 8, 3, 2) } }

    [void](Add-Label 'Your DCS folder:')
    $list = Add-Control ComboBox @{ Width = 520; DropDownStyle = 'DropDownList' }
    foreach ($f in $folders) { [void]$list.Items.Add($f) }
    $list.SelectedIndex = 0
    $state = Add-Label (Get-StateText $folders[0] $latest)
    $shortcutBox = Add-Control CheckBox @{ Text = 'Desktop and Start menu shortcuts'; Checked = -not $NoShortcut; Margin = New-Object Windows.Forms.Padding(3, 12, 3, 2) }
    $tgpBox = Add-Control CheckBox @{ Text = $(if ($video) { 'Get ready for targeting pod video (ffmpeg)' } else { 'Get ready for targeting pod video (ffmpeg and a hidden screen driver)' }); Checked = -not $NoTgp }
    [void](Add-Label 'The extras come from winget, Windows'' own installer. Windows may ask for permission.')
    $buttons = New-Object Windows.Forms.FlowLayoutPanel -Property @{ AutoSize = $true; FlowDirection = 'LeftToRight'; Margin = New-Object Windows.Forms.Padding(0, 10, 0, 0) }
    $ok = New-Object Windows.Forms.Button -Property @{ Text = 'Install'; DialogResult = 'OK'; AutoSize = $true }
    $gone = New-Object Windows.Forms.Button -Property @{ Text = 'Remove'; DialogResult = 'Abort'; AutoSize = $true; Enabled = [bool](Get-Installed $folders[0]) }
    $cancel = New-Object Windows.Forms.Button -Property @{ Text = 'Cancel'; DialogResult = 'Cancel'; AutoSize = $true }
    $buttons.Controls.AddRange(@($ok, $gone, $cancel))
    $panel.Controls.Add($buttons)
    $form.AcceptButton = $ok
    $form.CancelButton = $cancel
    $list.add_SelectedIndexChanged({
        $state.Text = Get-StateText ([string]$list.SelectedItem) $latest
        $gone.Enabled = [bool](Get-Installed ([string]$list.SelectedItem))
    })
    try {
        if ($FormPicture) {   # draws the window without showing it
            function New-Handles($c) { [void]$c.Handle; foreach ($child in $c.Controls) { New-Handles $child } }
            New-Handles $form
            $form.PerformLayout()
            $form.ClientSize = $panel.PreferredSize
            $picture = New-Object Drawing.Bitmap($form.Width, $form.Height)
            $form.DrawToBitmap($picture, (New-Object Drawing.Rectangle(0, 0, $form.Width, $form.Height)))
            $picture.Save($FormPicture)
            return @{ Action = '' }
        }
        $result = [string]$form.ShowDialog()
        return @{ Action = @{ OK = 'install'; Abort = 'remove'; Cancel = '' }[$result]; Folder = [string]$list.SelectedItem
                  NoShortcut = -not $shortcutBox.Checked; NoTgp = -not $tgpBox.Checked }
    } finally { $form.Dispose() }
}

# ---------------------------------------------------------------- the setup
$work = [IO.Path]::Combine([IO.Path]::GetTempPath(), 'dcs-gateway-setup-' + [guid]::NewGuid().ToString('N'))
try {
    Log '---- pilot setup started ----'
    if (-not $SavedGames) { $SavedGames = Get-SavedGamesFolder }
    if (-not $Documents) { $Documents = [Environment]::GetFolderPath('MyDocuments') }
    if (-not $AppData) { $AppData = [Environment]::GetFolderPath('ApplicationData') }
    $folders = @(Find-DcsFolders $SavedGames)
    if ($folders.Count -eq 0) { Stop-Setup "No DCS folder was found in $SavedGames.`n`nStart DCS once, close it, and run this setup again." }

    # the newest release: the gateway's as its own updater reads it, the video edition's from GitHub's list
    [IO.Directory]::CreateDirectory($work) | Out-Null
    $json = [IO.Path]::Combine($work, 'latest.json')
    Say 'Looking for the newest release ...'
    $listed = ''
    if ($video) {
        $releases = [IO.Path]::Combine($work, 'releases.json')
        if ($ReleasesJson) { [IO.File]::Copy($ReleasesJson, $releases) }
        else { Get-WebFile "https://api.github.com/repos/$repo/releases?per_page=100" $releases }
        $listed = Find-VideoVersion $releases
        $from = "https://github.com/$repo/releases/download/video-v$listed/$zipName-v$listed.zip"
        if ($LatestJson) { [IO.File]::Copy($LatestJson, $json) }
        else { Get-WebFile "$from.sig.json" $json }
    }
    elseif ($LatestJson) { [IO.File]::Copy($LatestJson, $json) }
    else { Get-WebFile "https://raw.githubusercontent.com/$repo/main/latest.json" $json }
    try { $latest = "$((Read-SignedFile $json $signedAs $PublicKeys).version)" }
    catch { Stop-Setup "NOT INSTALLED: the release is not signed as it should be ($($_.Exception.Message))." }
    if ($listed -and $latest -ne $listed) { Stop-Setup "NOT INSTALLED: release $listed carries the signature of $latest." }
    Say "Newest release: $latest"

    if ($Quiet) {
        $action = if ($Remove) { 'remove' } else { 'install' }
        if (-not $DcsFolder) { $DcsFolder = $folders[0] }
    } else {
        $choice = Read-Choices $folders $latest
        if ($FormPicture) { return 0 }
        $action = $choice.Action
        $DcsFolder = $choice.Folder; $NoShortcut = $choice.NoShortcut; $NoTgp = $choice.NoTgp
        if (-not $action) { Stop-Setup 'Cancelled. Nothing was changed.' }
        if ($action -eq 'remove' -and (Ask "Remove $title from this folder? Your settings are kept.`n`n$DcsFolder" 'YesNo' 'Question' -DefaultSecond) -ne 'Yes') {
            Stop-Setup 'Cancelled. Nothing was changed.'
        }
    }
    $dcs = Get-FullName $DcsFolder
    Say "DCS folder: $dcs"

    while (@(& $GetProcesses | Where-Object { $_.Name -in 'DCS', 'armatak_vdd' }).Count) {
        if ((Ask 'DCS is running. Close it, then press Retry.' 'RetryCancel' 'Warning') -ne 'Retry') { Stop-Setup 'Cancelled. Nothing was changed.' }
    }

    $running = @(& $GetProcesses | Where-Object { $_.Name -like 'OpenModMan*' } | ForEach-Object { $_.Path } | Where-Object { $_ })
    if (Test-OmmInstall $dcs ([IO.Path]::Combine($Documents, 'Open Mod Manager')) $running) {
        Stop-Setup "Open Mod Manager installed the gateway in this DCS folder. Take that copy out first:`n`n1. Open Open Mod Manager.`n2. Local Library tab: select ArmaTAK-DCS-Gateway (or DCS-Video-Downlink) and press Uninstall.`n3. Close it and run this setup again.`n`nYour settings are kept. This setup has changed nothing."
    }

    if ($video -and $action -eq 'remove' -and -not (Get-Installed $dcs)) {
        Stop-Setup 'DCS Video Downlink is not in this folder. Nothing was changed.'
    }
    $replace = $false
    if ($video -and $action -eq 'install' -and (Test-FullGateway $dcs)) {
        if ((Ask "The full DCS Data Gateway is installed here. DCS Video Downlink takes its place: no 9-lines, no JTAC window, no hub. Your video settings are kept.`n`nReplace it?" 'YesNo' 'Warning' -DefaultSecond) -ne 'Yes') {
            Stop-Setup 'Kept the gateway. Nothing was changed.'
        }
        $replace = $true
    }
    if ($action -eq 'install') {
        $have = Get-Installed $dcs
        if ($have -and [version]$have -gt [version]$latest) {
            if ((Ask "You have $have, which is newer than the latest release, $latest (a test build?).`n`nReplace it with $latest`?" 'YesNo' 'Warning' -DefaultSecond) -ne 'Yes') {
                Stop-Setup 'Kept the version you have. Nothing was changed.'
            }
        }
    }

    # the release zip: checked against the signature before anything in it is run
    $release = [IO.Path]::Combine($work, 'release.zip')
    if ($Zip) { [IO.File]::Copy($Zip, $release) }
    else {
        Say "Downloading $title $latest ..."
        if ($video) { Get-WebFile "https://github.com/$repo/releases/download/video-v$latest/$zipName-v$latest.zip" $release }
        else { Get-WebFile "https://github.com/$repo/releases/download/v$latest/$zipName-v$latest.zip" $release }
    }
    try { [void](Confirm-Release $release $json $signedAs $PublicKeys) }
    catch { Stop-Setup "NOT INSTALLED: $($_.Exception.Message). Try again later, and report it if it happens again." }
    Say 'Signature checked: genuine.'
    $files = [IO.Path]::Combine($work, 'files')
    Expand-Archive -LiteralPath $release -DestinationPath $files
    $installer = @(Get-ChildItem -LiteralPath $files -Filter install.ps1 -Recurse)
    if ($installer.Count -ne 1) { Stop-Setup 'The release has no install.ps1.' }

    $arguments = @('-SavedGames', $dcs)
    if ($action -eq 'remove') { $arguments += '-Uninstall' }
    else {
        if ($DcsExe) { $arguments += @('-DcsExe', $DcsExe) }
        if ($NoShortcut) { $arguments += '-NoShortcut' }
        # DCS Video Downlink copies the picture inside DCS: its "DCS - TGP stream" shortcut offers the
        # hidden screen driver to the pilot who needs it.
        $arguments += if ($NoTgp -or $video) { '-NoDriver' } else { '-InstallDriver' }
        if ($replace) { $arguments += '-ReplaceGateway' }
    }
    $r = Invoke-Installer $installer[0].FullName $arguments
    if ($r.Code -ne 0) { Stop-Setup "The installer in the release failed. Close DCS and run setup again.`n`n$(@($r.Text -split "`n" | Where-Object { $_.Trim() } | Select-Object -Last 3) -join "`n")" }

    if ($action -eq 'remove') {
        Say "$title is removed."
        [void](Ask "$title is removed from`n$dcs`n`nYour settings in its Config folder are kept.")
    } else {
        $notes = ''
        $manualAt = if ($video) { 'README.md in Mods\tech\ArmaTAK-SADL' } else { 'the manual, under TGP video' }
        if (-not $NoTgp) {
            if ($r.Text -match 'ffmpeg not found') {
                $winget = Get-Command winget -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
                $code = -1
                if ($winget) {
                    Say 'Installing ffmpeg with winget ...'
                    $code = (Start-Process -FilePath $winget.Source -ArgumentList 'install --id Gyan.FFmpeg -e --accept-source-agreements --accept-package-agreements' -NoNewWindow -Wait -PassThru).ExitCode
                    Log "winget Gyan.FFmpeg ended with $code"
                }
                if ($code -ne 0) { $notes += "`n`nffmpeg is not installed, so pod video will not work yet. See $manualAt." }
            }
            if ($r.Text -match 'cannot be hidden|did not show up') { $notes += "`n`nThe hidden screen for pod video is not ready. Restart Windows and run this setup again." }
        }
        if ($r.Text -match 'DCS\.exe not found') { $notes += "`n`nDCS.exe was not found, so the pod video shortcut may not start DCS. See $manualAt." }
        Say "$title $latest is installed."
        $start = if ($video) { 'Start DCS, and in the cockpit press Ctrl+Shift+D, then START STREAM. In the OH-58D, start DCS with the "DCS - TGP stream" desktop shortcut.' }
                 else { 'Start DCS, and in the cockpit press Ctrl+Shift+D.' }
        [void](Ask "$title $latest is installed.`n`n$start`n`nTo update later, close DCS and run this setup again.$notes")
    }
    Log '---- pilot setup finished ----'
    return 0
} catch {
    if ($script:stopMessage) { $message = $script:stopMessage }
    else { $message = "Setup stopped because something went wrong:`n$($_.Exception.Message)" }
    Log "STOPPED: $_ $($_.ScriptStackTrace)"
    try { [void](Ask "$message`n`nDetails are in:`n$LogPath" 'OK' 'Warning') }
    catch { Write-Host $message; Write-Host "Details are in: $LogPath"; Start-Sleep -Seconds 60 }
    return 10
} finally {
    if ([IO.Directory]::Exists($work)) { try { [IO.Directory]::Delete($work, $true) } catch {} }
}
