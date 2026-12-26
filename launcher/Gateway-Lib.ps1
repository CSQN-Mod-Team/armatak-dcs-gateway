<#
Functions behind Gateway-Tools.ps1: bug reports and in-app updates. No window and no
questions in here, so tests\test_gateway_tools.ps1 can run all of it.

Bug reports: a zip on disk and a filled-in GitHub issue link. Nothing is sent from here.
Updates: latest.json in the public repository is the .sig.json of the newest release.
Install-Release.ps1 (with the public keys) checks it, checks the zip again, and runs the
release's own install.ps1. Everything that changed is put back if any of that fails.
#>

# The public repository with the release zips, latest.json and the bug reports.
# '' = not set up yet: reports are only saved, and there are no update checks.
$PublicRepo = 'CSQN-Mod-Team/armatak-dcs-gateway'

$ReportMarker = '<!-- armatak-gateway-bug-report v1 -->'
$MaxLinkBody = 5500                    # GitHub refuses very long links
$MaxLogBytes = 1MB                     # newest part of each log that goes in a report
$MaxZipBytes = 100MB
$BusyProcesses = 'DCS', 'DCS_server', 'armatak_vdd'
$Utf8 = New-Object System.Text.UTF8Encoding $false

function Test-Repo([string]$repo) { $repo -match '\A[A-Za-z0-9-]{1,39}/[A-Za-z0-9._-]{1,100}\z' }

# ---------------------------------------------------------------- files
# All of it is below one DCS Saved Games folder.
function Get-GatewayPaths([string]$savedGames) {
    $data = Join-Path $savedGames 'ArmaTAK-Gateway'
    @{
        SavedGames = $savedGames
        Mod        = Join-Path $savedGames 'Mods\tech\ArmaTAK-SADL'
        Dll        = Join-Path $savedGames 'Mods\tech\ArmaTAK-SADL\bin\armatak_sadl.dll'
        OmmMarker  = Join-Path $savedGames 'Mods\tech\ArmaTAK-SADL\installed-by-omm.txt'
        Hooks      = Join-Path $savedGames 'Scripts\Hooks'
        Config     = Join-Path $savedGames 'Config'
        Logs       = Join-Path $savedGames 'Logs'
        Data       = $data
        Reports    = Join-Path $data 'bugreports'
        Previous   = Join-Path $data 'previous'
        Settings   = Join-Path $data 'settings.json'
        Status     = Join-Path $data 'status.json'
        LastUpdate = Join-Path $data 'last-update.json'
        ToolError  = Join-Path $data 'last-error.txt'
        UpdateLog  = Join-Path $data 'update.log'
    }
}

# Newest part of a file that another program may have open. '' when there is none.
function Read-Shared([string]$path, [long]$max = 0) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return '' }
    $f = New-Object IO.FileStream $path, 'Open', 'Read', 'ReadWrite, Delete'
    try {
        if ($max -gt 0 -and $f.Length -gt $max) { [void]$f.Seek(-$max, 'End') }
        (New-Object IO.StreamReader $f, $Utf8).ReadToEnd()
    }
    finally { $f.Dispose() }
}

function Write-Text([string]$path, [string]$text) {
    [void][IO.Directory]::CreateDirectory((Split-Path $path))
    [IO.File]::WriteAllText("$path.tmp", $text, $Utf8)
    Move-Item -LiteralPath "$path.tmp" $path -Force
}

function Read-Json([string]$path) {
    try { $t = Read-Shared $path; if ($t) { return $t | ConvertFrom-Json } } catch { }
    $null
}

function Write-Json([string]$path, $value) { Write-Text $path ($value | ConvertTo-Json -Depth 5) }

# Only what the user changed, or what must be remembered, is in settings.json.
function Get-Setting($paths, [string]$name, $default) {
    $s = Read-Json $paths.Settings
    if ($s -and $s.PSObject.Properties[$name]) { $s.$name } else { $default }
}
function Set-Setting($paths, [string]$name, $value) {
    $h = [ordered]@{}
    $s = Read-Json $paths.Settings
    if ($s) { foreach ($p in $s.PSObject.Properties) { $h[$p.Name] = $p.Value } }
    $h[$name] = $value
    Write-Json $paths.Settings $h
}

# Open Mod Manager installed this gateway: its package has this file, and OMM removes it with
# the rest. OMM keeps its own record of the files, so only OMM may update or remove them.
function Test-Omm($paths) { Test-Path -LiteralPath $paths.OmmMarker -PathType Leaf }
$OmmError = 'this gateway was installed by Open Mod Manager: update it there'

function Get-InstalledVersion($paths) {
    if ((Read-Shared $paths.Dll) -match 'armatak_sadl ([0-9]+(\.[0-9]+){1,3})') { $Matches[1] } else { $null }
}

