@echo off
rem DCS Data Gateway hub setup. Double-click this file.
rem
rem It sets up the hub on this PC: it copies the hub to one folder, writes its
rem settings with a new secret token, makes its certificate and a shortcut to
rem start it, and can connect the DCS server on this PC. This is a plain text
rem file: everything it does is written below, in PowerShell.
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
# With no parameters it asks in a window. The parameters are for tests
# (tests\test_hub_setup.ps1) and for a set-up with no window (-Quiet).
param(
    [string]$Source = '',          # the release's hub folder; default: this file's
    [string]$InstallDir = '',
    [string]$PublicName = '',      # the address pilots and JTACs connect to
    [ValidateSet('', 'here', 'other', 'later')][string]$DcsServer = '',
    [string]$DcsFolder = '',       # the DCS server's Saved Games folder
    [string]$SavedGames = '',      # the Saved Games folder that holds it
    [string]$Desktop = '',
    [string]$Startup = '',
    [string]$Python = '',
    [string]$OpenSsl = '',
    [string]$LogPath = '',
    [string]$FormPicture = '',     # save a picture of the window and stop
    [scriptblock]$OnForm,          # fills in the window in place of showing it; returns 'OK' or 'Cancel'
    [switch]$Firewall,
    [switch]$Shortcut,
    [switch]$AutoStart,
    [switch]$Start,
    [switch]$Quiet
)
$ErrorActionPreference = 'Stop'
$product = 'DCS Data Gateway hub'
$utf8 = New-Object Text.UTF8Encoding($false)
$onWindows = [Environment]::OSVersion.Platform -eq 'Win32NT'
if ($env:DGS_SELFTEST) { Write-Host 'DCS Data Gateway hub setup: self test ok'; return 0 }
if (-not $Source) { $Source = [IO.Path]::GetDirectoryName($env:DGS_SELF) }
if (-not $LogPath) { $LogPath = [IO.Path]::Combine([IO.Path]::GetTempPath(), 'dcs-data-gateway-hub-setup.log') }
$script:stopMessage = ''
$script:todo = New-Object Collections.ArrayList     # what the host still has to do

# ---------------------------------------------------------------- log and windows
# The token is never logged.
function Log([string]$text) {
    try { [IO.File]::AppendAllText($LogPath, ('{0:yyyy-MM-dd HH:mm:ss}  {1}{2}' -f (Get-Date), $text, [Environment]::NewLine), $utf8) } catch {}
}
function Say([string]$text) { Write-Host $text; Log $text }
function Show([string]$text, [string]$buttons = 'OK', [string]$icon = 'Information') {
    Log "ASK [$buttons] $text"
    if ($Quiet -or $OnForm) { Write-Host $text; return $(if ($buttons -eq 'YesNo') { 'No' } else { 'OK' }) }
    Add-Type -AssemblyName System.Windows.Forms
    $owner = New-Object Windows.Forms.Form -Property @{ TopMost = $true }   # so the box is not hidden
    try { $answer = [string][Windows.Forms.MessageBox]::Show($owner, $text, "$product setup", $buttons, $icon) }
    finally { $owner.Dispose() }
    Log "ANSWER $answer"
    return $answer
}
function Stop-Setup([string]$message) { $script:stopMessage = $message; throw $message }