# ---------------------------------------------------------------- privacy
$SecretKey = '\w*(?:password|passwd|passphrase|secret|token|api_?key|private_?key|credential)\w*'
$LuaValue = '"(?:[^"\\\r\n]|\\.)*"|''(?:[^''\\\r\n]|\\.)*''|\[\[[\s\S]*?\]\]'

# Values in a settings file that must not appear anywhere in a report: passwords and the
# like, pairing codes, stream paths, and server names.
function Get-PrivateValues([string]$config) {
    $found = New-Object Collections.Generic.List[string]
    $key = "(?i)(?<!\w)(?:$SecretKey|code|pin|path|host|\w+_host)[""']?\s*\]?\s*=\s*($LuaValue)"
    foreach ($m in [regex]::Matches($config, $key)) {
        $v = $m.Groups[1].Value
        $v = if ($v.StartsWith('[[')) { $v.Substring(2, $v.Length - 4) } else { $v.Substring(1, $v.Length - 2) }
        $found.Add($v)
        $found.Add(($v -replace '\\(.)', '$1'))
    }
    foreach ($m in [regex]::Matches($config, '(?i)\b[a-z][a-z0-9+.-]*://(?:[^\s"''/@]*@)?([^\s"''/:?]+)')) { $found.Add($m.Groups[1].Value) }
    # An address of this PC or the LAN says nothing about anybody, and helps to read the log.
    @($found | Where-Object { $_.Length -ge 4 -and $_ -notmatch '\A[\d.]+\z' -and $_ -ne 'localhost' } |
        Sort-Object -Unique | Sort-Object Length -Descending)
}

function Test-PrivateIp([string]$ip) {
    $o = $ip.Split('.') | ForEach-Object { [int]$_ }
    if ($o | Where-Object { $_ -gt 255 }) { return $true }          # a version number, not an address
    $o[0] -in 0, 10, 127 -or $o[0] -ge 224 -or ($o[0] -eq 192 -and $o[1] -eq 168) -or
        ($o[0] -eq 172 -and $o[1] -ge 16 -and $o[1] -le 31) -or ($o[0] -eq 169 -and $o[1] -eq 254)
}

# Takes passwords, server names, public addresses and the Windows user's name out of a text.
function Protect-Text([string]$text, [string[]]$private = @(), [string]$userName = $env:USERNAME,
    [string]$computer = $env:COMPUTERNAME, [string]$userHome = $env:USERPROFILE) {
    if (-not $text) { return '' }
    # name = value, "name": "value" and name=value, whatever the file type
    $text = [regex]::Replace($text, "(?i)(?<!\w)($SecretKey[""']?\s*\]?\s*[=:]\s*)(?:$LuaValue)", '$1"(removed)"')
    $text = [regex]::Replace($text, "(?i)(?<!\w)($SecretKey=)[^\s""'&,;)]+", '$1(removed)')
    $text = [regex]::Replace($text, '(?i)\b(Bearer\s+)[\w.~+/=-]{8,}', '$1(removed)')
    foreach ($v in $private) { if ($v) { $text = [regex]::Replace($text, [regex]::Escape($v), '(removed)', 'IgnoreCase') } }
    # addresses: only this PC's, the LAN's and GitHub's are kept, without login or query
    $text = [regex]::Replace($text, '(?i)\b([a-z][a-z0-9+.-]*)://([^\s"''<>|,)]+)', {
        param($m)
        $rest = $m.Groups[2].Value -replace '\A[^/@]*@', ''
        $h = ($rest -split '[/:?#]', 2)[0]
        if ($h -match '\A(localhost|(www\.|raw\.)?github(usercontent)?\.com)\z' -or ($h -match '\A\d+(\.\d+){3}\z' -and (Test-PrivateIp $h))) {
            $m.Groups[1].Value + '://' + ($rest -replace '\?.*\z', '?(removed)')
        }
        else { $m.Groups[1].Value + '://(removed)' }
    })
    $text = [regex]::Replace($text, '(?i)\b[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}\b', '(id)')
    $seen = @{}
    $text = [regex]::Replace($text, '(?<![\d.])\d{1,3}(?:\.\d{1,3}){3}(?![\d.]*\d)', {
        param($m)
        if (Test-PrivateIp $m.Value) { return $m.Value }
        if (-not $seen.ContainsKey($m.Value)) { $seen[$m.Value] = "(address $($seen.Count + 1))" }
        $seen[$m.Value]
    })
    $text = [regex]::Replace($text, '(?i)(?<![\w:])(?:[0-9a-f]{1,4}:){2,7}(?::[0-9a-f]{1,4}|[0-9a-f]{1,4}){0,1}(?::[0-9a-f]{1,4})*(?![\w:])', {
        param($m)
        $ip = $null
        if ($m.Value -match '\A\d\d?:\d\d:\d\d\z' -or -not [Net.IPAddress]::TryParse($m.Value, [ref]$ip)) { $m.Value } else { '(address)' }
    })
    $text = [regex]::Replace($text, '(?i)\b(?!github\.com\b)(?:[a-z0-9-]+\.)+(?:com|org|net|io|ca|app|dev|uk|au|nz|us|eu|de|fr|nl|gg|tv|co|cloud|xyz|info|tech|online|site|host)\b(?!\.?\w)', '(server)')
    # C:\Users\name, also with / or \\ between the parts
    if ($userHome) {
        $parts = @($userHome -split '[\\/]+' | Where-Object { $_ } | ForEach-Object { [regex]::Escape($_) })
        $text = [regex]::Replace($text, ($parts -join '[\\/]+') + '(?![\w-])', '%USERPROFILE%', 'IgnoreCase')
    }
    $text = [regex]::Replace($text, '(?i)\b([a-z]:[\\/]+Users[\\/]+)(?!Public\b)[^\\/\r\n"'':;<>|]+', '$1(user)')
    foreach ($n in $userName, $computer) {
        if ($n -and $n.Length -ge 3) { $text = [regex]::Replace($text, '(?<!\w)' + [regex]::Escape($n) + '(?!\w)', '(user)', 'IgnoreCase') }
    }
    $text
}

# ---------------------------------------------------------------- bug report
# The newest DCS crash file: @{ Id; Text; Gateway (its DLL is in the call stack) } or $null.
function Get-LastCrash($paths, [int]$days = 7) {
    $f = Get-ChildItem -LiteralPath $paths.Logs -Filter '*.crash' -ErrorAction SilentlyContinue |
        Where-Object { $_.LastWriteTime -gt (Get-Date).AddDays(-$days) } | Sort-Object LastWriteTime | Select-Object -Last 1
    if (-not $f) { return $null }
    $t = (Read-Shared $f.FullName 16KB).Trim()
    @{ Id = $f.Name; Text = $t; Gateway = ($t -match 'armatak') }
}

# The gateway's own lines of dcs.log, and what DCS says about itself.
function Get-DcsLogLines([string]$text) {
    @($text -split '\r?\n' | Where-Object { $_ -match 'armatak|DCS/\d|ACCESS_VIOLATION|# ---' }) -join "`r`n"
}

# Everything the report says by itself. Read here, cleaned in New-Report.
function Get-ReportFacts($paths) {
    $log = Read-Shared (Join-Path $paths.Logs 'ArmaTAK-SADL.log') $MaxLogBytes
    $dcs = Read-Shared (Join-Path $paths.Logs 'dcs.log')
    $config = Read-Shared (Join-Path $paths.Config 'ArmaTAK-SADL.lua')
    $hubConfig = Read-Shared (Join-Path $paths.Config 'ArmaTAK-SADL-hub.lua')
    $v = Get-InstalledVersion $paths
    $state = New-Object Collections.Generic.List[string]
    $state.Add('Gateway: ' + $(if ($v) { $v } else { 'not installed' }) + $(if (Test-Omm $paths) { ', installed by Open Mod Manager' }))
    $state.Add('DCS: ' + $(if ($dcs -match 'DCS/([\d.]+)') { $Matches[1] } else { 'unknown' }) +
        $(if (Get-Process DCS, DCS_server -ErrorAction SilentlyContinue) { ', running' } else { ', not running' }))
    $state.Add('Windows: ' + [Environment]::OSVersion.Version)
    # The newest line of each kind says what the gateway was connected to.
    foreach ($p in @('Jet', 'SADL found.*'), @('Unit', 'player unit.*'), @('Inputs', 'inputs: .*'), @('Hub', 'hub: state .*'),
        @('Placement', 'map placement.*'), @('Video', 'video: .*'), @('Add-on', 'addon .*')) {
        $m = [regex]::Matches($log, '(?m)^[\d:.]+ (' + $p[1] + '?)\r?$')
        if ($m.Count) { $state.Add($p[0] + ': ' + $m[$m.Count - 1].Groups[1].Value) }
    }
    $logs = [ordered]@{
        'ArmaTAK-SADL.log'          = $log
        'ArmaTAK-SADL.log.1'        = Read-Shared (Join-Path $paths.Logs 'ArmaTAK-SADL.log.1') $MaxLogBytes
        'ArmaTAK-TGP-ffmpeg.log'    = Read-Shared (Join-Path $paths.Logs 'ArmaTAK-TGP-ffmpeg.log') $MaxLogBytes
        'armatak_tgp_launcher.log'  = Read-Shared (Join-Path ([IO.Path]::GetTempPath()) 'armatak_tgp_launcher.log') $MaxLogBytes
        'dcs-gateway-lines.txt'     = Get-DcsLogLines $dcs
        'dcs-old-gateway-lines.txt' = Get-DcsLogLines (Read-Shared (Join-Path $paths.Logs 'dcs.log.old'))
        'update.log'                = Read-Shared $paths.UpdateLog $MaxLogBytes
        'tools-error.txt'           = Read-Shared $paths.ToolError
    }
    $crash = Get-LastCrash $paths
    @{ State = $state; Logs = $logs; Config = $config; HubConfig = $hubConfig; Crash = $(if ($crash) { $crash.Text } else { '' }) }
}