# ---------------------------------------------------------------- Python and openssl
# Runs a program. -> its exit code and everything it printed
function Invoke-Tool([string]$exe, [string[]]$arguments) {
    $ErrorActionPreference = 'Continue'   # Windows PowerShell stops on a program's stderr otherwise
    try { $out = @(& $exe @arguments 2>&1 | ForEach-Object { "$_" }); $code = $LASTEXITCODE }
    catch { $out = @("$_"); $code = -1 }
    @{ Code = $code; Text = ($out -join "`n").Trim() }
}
# The full path of a Python 3.11 or later, or nothing
function Find-Python {
    $tries = New-Object Collections.ArrayList
    if ($Python) { [void]$tries.Add(@($Python)) }
    else {
        foreach ($name in 'py', 'python', 'python3') {
            $c = Get-Command $name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
            if (-not $c) { continue }
            if ($name -eq 'py') { [void]$tries.Add(@($c.Source, '-3')) } else { [void]$tries.Add(@($c.Source)) }
        }
        # a Python just installed is not on this window's PATH yet
        foreach ($root in @("$env:LOCALAPPDATA\Programs\Python", $env:ProgramFiles)) {
            if ($root -and [IO.Directory]::Exists($root)) {
                foreach ($d in [IO.Directory]::GetDirectories($root, 'Python3*') | Sort-Object -Descending) {
                    [void]$tries.Add(@([IO.Path]::Combine($d, 'python.exe')))
                }
            }
        }
    }
    foreach ($t in $tries) {
        $more = @(); if ($t.Count -gt 1) { $more = $t[1..($t.Count - 1)] }
        $r = Invoke-Tool $t[0] ($more + @('-c', 'import sys, ssl, tomllib; print(sys.executable) if sys.version_info >= (3, 11) else sys.exit(3)'))
        if ($r.Code -eq 0 -and $r.Text) { return @($r.Text -split "`n")[-1].Trim() }
    }
}
function Find-OpenSsl {
    if ($OpenSsl) { if ([IO.File]::Exists($OpenSsl)) { return $OpenSsl } else { return } }
    $c = Get-Command openssl -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($c) { return $c.Source }
    foreach ($root in $env:ProgramFiles, ${env:ProgramFiles(x86)}, "$env:LOCALAPPDATA\Programs") {
        if (-not $root) { continue }
        foreach ($p in 'Git\usr\bin\openssl.exe', 'Git\mingw64\bin\openssl.exe') {
            $full = [IO.Path]::Combine($root, $p)
            if ([IO.File]::Exists($full)) { return $full }
        }
    }
}
# Finds a program the hub needs, or offers to install it with winget.
function Get-Needed([string]$name, [scriptblock]$find, [string]$wingetId, [string]$page) {
    $found = & $find
    if ($found) { Say "Found $name`: $found"; return $found }
    $winget = Get-Command winget -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($winget -and (Show "The hub needs $name, and it is not on this PC.`n`nInstall it now with winget, Windows' own installer? Windows may ask for permission." 'YesNo' 'Question') -eq 'Yes') {
        Say "Installing $name ..."
        $p = Start-Process -FilePath $winget.Source -ArgumentList "install -e --id $wingetId --accept-package-agreements --accept-source-agreements" -Wait -PassThru
        Log "winget $wingetId ended with $($p.ExitCode)"
        $found = & $find
        if ($found) { return $found }
    }
    Stop-Setup "The hub needs $name. Install it from $page, then run this setup again."
}

# ---------------------------------------------------------------- answers
# -> the name as it goes into a URL, or nothing when it is not a name or address
function Get-HostName([string]$text) {
    $t = "$text".Trim() -replace '^\[(.*)\]$', '$1'
    if ($t.Contains(':')) {
        $ip = $null
        if ([Net.IPAddress]::TryParse($t, [ref]$ip)) { return "[$t]" }
        return
    }
    if ($t -match '\A[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?\z') { return $t }
}
function New-Token {
    $bytes = New-Object byte[] 32
    $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
    try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
    [Convert]::ToBase64String($bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
}
# Sets key = value in [section] of the settings text, over the line there now
# (commented out or not).
function Set-Setting([string]$text, [string]$section, [string]$key, [string]$value) {
    $lines = $text -split "`r?`n"
    $here = $false
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^\[([A-Za-z_]+)\]') { $here = $Matches[1] -eq $section; continue }
        if ($here -and $lines[$i] -match "^#?\s*$key\s*=(\s*\S+)?(?<rest>\s+#.*)?$") {
            $lines[$i] = "$key = $value$($Matches['rest'])"
            return $lines -join "`r`n"
        }
    }
    Stop-Setup "sadl-hub.example.toml has no line for [$section] $key, so this setup is older or newer than the hub beside it. Unzip the release again."
}
function Get-Setting([string]$text, [string]$section, [string]$key) {
    $here = $false
    foreach ($line in $text -split "`r?`n") {
        if ($line -match '^\[([A-Za-z_]+)\]') { $here = $Matches[1] -eq $section; continue }
        if ($here -and $line -match "^$key\s*=\s*(?:`"([^`"]*)`"|'([^']*)'|([^#\s]+))") {
            return "$($Matches[1])$($Matches[2])$($Matches[3])"
        }
    }
}

# ---------------------------------------------------------------- the DCS server
function Find-ServerFolders {
    if (-not $SavedGames -or -not [IO.Directory]::Exists($SavedGames)) { return }
    [IO.Directory]::GetDirectories($SavedGames) | Where-Object { [IO.Path]::GetFileName($_) -match '^DCS.*server' }
}
function Write-Text([string]$path, [string]$text) {
    [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path)) | Out-Null
    [IO.File]::WriteAllText($path, $text, $utf8)
}
# Installs the server's hook from the release and writes its config.
function Connect-ServerHere([string]$folder, [string]$token) {
    $release = [IO.Path]::GetDirectoryName($Source)
    $install = [IO.Path]::Combine($release, 'install.ps1')
    $dll = [IO.Path]::Combine($release, 'out', 'armatak_sadl.dll')
    $mod = [IO.Path]::Combine($folder, 'Mods', 'tech', 'ArmaTAK-SADL')
    $hook = [IO.Path]::Combine($folder, 'Scripts', 'Hooks', 'armatak_hub_server_hook.lua')
    if ([IO.File]::Exists([IO.Path]::Combine($mod, 'installed-by-omm.txt')) -and [IO.File]::Exists($hook)) {
        Say "Open Mod Manager installed the gateway in $folder, so its files were left alone."
    } elseif ([IO.File]::Exists($install) -and [IO.File]::Exists($dll)) {
        $shell = (Get-Process -Id $PID).Path
        $r = Invoke-Tool $shell @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $install, '-ServerOnly', '-SavedGames', $folder)
        Log "install.ps1: $($r.Text)"
        if ($r.Code -ne 0) {
            [void]$script:todo.Add("The DCS server's part was not installed. Stop the DCS server and run this setup again. ($(@($r.Text -split "`n")[0]))")
            return
        }
        Say "Installed the DCS server's part to $folder"
    } elseif (-not [IO.File]::Exists($hook)) {
        [void]$script:todo.Add("Install the gateway on the DCS server: this setup was not run from the release zip, so it has no files to install.")
    }
    $config = [IO.Path]::Combine($folder, 'Config', 'ArmaTAK-SADL-hub.lua')
    $lua = "-- DCS Data Gateway hub: this DCS server's link to the hub (docs\hub.md). Keep admin_token secret.`r`n" +
           "admin_token = '$token'`r`nhost = '127.0.0.1'`r`nport = 17302`r`n"
    if ([IO.File]::Exists($config)) {
        $old = [IO.File]::ReadAllText($config)
        if ($old.Contains("'$token'") -and $old -notmatch '(?m)^\s*url\s*=') { Say "Kept $config"; return }
        $copy = "$config.before-hub-setup"
        $n = 1
        while ([IO.File]::Exists($copy)) { $n++; $copy = "$config.before-hub-setup-$n" }
        [IO.File]::Copy($config, $copy)
        Say "Kept a copy of the old server config: $copy"
    }
    Write-Text $config $lua
    Say "Wrote $config"
    [void]$script:todo.Add('Restart the DCS server. Its log is Logs\ArmaTAK-SADL-hub.log.')
}

# ---------------------------------------------------------------- firewall, shortcuts
function Add-FirewallRules {
    if (-not $onWindows) { return }
    $script = '$ErrorActionPreference = "Stop"' + "`n"
    foreach ($r in @(@('TCP', 17300), @('TCP', 8087), @('UDP', 17200))) {
        $name = "DCS Data Gateway hub ($($r[0]) $($r[1]))"
        $script += "Get-NetFirewallRule -DisplayName '$name' -ErrorAction SilentlyContinue | Remove-NetFirewallRule`n"
        $script += "New-NetFirewallRule -DisplayName '$name' -Direction Inbound -Action Allow -Protocol $($r[0]) -LocalPort $($r[1]) | Out-Null`n"
    }
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($script))
    try {
        $p = Start-Process -FilePath 'powershell.exe' -ArgumentList "-NoProfile -EncodedCommand $encoded" -Verb RunAs -WindowStyle Hidden -Wait -PassThru
        if ($p.ExitCode -ne 0) { throw "it ended with $($p.ExitCode)" }
        Say 'Opened TCP 17300, TCP 8087 and UDP 17200 in Windows Firewall.'
    } catch {
        Log "firewall: $_"
        [void]$script:todo.Add("Open TCP 17300, TCP 8087 and UDP 17200 in this PC's firewall. Setup could not (it needs an administrator).")
    }
}
function Add-Shortcut([string]$folder, [string]$target) {
    if (-not $onWindows -or -not $folder) { return }
    try {
        $link = (New-Object -ComObject WScript.Shell).CreateShortcut([IO.Path]::Combine($folder, "$product.lnk"))
        $link.TargetPath = $target
        $link.WorkingDirectory = [IO.Path]::GetDirectoryName($target)
        $link.Save()
    } catch {
        Log "shortcut: $_"
        [void]$script:todo.Add("No shortcut could be made in $folder. Start the hub with $target")
    }
}

# ---------------------------------------------------------------- the window
# -> the answers by parameter name, or nothing when cancelled
function Read-Answers([bool]$keepSettings) {
    Add-Type -AssemblyName System.Windows.Forms, System.Drawing
    [Windows.Forms.Application]::EnableVisualStyles()
    $form = New-Object Windows.Forms.Form -Property @{
        Text = "$product setup"; FormBorderStyle = 'FixedDialog'; MaximizeBox = $false; StartPosition = 'CenterScreen'
        TopMost = $true; AutoScaleMode = 'Font'; Font = New-Object Drawing.Font('Segoe UI', 9)
        AutoSize = $true; AutoSizeMode = 'GrowAndShrink' }
    $panel = New-Object Windows.Forms.FlowLayoutPanel -Property @{
        FlowDirection = 'TopDown'; WrapContents = $false; AutoSize = $true; Padding = New-Object Windows.Forms.Padding(12) }
    $form.Controls.Add($panel)
    function Add-Control($type, $properties) {
        $c = New-Object "Windows.Forms.$type" -Property $properties
        if ($type -ne 'TextBox') { $c.AutoSize = $true }
        $panel.Controls.Add($c)
        $c
    }
    function Add-Label([string]$text) { [void](Add-Control Label @{ Text = $text; MaximumSize = New-Object Drawing.Size(520, 0); Margin = New-Object Windows.Forms.Padding(3, 8, 3, 2) }) }

    Add-Label 'Install the hub in this folder:'
    $dir = Add-Control TextBox @{ Name = 'dir'; Text = $InstallDir; Width = 520 }
    if ($keepSettings) {
        Add-Label 'There is a hub in that folder already. Its settings, token and certificate are kept; only the program files are updated.'
        $name = $null
    } else {
        Add-Label 'The address pilots and JTACs connect to (this PC''s public IP address or host name):'
        $name = Add-Control TextBox @{ Name = 'address'; Text = $PublicName; Width = 520 }
    }
    Add-Label 'Where is the DCS server?'
    $here = Add-Control RadioButton @{ Name = 'here'; Text = 'On this PC. Its Saved Games folder:' }
    $folder = Add-Control TextBox @{ Name = 'folder'; Text = $DcsFolder; Width = 520 }
    $other = Add-Control RadioButton @{ Name = 'other'; Text = 'On another PC (setup writes the command to run there)' }
    $later = Add-Control RadioButton @{ Name = 'later'; Text = 'Set it up later' }
    @{ here = $here; other = $other; later = $later }[$DcsServer].Checked = $true
    $firewallBox = Add-Control CheckBox @{ Name = 'firewall'; Text = 'Open the hub''s ports in Windows Firewall (asks for an administrator)'; Checked = [bool]$Firewall; Margin = New-Object Windows.Forms.Padding(3, 12, 3, 2) }
    $shortcutBox = Add-Control CheckBox @{ Name = 'shortcut'; Text = 'Desktop shortcut to start the hub'; Checked = [bool]$Shortcut }
    $autoBox = Add-Control CheckBox @{ Name = 'autostart'; Text = 'Start the hub when I sign in to Windows'; Checked = [bool]$AutoStart }
    $startBox = Add-Control CheckBox @{ Name = 'start'; Text = 'Start the hub now'; Checked = [bool]$Start }
    Add-Label 'Only this PC and private networks can send 9-lines at first. To let JTACs in over the internet, see "Who can task the jets" in docs\hub.md.'
    $buttons = New-Object Windows.Forms.FlowLayoutPanel -Property @{ AutoSize = $true; FlowDirection = 'LeftToRight'; Margin = New-Object Windows.Forms.Padding(0, 10, 0, 0) }
    $ok = New-Object Windows.Forms.Button -Property @{ Text = 'Set up'; DialogResult = 'OK'; AutoSize = $true }
    $cancel = New-Object Windows.Forms.Button -Property @{ Text = 'Cancel'; DialogResult = 'Cancel'; AutoSize = $true }
    $buttons.Controls.AddRange(@($ok, $cancel))
    $panel.Controls.Add($buttons)
    $form.AcceptButton = $ok
    $form.CancelButton = $cancel
    try {
        if ($FormPicture) {   # draws the window without showing it
            function New-Handles($c) { [void]$c.Handle; foreach ($child in $c.Controls) { New-Handles $child } }
            New-Handles $form
            $form.PerformLayout()
            $form.ClientSize = $panel.PreferredSize
            $picture = New-Object Drawing.Bitmap($form.Width, $form.Height)
            $form.DrawToBitmap($picture, (New-Object Drawing.Rectangle(0, 0, $form.Width, $form.Height)))
            $picture.Save($FormPicture)
            return
        }
        $pressed = if ($OnForm) { & $OnForm $form } else { [string]$form.ShowDialog() }
        if ($pressed -ne 'OK') { return }
        # Returned, not assigned here: this function cannot reach the setup's
        # variables when the .cmd runs it.
        $answers = @{
            InstallDir = $dir.Text.Trim()
            DcsFolder = $folder.Text.Trim().Trim('"')
            DcsServer = if ($here.Checked) { 'here' } elseif ($other.Checked) { 'other' } else { 'later' }
            Firewall = $firewallBox.Checked
            Shortcut = $shortcutBox.Checked
            AutoStart = $autoBox.Checked
            Start = $startBox.Checked
        }
        if ($name) { $answers.PublicName = $name.Text.Trim() }
        return $answers
    } finally { $form.Dispose() }
}

# ---------------------------------------------------------------- the setup
try {
    Log '---- hub setup started ----'
    foreach ($f in 'sadl_hub.py', 'sadl-hub.example.toml') {
        if (-not [IO.File]::Exists([IO.Path]::Combine($Source, $f))) {
            Stop-Setup "$f is not beside this setup. Unzip the whole gateway release first, then run Setup-Hub.cmd from its hub folder."
        }
    }
    if (-not $InstallDir) { $InstallDir = [IO.Path]::Combine([Environment]::GetFolderPath('UserProfile'), 'DCS-Data-Gateway-Hub') }
    if (-not $SavedGames -and $onWindows) { $SavedGames = [IO.Path]::Combine($env:USERPROFILE, 'Saved Games') }
    if (-not $PSBoundParameters.ContainsKey('Desktop') -and $onWindows) { $Desktop = [Environment]::GetFolderPath('Desktop') }
    if (-not $PSBoundParameters.ContainsKey('Startup') -and $onWindows) { $Startup = [Environment]::GetFolderPath('Startup') }
    if (-not $DcsFolder) { $DcsFolder = [string](@(Find-ServerFolders) | Select-Object -First 1) }
    if (-not $DcsServer) { $DcsServer = if ($DcsFolder) { 'here' } elseif ($Quiet) { 'later' } else { 'other' } }

    if (-not $Quiet) {
        if (-not $PSBoundParameters.ContainsKey('Shortcut')) { $Shortcut = [switch]$true }
        if (-not $PSBoundParameters.ContainsKey('Firewall')) { $Firewall = [switch]$true }
        if (-not $PSBoundParameters.ContainsKey('Start')) { $Start = [switch]$true }
    }

    # ask, until the answers can be used
    while ($true) {
        $keep = [IO.File]::Exists([IO.Path]::Combine($InstallDir, 'sadl-hub.toml'))
        if (-not $Quiet) {
            $answers = Read-Answers $keep
            if (-not $answers) {
                if ($FormPicture) { return 0 }
                Stop-Setup 'Cancelled. Nothing was changed.'
            }
            $InstallDir = $answers.InstallDir
            if ($answers.ContainsKey('PublicName')) { $PublicName = $answers.PublicName }
            $DcsFolder = $answers.DcsFolder
            $DcsServer = $answers.DcsServer
            $Firewall = $answers.Firewall
            $Shortcut = $answers.Shortcut
            $AutoStart = $answers.AutoStart
            $Start = $answers.Start
        }
        $problem = ''
        $hostName = $null
        if (-not $InstallDir -or -not [IO.Path]::IsPathRooted($InstallDir)) { $problem = 'Give a whole folder path to install the hub in, like C:\DCS-Data-Gateway-Hub.' }
        elseif (-not [IO.File]::Exists([IO.Path]::Combine($InstallDir, 'sadl-hub.toml'))) {
            $hostName = Get-HostName $PublicName
            if (-not $hostName) { $problem = 'Give the address pilots and JTACs connect to: an IP address or host name, with no http:// and no port.' }
        }
        if (-not $problem -and $DcsServer -eq 'here' -and -not ($DcsFolder -and [IO.Directory]::Exists($DcsFolder))) {
            $problem = 'Give the DCS server''s Saved Games folder (for example Saved Games\DCS.release_server), or choose another answer. Start the DCS server once if it has no folder yet.'
        }
        if (-not $problem) { break }
        if ($Quiet -or $OnForm) { Stop-Setup $problem }
        [void](Show $problem 'OK' 'Warning')
    }

    $py = Get-Needed 'Python 3.11 or later' { Find-Python } 'Python.Python.3.12' 'https://www.python.org/downloads/windows/'
    $settingsFile = [IO.Path]::Combine($InstallDir, 'sadl-hub.toml')
    $haveCert = $false
    if ([IO.File]::Exists($settingsFile)) {
        $old = [IO.File]::ReadAllText($settingsFile)
        $certName = Get-Setting $old 'clients' 'cert'
        if (-not $certName) { $certName = 'hub-cert.pem' }
        $certFile = if ([IO.Path]::IsPathRooted($certName)) { $certName } else { [IO.Path]::Combine($InstallDir, $certName) }
        $haveCert = [IO.File]::Exists($certFile)
    }
    $ssl = ''
    if (-not $haveCert) { $ssl = Get-Needed 'openssl (part of Git for Windows)' { Find-OpenSsl } 'Git.Git' 'https://git-scm.com/download/win' }

    # the program files; settings, certificate and logs there are never replaced
    [IO.Directory]::CreateDirectory($InstallDir) | Out-Null
    foreach ($f in [IO.Directory]::GetFiles($Source)) {
        $leaf = [IO.Path]::GetFileName($f)
        if (($leaf -like '*.py' -and $leaf -notlike 'test_*') -or $leaf -eq 'sadl-hub.example.toml') {
            [IO.File]::Copy($f, [IO.Path]::Combine($InstallDir, $leaf), $true)
        }
    }
    Say "Copied the hub to $InstallDir"

    if (-not [IO.File]::Exists($settingsFile)) {
        $token = New-Token
        $text = [IO.File]::ReadAllText([IO.Path]::Combine($InstallDir, 'sadl-hub.example.toml'))
        $text = Set-Setting $text 'hub' 'public_url' "`"wss://$($hostName):17300/sadl`""
        $text = Set-Setting $text 'hub' 'admin_token' "`"$token`""
        $text = Set-Setting $text 'server_hook' 'remote' $(if ($DcsServer -eq 'other') { 'true' } else { 'false' })
        Write-Text $settingsFile $text
        Say "Wrote $settingsFile"
    } else {
        $text = [IO.File]::ReadAllText($settingsFile)
        $token = Get-Setting $text 'hub' 'admin_token'
        if (-not $token -or $token -like 'change-me*') { Stop-Setup "Set admin_token in $settingsFile to a long random string, then run this setup again." }
        if ($DcsServer -eq 'other' -and (Get-Setting $text 'server_hook' 'remote') -ne 'true') {
            $text = Set-Setting $text 'server_hook' 'remote' 'true'
            Write-Text $settingsFile $text
            Say 'Turned on server_hook.remote, for a DCS server on another PC.'
        }
    }
    $url = Get-Setting $text 'hub' 'public_url'

    # the certificate and its pin. The hub's file names are relative to its folder.
    $oldPath = $env:PATH
    $oldFolder = [Environment]::CurrentDirectory
    Push-Location -LiteralPath $InstallDir
    try {
        [Environment]::CurrentDirectory = $InstallDir
        if (-not $haveCert) {
            $env:PATH = [IO.Path]::GetDirectoryName($ssl) + [IO.Path]::PathSeparator + $env:PATH
            $cn = ([Uri]$url).Host.Trim('[', ']')
            $r = Invoke-Tool $py @('sadl_hub.py', '--gen-cert', $cn, '-c', 'sadl-hub.toml')
            if ($r.Code -ne 0) { Stop-Setup "The certificate could not be made:`n$($r.Text)" }
            Say 'Made the certificate.'
        }
        $r = Invoke-Tool $py @('sadl_hub.py', '--pin', '-c', 'sadl-hub.toml')
        if ($r.Code -ne 0) { Stop-Setup "The hub could not read its settings or certificate:`n$($r.Text)" }
        $pin = @($r.Text -split "`n")[-1].Trim()
    } finally {
        Pop-Location
        [Environment]::CurrentDirectory = $oldFolder
        $env:PATH = $oldPath
    }

    # start file and shortcuts
    $startFile = [IO.Path]::Combine($InstallDir, 'Start-Hub.cmd')
    $batPython = $py.Replace('%', '%%')
    Write-Text $startFile ("@echo off`r`nrem Starts the $product. Leave the window open; Ctrl+C stops it.`r`nchcp 65001 >nul`r`n" +
        "title $product`r`ncd /d `"%~dp0`"`r`n`"$batPython`" sadl_hub.py -c sadl-hub.toml`r`npause`r`n")
    if ($Shortcut) { Add-Shortcut $Desktop $startFile }
    if ($AutoStart) { Add-Shortcut $Startup $startFile }

    if ($DcsServer -eq 'here') { Connect-ServerHere $DcsFolder $token }
    elseif ($DcsServer -eq 'other') {
        $forServer = [IO.Path]::Combine($InstallDir, 'For-the-DCS-server.txt')
        Write-Text $forServer ("Keep this file private: whoever has the token can act as your DCS server.`r`n`r`n" +
            "On the DCS server, stop DCS, unzip the gateway release, open PowerShell in that folder and run this one line:`r`n`r`n" +
            "powershell -ExecutionPolicy Bypass -File install.ps1 -ServerOnly -HubUrl `"$url`" -HubPin `"$pin`" -HubToken `"$token`"`r`n`r`n" +
            "If that server already has Config\ArmaTAK-SADL-hub.lua it is kept: put the url, pin and admin_token above into it by hand. Then start DCS.`r`n")
        [void]$script:todo.Add("Set up the DCS server with the line in $forServer")
    } else { [void]$script:todo.Add('Set up the DCS server: run this setup again and choose where it is.') }

    if ($Firewall) { Add-FirewallRules }
    else { [void]$script:todo.Add("Open TCP 17300, TCP 8087 and UDP 17200 in this PC's firewall.") }
    [void]$script:todo.Add('If this PC is behind a router, forward TCP 17300, TCP 8087 and UDP 17200 to it.')
    [void]$script:todo.Add('If JTACs connect over the internet, list their addresses in sadl-hub.toml. See "Who can task the jets" in docs\hub.md.')
    if ($DcsServer -ne 'later') { [void]$script:todo.Add('For F10 marks to jets without the mod, add net.allow_dostring_in = { "mission" } to the DCS server''s Config\autoexec.cfg.') }

    if ($Start) {
        if ($onWindows) { Start-Process -FilePath $startFile -WorkingDirectory $InstallDir }
    } else { [void]$script:todo.Add("Start the hub with $startFile") }

    $n = 0
    $list = ($script:todo | ForEach-Object { $n++; "$n. $_" }) -join "`n"
    [void](Show "The hub is set up in $InstallDir.`nPilots and the DCS server connect to $url.`nATAK and WinTAK: port 8087, TCP. ArmaTAK: port 17200.`n`nStill to do:`n$list")
    Log '---- hub setup finished ----'
    return 0
} catch {
    if ($script:stopMessage) { $message = $script:stopMessage }
    else { $message = "Setup stopped because something went wrong:`n$($_.Exception.Message)" }
    Log "STOPPED: $_ $($_.ScriptStackTrace)"
    try { [void](Show "$message`n`nDetails are in:`n$LogPath" 'OK' 'Warning') }
    catch { Write-Host $message; Write-Host "Details are in: $LogPath"; Start-Sleep -Seconds 60 }
    return 10
}