# Cleans all of it. $form: Title, What, Steps, Expected, Settings ($false leaves the settings files out).
function New-Report([hashtable]$form, [hashtable]$facts) {
    $private = Get-PrivateValues ($facts.Config + "`n" + $facts.HubConfig)
    $r = @{ When = [DateTime]::UtcNow.ToString('yyyy-MM-dd HH:mm') + 'Z'; Logs = [ordered]@{}; Config = [ordered]@{} }
    foreach ($k in 'Title', 'What', 'Steps', 'Expected') { $r[$k] = (Protect-Text "$($form[$k])" $private).Trim() }
    if (-not $r.Title) {
        $t = ($r.What -replace '\s+', ' ')
        $r.Title = if (-not $t) { '(no description)' } elseif ($t.Length -gt 70) { $t.Substring(0, 69).TrimEnd() + '...' } else { $t }
    }
    $r.State = @($facts.State | ForEach-Object { Protect-Text $_ $private })
    $r.Crash = Protect-Text $facts.Crash $private
    foreach ($k in $facts.Logs.Keys) { if ($facts.Logs[$k]) { $r.Logs[$k] = Protect-Text $facts.Logs[$k] $private } }
    if ($form.Settings) {
        if ($facts.Config) { $r.Config['ArmaTAK-SADL.lua'] = Protect-Text $facts.Config $private }
        if ($facts.HubConfig) { $r.Config['ArmaTAK-SADL-hub.lua'] = Protect-Text $facts.HubConfig $private }
    }
    $r
}

# $lines: how many of the newest log lines go in. $short is for the link; the zip has it all.
function Format-Report($r, [int]$lines = 60, [bool]$short = $false) {
    $none = '_(not filled in)_'
    $o = New-Object Collections.Generic.List[string]
    $o.Add($ReportMarker)
    foreach ($s in @('What happened', $r.What), @('Steps to make it happen', $r.Steps), @('What you expected', $r.Expected)) {
        $o.Add("### $($s[0])"); $o.Add($(if ($s[1]) { $s[1] } else { $none })); $o.Add('')
    }
    $o.Add('### About this report')
    $o.Add("- When: $($r.When)")
    foreach ($s in $r.State) { $o.Add("- $s") }
    if ($r.Crash) {
        $c = @($r.Crash -split '\r?\n')
        if ($short) { $c = @($c | Select-Object -First 4) + @($c | Where-Object { $_ -match 'armatak' } | Select-Object -First 4) | Select-Object -Unique }
        $o.Add(''); $o.Add('### Last DCS crash'); $o.Add('```'); $o.AddRange([string[]]$c); $o.Add('```')
    }
    if ($lines -gt 0 -and $r.Logs['ArmaTAK-SADL.log']) {
        $l = @($r.Logs['ArmaTAK-SADL.log'].TrimEnd() -split '\r?\n' | Select-Object -Last $lines |
            ForEach-Object { if ($_.Length -gt 200) { $_.Substring(0, 200) + '...' } else { $_ } })
        $o.Add(''); $o.Add('### End of the gateway log'); $o.Add('```'); $o.AddRange([string[]]$l); $o.Add('```')
    }
    if ($short) { $o.Add(''); $o.Add('_Please drag the report zip (it is shown in Explorer) into this box before you submit._') }
    $o -join "`n"
}

function Limit-Text([string]$s, [int]$n) {
    if ($s.Length -le $n) { return $s }
    if ([char]::IsHighSurrogate($s[$n - 1])) { $n-- }               # half a character can't go in a link
    $s.Substring(0, $n) + "`n(cut, see the zip)"
}

# GitHub's new-issue page with the report filled in. No label: that needs rights on the repository.
function Get-IssueUrl([string]$repo, $r) {
    if (-not (Test-Repo $repo)) { throw 'no repository for bug reports is set' }
    $s = $r.Clone()
    $fits = $false
    foreach ($n in 25, 15, 8, 4, 0) {                               # the user's words matter more than the log
        $enc = [uri]::EscapeDataString((Limit-Text (Format-Report $s $n $true) 20000))
        if ($enc.Length -le $MaxLinkBody) { $fits = $true; break }
    }
    for ($max = 1500; -not $fits -and $max -ge 50; $max = [int]($max * 0.7)) {
        foreach ($k in 'What', 'Steps', 'Expected') { $s[$k] = Limit-Text $r[$k] $max }
        $s.State = @($r.State | ForEach-Object { if ($_.Length -gt 120) { $_.Substring(0, 120) } else { $_ } })
        $enc = [uri]::EscapeDataString((Format-Report $s 0 $true))
        $fits = $enc.Length -le $MaxLinkBody
    }
    $title = [uri]::EscapeDataString('[Bug] ' + ((Limit-Text $r.Title 120) -replace '\s+', ' '))
    "https://github.com/$repo/issues/new?title=$title&body=$enc"
}

# -> path of the zip. $screenshot: JPEG bytes or $null.
function Save-Report($paths, $r, [byte[]]$screenshot) {
    Add-Type -AssemblyName System.IO.Compression
    [void][IO.Directory]::CreateDirectory($paths.Reports)
    $base = Join-Path $paths.Reports ('DCS-Data-Gateway-bug-' + [DateTime]::UtcNow.ToString('yyyyMMdd-HHmmss'))
    $zip = "$base.zip"
    for ($i = 2; Test-Path -LiteralPath $zip; $i++) { $zip = "$base-$i.zip" }
    $file = [IO.File]::Create($zip)
    $z = New-Object IO.Compression.ZipArchive $file, ([IO.Compression.ZipArchiveMode]::Create)
    try {
        $add = {
            param([string]$name, [byte[]]$bytes)
            $s = $z.CreateEntry($name).Open()
            try { $s.Write($bytes, 0, $bytes.Length) } finally { $s.Dispose() }
        }
        & $add 'report.md' $Utf8.GetBytes((Format-Report $r))
        foreach ($k in $r.Logs.Keys) { & $add "logs/$k" $Utf8.GetBytes($r.Logs[$k]) }
        foreach ($k in $r.Config.Keys) { & $add "settings/$k" $Utf8.GetBytes($r.Config[$k]) }
        if ($screenshot) { & $add 'screenshot.jpg' $screenshot }
    }
    finally { $z.Dispose(); $file.Dispose() }
    $zip
}

# ---------------------------------------------------------------- version check
function Get-WebFile([string]$url, [string]$to, [long]$max, [scriptblock]$progress) {
    if ($url -notmatch '\Ahttps://') { throw 'only https addresses are read' }
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $q = [Net.HttpWebRequest]::Create($url)
    $q.Timeout = 20000; $q.ReadWriteTimeout = 30000; $q.UserAgent = 'ArmaTAK-Gateway'
    $a = $q.GetResponse()
    try {
        if ($a.ResponseUri.Scheme -ne 'https') { throw 'the server sent us to an address that is not https' }
        $in = $a.GetResponseStream()
        $out = [IO.File]::Create($to)
        try {
            $buf = New-Object byte[] 65536
            $got = 0L
            while (($n = $in.Read($buf, 0, $buf.Length)) -gt 0) {
                $got += $n
                if ($got -gt $max) { throw 'the file is larger than it should be' }
                $out.Write($buf, 0, $n)
                if ($progress) { & $progress $got }
            }
        }
        finally { $out.Dispose() }
    }
    finally { $a.Dispose() }
}

function New-TempFolder {
    $d = Join-Path ([IO.Path]::GetTempPath()) ('armatak-tools-' + [Guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($d)
    $d
}

# Reads latest.json -> @{ Version; Size; Signed; Json }. A version that is not signed is still
# returned, so the window can warn about it; it is never installed.
function Read-Announcement([string]$file, [string]$checker) {
    $text = Read-Shared $file
    if ($text.Length -gt 64KB) { throw 'the version file is too large' }
    try { $j = $text | ConvertFrom-Json } catch { throw 'the version file cannot be read' }
    if ("$($j.version)" -notmatch '\A[0-9]+(\.[0-9]+){1,3}\z') { throw 'the version file has no usable version' }
    $signed = $false
    try { $signed = "$(& $checker $file -VersionFile)" -ceq "$($j.version)" } catch { }
    @{ Version = "$($j.version)"; Size = $(if ($signed) { [long]$j.size } else { 0L }); Signed = $signed; Json = $text }
}

function Get-Announcement($paths, [string]$repo) {
    if (-not (Test-Repo $repo)) { throw 'updates are not set up in this version' }
    $tmp = New-TempFolder
    try {
        $f = Join-Path $tmp 'latest.json'
        Get-WebFile "https://raw.githubusercontent.com/$repo/main/latest.json" $f 64KB
        Read-Announcement $f (Join-Path $paths.Mod 'Install-Release.ps1')
    }
    finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
}

# As numbers: 0.10 is newer than 0.9.
function Test-Newer([string]$a, [string]$b) {
    if (-not $a -or -not $b) { return $false }
    $x = @($a.Split('.') | ForEach-Object { [long]$_ }) + 0, 0, 0; $y = @($b.Split('.') | ForEach-Object { [long]$_ }) + 0, 0, 0
    for ($i = 0; $i -lt 4; $i++) { if ($x[$i] -ne $y[$i]) { return $x[$i] -gt $y[$i] } }
    $false
}

# The address is made here from the version. The version file has no say in it.
function Get-ReleaseUrl([string]$repo, [string]$version) {
    "https://github.com/$repo/releases/download/v$version/ArmaTAK-DCS-gateway-v$version.zip"
}

# ---------------------------------------------------------------- install, undo, go back
# Files in the mod folder that belong to the user or to one PC.
$KeepFiles = 'launcher-settings.json', 'tgp-restore.json', 'tgp-monitor-backup.lua'

# The gateway's installed files: path below Saved Games -> SHA-256.
function Get-ProgramFiles($paths) {
    $h = @{}
    $list = @(Get-ChildItem -LiteralPath $paths.Mod -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -notin $KeepFiles })
    $list += @(Get-ChildItem -LiteralPath $paths.Hooks -Filter 'armatak_*_hook.lua' -File -ErrorAction SilentlyContinue)
    foreach ($f in $list) { $h[$f.FullName.Substring($paths.SavedGames.Length).TrimStart('\', '/')] = (Get-FileHash -LiteralPath $f.FullName -Algorithm SHA256).Hash }
    $h
}

function Get-SettingsFiles($paths) {
    'Config\ArmaTAK-SADL.lua', 'Config\ArmaTAK-SADL-hub.lua', 'Config\SRS_A3_Map.hpp', 'Config\MonitorSetup\ArmaTAK-TGP.lua',
    'Mods\tech\ArmaTAK-SADL\launcher-settings.json' | Where-Object { Test-Path -LiteralPath (Join-Path $paths.SavedGames $_) }
}

function Copy-Tree([string]$from, [string]$to, [string[]]$files) {
    foreach ($f in $files) {
        $t = Join-Path $to $f
        [void][IO.Directory]::CreateDirectory((Split-Path $t))
        for ($try = 1; ; $try++) {                                  # a virus scanner may hold a file for a moment
            try { Copy-Item -LiteralPath (Join-Path $from $f) $t -Force -ErrorAction Stop; break }
            catch { if ($try -ge 5) { throw }; Start-Sleep -Milliseconds 250 }
        }
    }
}

# Copies the installed files and the settings into $dir. -> the files with their hashes.
function Save-Snapshot($paths, [string]$dir) {
    if (Test-Path -LiteralPath $dir) { Remove-Item -LiteralPath $dir -Recurse -Force }
    $files = Get-ProgramFiles $paths
    Copy-Tree $paths.SavedGames (Join-Path $dir 'files') @($files.Keys)
    Copy-Tree $paths.SavedGames (Join-Path $dir 'settings') @(Get-SettingsFiles $paths)
    $files
}

# Puts files back from a snapshot and removes the ones that were added. Tries every file,
# then reports the ones that failed.
function Restore-Files($paths, [string]$dir, [string[]]$changed, [string[]]$added) {
    $bad = @()
    foreach ($f in $changed) { try { Copy-Tree $dir $paths.SavedGames @($f) } catch { $bad += $f } }
    foreach ($f in $added) {
        $p = Join-Path $paths.SavedGames $f
        try { if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Force -ErrorAction Stop } } catch { $bad += $f }
    }
    if ($bad) { throw "could not put back: $($bad -join ', '). A copy is in $dir" }
}

function Compare-Files([hashtable]$before, [hashtable]$after) {
    @{
        Changed = @($before.Keys | Where-Object { $after[$_] -ne $before[$_] } | Sort-Object)
        Added   = @($after.Keys | Where-Object { -not $before.ContainsKey($_) } | Sort-Object)
    }
}

# What must be closed before files can be replaced, or ''.
function Get-Busy { @(Get-Process -Name $BusyProcesses -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Name -Unique) -join ', ' }

function Add-UpdateLog($paths, [string]$s) {
    [void][IO.Directory]::CreateDirectory($paths.Data)
    [IO.File]::AppendAllText($paths.UpdateLog, (Get-Date -Format 'yyyy-MM-dd HH:mm:ss ') + $s + "`r`n", $Utf8)
}

# Runs a script in its own hidden PowerShell with nobody to answer questions.
# -> @{ Code; Output }. $idle is called while it runs.
function Invoke-Script([string]$file, [string[]]$arguments, [scriptblock]$idle, [int]$timeoutS = 300) {
    $i = New-Object Diagnostics.ProcessStartInfo
    $i.FileName = (Get-Process -Id $PID).Path
    $quoted = @($file) + $arguments | ForEach-Object { if ($_ -match '\A-\w+\z') { $_ } else { "'" + $_.Replace("'", "''") + "'" } }
    # The reason goes out as one plain line: PowerShell's own error text is wrapped and full of source code.
    $i.Arguments = '-NoProfile -ExecutionPolicy Bypass -Command "$ProgressPreference = ''SilentlyContinue''; ' +
        'try { & ' + ($quoted -join ' ') + ' } catch { [Console]::Out.WriteLine(''ERROR: '' + $_.Exception.Message); exit 1 }"'
    $i.UseShellExecute = $false; $i.CreateNoWindow = $true
    $i.RedirectStandardInput = $true; $i.RedirectStandardOutput = $true; $i.RedirectStandardError = $true
    $p = [Diagnostics.Process]::Start($i)
    $p.StandardInput.Close()
    $out = $p.StandardOutput.ReadToEndAsync(); $err = $p.StandardError.ReadToEndAsync()
    $end = (Get-Date).AddSeconds($timeoutS)
    while (-not $p.WaitForExit(100)) {
        if ($idle) { & $idle }
        if ((Get-Date) -gt $end) { $p.Kill(); [void]$p.WaitForExit(5000); return @{ Code = -1; Output = 'the installer did not finish in time' } }
    }
    $p.WaitForExit()
    @{ Code = $p.ExitCode; Output = ($out.Result + $err.Result).Trim() }
}

# Installs a downloaded release zip. $announced: from Read-Announcement. Throws with the
# reason; then the installed files are as they were. $noShortcut: see install.ps1.
function Install-Update($paths, $announced, [string]$zip, [bool]$noShortcut, [scriptblock]$idle) {
    if (Test-Omm $paths) { throw $OmmError }
    $from = Get-InstalledVersion $paths
    $to = $announced.Version
    if (-not $announced.Signed) { throw 'this release is not signed with the gateway''s release key' }
    if (-not (Test-Newer $to $from)) { throw "$to is not newer than the $from you have" }
    $busy = Get-Busy
    if ($busy) { throw "close $busy first" }
    [IO.File]::WriteAllText("$zip.sig.json", $announced.Json, $Utf8)
    $new = Join-Path $paths.Data 'previous.new'
    $before = Save-Snapshot $paths $new
    $settings = @(Get-SettingsFiles $paths)
    Add-UpdateLog $paths "update $from -> $to"
    try {
        $arguments = @('-Zip', $zip, '-SavedGames', $paths.SavedGames)
        if ($noShortcut) { $arguments += '-NoShortcut' }
        $r = Invoke-Script (Join-Path $paths.Mod 'Install-Release.ps1') $arguments $idle
        Add-UpdateLog $paths $r.Output
        if ($r.Code -ne 0) {
            $why = if ($r.Output -match '(?m)^ERROR: (?:NOT INSTALLED: )?([^\r\n]+)') { $Matches[1] } else { 'the installer failed, see update.log' }
            throw $why
        }
        $now = Get-InstalledVersion $paths
        if ($now -ne $to) { throw "the installed gateway says it is $now, not $to" }
        # an installer must not touch the settings; if one does, they go back
        $s = Join-Path $new 'settings'
        foreach ($f in $settings | Where-Object { $_ -like 'Config*' }) {
            $live = Join-Path $paths.SavedGames $f
            if (-not (Test-Path -LiteralPath $live) -or (Get-FileHash -LiteralPath $live).Hash -ne (Get-FileHash -LiteralPath (Join-Path $s $f)).Hash) { Copy-Tree $s $paths.SavedGames @($f) }
        }
    }
    catch {
        $why = $_.Exception.Message
        $d = Compare-Files $before (Get-ProgramFiles $paths)
        try {
            Restore-Files $paths (Join-Path $new 'files') $d.Changed $d.Added
            Copy-Tree (Join-Path $new 'settings') $paths.SavedGames $settings
        }
        catch { Add-UpdateLog $paths $_.Exception.Message; throw "The update failed ($why) and $($_.Exception.Message)" }
        Remove-Item -LiteralPath $new -Recurse -Force -ErrorAction SilentlyContinue
        Add-UpdateLog $paths "failed, everything put back: $why"
        throw "Nothing was changed: $why"
    }
    $d = Compare-Files $before (Get-ProgramFiles $paths)
    if (Test-Path -LiteralPath $paths.Previous) { Remove-Item -LiteralPath $paths.Previous -Recurse -Force }
    Move-Item -LiteralPath $new $paths.Previous
    Write-Json $paths.LastUpdate ([ordered]@{ from = $from; to = $to; installed = [DateTime]::UtcNow.ToString('o'); changed = $d.Changed; added = $d.Added })
    Add-UpdateLog $paths "installed $to"
}

# The last update, when it can still be undone: @{ From; To; Changed; Added; Installed } or $null.
function Get-UndoInfo($paths) {
    if (Test-Omm $paths) { return $null }
    $u = Read-Json $paths.LastUpdate
    if (-not $u -or -not (Test-Path -LiteralPath (Join-Path $paths.Previous 'files'))) { return $null }
    # another version was installed by hand since: the saved files no longer fit
    if ((Get-InstalledVersion $paths) -ne $u.to) { return $null }
    # PowerShell 7 reads the time as a date, Windows PowerShell as text
    $t = if ($u.installed -is [DateTime]) { $u.installed.ToUniversalTime() } else { [DateTime]::Parse($u.installed, [Globalization.CultureInfo]::InvariantCulture, 'RoundtripKind') }
    @{ From = $u.from; To = $u.to; Changed = @($u.changed); Added = @($u.added); Installed = $t }
}

function Undo-Update($paths) {
    $u = Get-UndoInfo $paths
    if (-not $u) { throw 'there is no earlier version to go back to' }
    $busy = Get-Busy
    if ($busy) { throw "close $busy first" }
    $tmp = Join-Path $paths.Data 'undo'
    $before = Save-Snapshot $paths $tmp
    try { Restore-Files $paths (Join-Path $paths.Previous 'files') $u.Changed $u.Added }
    catch {
        $why = $_.Exception.Message
        $d = Compare-Files $before (Get-ProgramFiles $paths)
        Restore-Files $paths (Join-Path $tmp 'files') $d.Changed $d.Added
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
        throw "Nothing was changed: $why"
    }
    Remove-Item -LiteralPath $tmp, $paths.LastUpdate -Recurse -Force -ErrorAction SilentlyContinue
    Add-UpdateLog $paths "went back $($u.To) -> $($u.From)"
    $u.From
}

# True when DCS has run since the last update and the new gateway never wrote its first log line.
function Test-UpdateDidNotStart($paths) {
    $u = Get-UndoInfo $paths
    if (-not $u) { return $false }
    $dcs = Get-Item -LiteralPath (Join-Path $paths.Logs 'dcs.log') -ErrorAction SilentlyContinue
    if (-not $dcs) { return $false }
    $text = Read-Shared $dcs.FullName
    # DCS writes when it opened the log; the hooks load a few minutes later
    if ($text -notmatch 'Log opened UTC (\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)') { return $false }
    $opened = [DateTime]::SpecifyKind([DateTime]::ParseExact($Matches[1], 'yyyy-MM-dd HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture), 'Utc')
    if ($opened -lt $u.Installed -or $dcs.LastWriteTimeUtc -lt $opened.AddMinutes(10)) { return $false }
    $log = Get-Item -LiteralPath (Join-Path $paths.Logs 'ArmaTAK-SADL.log') -ErrorAction SilentlyContinue
    -not ($log -and $log.LastWriteTimeUtc -gt $opened -and (Read-Shared $log.FullName).Contains("armatak_sadl $($u.To) loaded"))
}

# ---------------------------------------------------------------- run by the gateway when DCS starts
# At most one look per day, and none for an OMM install: OMM shows new versions itself. Writes status.json for the HELP tab and offers each crash once.
function Update-Status($paths, [string]$repo) {
    $current = Get-InstalledVersion $paths
    # the composer hook renames the last run's file, so that it only shows this run's
    $old = Read-Json $paths.Status
    if (-not $old) { $old = Read-Json "$($paths.Status).seen" }
    $s = [ordered]@{ current = $current; latest = ''; signed = $false; checked = 0; crash = $false; omm = (Test-Omm $paths); auto = [bool](Get-Setting $paths 'auto_check' $true) }
    if ($old) { $s.latest = "$($old.latest)"; $s.signed = [bool]$old.signed; $s.checked = [long]$old.checked }
    $now = [long]([DateTime]::UtcNow - [DateTime]'1970-01-01').TotalSeconds
    if (-not $s.omm -and $s.auto -and (Test-Repo $repo) -and [Math]::Abs($now - $s.checked) -gt 86400) {
        # no network is nothing to bother a pilot with: try again at the next start
        try { $a = Get-Announcement $paths $repo; $s.latest = $a.Version; $s.signed = $a.Signed; $s.checked = $now } catch { }
    }
    if ($s.omm -or -not (Test-Newer $s.latest $current)) { $s.latest = '' }
    $c = Get-LastCrash $paths
    if ($c -and $c.Gateway -and (Get-Setting $paths 'crash_offered' '') -ne $c.Id) {
        $s.crash = $true
        Set-Setting $paths 'crash_offered' $c.Id
    }
    Write-Json $paths.Status $s
}
