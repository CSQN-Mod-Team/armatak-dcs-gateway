<#
Start-DCS-TGP.ps1 -- one click: DCS with a hidden screen for the TGP video
stream (docs\tgp-video.md). install.ps1 puts a "DCS - TGP stream" shortcut to
this on the desktop.

  1. armatak_vdd.exe puts a virtual display next to the main monitor
     (above it; else right, below, or right of the rightmost monitor;
     "position" in launcher-settings.json) and keeps it there until DCS exits.
     The display comes from the Parsec Virtual Display Adapter or from the
     open-source Virtual Display Driver (VirtualDrivers/Virtual-Display-Driver);
     "driver" in launcher-settings.json: "auto" (default: Parsec if it is
     installed, else the open-source one), "parsec" or "vdd".
  2. DCS's display settings are set for this run (Config\options.lua: one
     window over the usual one and the hidden screen, Monitors = "ArmaTAK TGP")
     and the monitor setup is written: the pilot's own one plus the TGP display
     on the hidden screen.
  3. DCS starts. In the cockpit, Ctrl+Shift+D > TGP VIDEO > START STREAM.
  4. When DCS has exited, the display goes away and the settings are put back
     as they were, so starting DCS the usual way is unchanged.

  powershell -ExecutionPolicy Bypass -File Start-DCS-TGP.ps1 [-DcsExe <path>] [-Width 1920] [-Height 1080]
  ... -Gpu high|low  for this run, Windows' graphics preference for DCS.exe
                    (high = the discrete GPU); also "gpu" in launcher-settings.json
  ... -Restore      only put back settings a crashed run left behind
  ... -MakeShortcut only (re)make the desktop shortcut (install.ps1 does)

The first run also puts the "DCS - TGP stream" shortcut on the desktop if there
is none (Open Mod Manager only copies files). It does that once, and notes it in
Config\ArmaTAK-TGP-shortcut.txt: a shortcut the pilot deletes stays deleted.
If DCS.exe is not found it asks for it, and keeps the answer as "dcs_exe" in
launcher-settings.json. If a virtual display driver or ffmpeg is missing it
offers to install them with winget, and installs nothing without a Yes. After
a No to ffmpeg it does not offer it again ("no_ffmpeg_offer" in
launcher-settings.json: delete the line to be asked again).

Log: %TEMP%\armatak_tgp_launcher.log
#>
param(
    [string]$DcsExe = '',
    [int]$Width = 0,
    [int]$Height = 0,
    [string]$SavedGames = '',
    [ValidateSet('', 'high', 'low')][string]$Gpu = '',
    [switch]$Restore,
    [switch]$MakeShortcut,
    [switch]$NoWait          # tests: set up, start nothing, restore at once
)
$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$logFile = Join-Path $env:TEMP 'armatak_tgp_launcher.log'
function Log([string]$s) { Add-Content -Path $logFile -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss ') + $s) }
function Say([string]$s, [string]$icon = 'Information', [string]$buttons = 'OK') {
    Log "message: $s"
    Add-Type -AssemblyName PresentationFramework
    return [System.Windows.MessageBox]::Show($s, 'DCS Data Gateway TGP stream', $buttons, $icon)
}

# ---------------------------------------------------------------- settings
# The launcher lives in Saved Games\DCS\Mods\tech\ArmaTAK-SADL.
if (-not $SavedGames) { $SavedGames = (Resolve-Path (Join-Path $here '..\..\..')).Path }
$settingsFile = Join-Path $here 'launcher-settings.json'
$settings = @{}
if (Test-Path $settingsFile) {
    try { (Get-Content $settingsFile -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $settings[$_.Name] = $_.Value } }
    catch { Log "bad $settingsFile : $_" }
}
if (-not $Width) { $Width = if ($settings.width) { [int]$settings.width } else { 1920 } }
if (-not $Height) { $Height = if ($settings.height) { [int]$settings.height } else { 1080 } }
if (-not $Gpu -and $settings.gpu) { $Gpu = [string]$settings.gpu }
$gpuKey = 'HKCU:\Software\Microsoft\DirectX\UserGpuPreferences'
$optionsFile = Join-Path $SavedGames 'Config\options.lua'
$monitorFile = Join-Path $SavedGames 'Config\MonitorSetup\ArmaTAK-TGP.lua'
$restoreFile = Join-Path $here 'tgp-restore.json'
$monitorBackup = Join-Path $here 'tgp-monitor-backup.lua'
$setupName = 'ArmaTAK-TGP'

# The library folders listed in Steam's steamapps\libraryfolders.vdf.
function Get-VdfLibraries([string]$text) {
    foreach ($m in [regex]::Matches($text, '"path"\s+"((?:\\.|[^"\\])*)"')) {
        $m.Groups[1].Value -replace '\\(.)', '$1'
    }
}
# Where DCS would be in these Steam folders and in every library they list.
# [IO.Path]::Combine, not Join-Path: Join-Path fails on a drive that is not there.
function Get-SteamDcsCandidates($roots) {
    $libs = @()
    foreach ($root in @($roots)) {
        if (-not $root) { continue }
        $libs += $root
        try {
            $vdf = [IO.Path]::Combine($root, 'steamapps', 'libraryfolders.vdf')
            if (Test-Path -LiteralPath $vdf) { $libs += @(Get-VdfLibraries ([IO.File]::ReadAllText($vdf))) }
        } catch { Log "Steam libraries not read in ${root}: $_" }
    }
    foreach ($lib in $libs) {
        foreach ($bin in 'bin-mt', 'bin') {
            try { [IO.Path]::Combine([string[]]@($lib, 'steamapps', 'common', 'DCSWorld', $bin, 'DCS.exe')) }
            catch { Log "bad Steam library '$lib': $_" }
        }
    }
}
function Get-SteamRoots {
    (Get-ItemProperty -Path 'HKCU:\Software\Valve\Steam' -Name SteamPath -ErrorAction SilentlyContinue).SteamPath
    (Get-ItemProperty -Path 'HKLM:\SOFTWARE\WOW6432Node\Valve\Steam' -Name InstallPath -ErrorAction SilentlyContinue).InstallPath
}

function Find-Dcs {
    $c = @()
    if ($DcsExe) { $c += $DcsExe }
    if ($settings.dcs_exe) { $c += $settings.dcs_exe }
    $folders = @()
    foreach ($k in 'HKCU:\Software\Eagle Dynamics\DCS World', 'HKCU:\Software\Eagle Dynamics\DCS World OpenBeta') {
        $p = (Get-ItemProperty -Path $k -Name Path -ErrorAction SilentlyContinue).Path
        if ($p) { $folders += $p }
    }
    $folders += 'D:\DCS World', 'C:\Program Files\Eagle Dynamics\DCS World', 'C:\DCS World',
                'C:\Program Files (x86)\Steam\steamapps\common\DCSWorld'
    foreach ($p in $folders) {
        $c += [IO.Path]::Combine($p, 'bin-mt', 'DCS.exe'); $c += [IO.Path]::Combine($p, 'bin', 'DCS.exe')
    }
    $c += @(Get-SteamDcsCandidates @(Get-SteamRoots))
    foreach ($x in $c) { if ($x -and (Test-Path -LiteralPath $x)) { return (Resolve-Path -LiteralPath $x).Path } }
    return $null
}

# Sets one key of launcher-settings.json and keeps the others. A file that
# cannot be read as JSON is copied to <file>.bad first. Written with a byte-order
# mark, so that Windows PowerShell reads a folder name with accents back right.
function Save-Setting([string]$file, [string]$key, $value) {
    $all = New-Object PSObject
    if (Test-Path -LiteralPath $file) {
        try {
            $read = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
            if ($read) { $all = $read }
        } catch { Copy-Item -LiteralPath $file -Destination "$file.bad" -Force; Log "bad $file, kept as $file.bad" }
    }
    $all | Add-Member -NotePropertyName $key -NotePropertyValue $value -Force
    [IO.File]::WriteAllText($file, (ConvertTo-Json -InputObject $all -Depth 10), (New-Object Text.UTF8Encoding($true)))
}

# Windows' open-file box. -> the chosen path, or $null on Cancel
function Select-DcsExe {
    Add-Type -AssemblyName PresentationFramework
    $d = New-Object Microsoft.Win32.OpenFileDialog
    $d.Title = 'DCS Data Gateway: choose DCS.exe (in the bin-mt or bin folder of DCS World)'
    $d.Filter = 'DCS.exe|DCS.exe|Programs (*.exe)|*.exe'
    $d.CheckFileExists = $true
    if ($d.ShowDialog()) { return $d.FileName }
    return $null
}
# Asks until the file is DCS.exe or the pilot cancels, and remembers it. -> path | $null
function Request-DcsExe([string]$file) {
    while ($true) {
        $p = Select-DcsExe
        if (-not $p) { return $null }
        if ((Split-Path $p -Leaf) -eq 'DCS.exe') {
            try { Save-Setting $file 'dcs_exe' $p; Log "dcs_exe saved: $p" } catch { Log "dcs_exe not saved: $_" }
            return $p
        }
        Say 'That is not DCS.exe. Choose the file called DCS.exe, or press Cancel.' 'Warning' | Out-Null
    }
}

# ---------------------------------------------------------------- driver and ffmpeg
# The ffmpeg the gateway would find (M.find_ffmpeg in lua\armatak_tgp_video.lua),
# else the one on PATH. $places: the folders to look under.
function Find-Ffmpeg($places) {
    $c = @()
    function under([string]$base, [string]$sub) {
        if (-not $base) { return $null }
        return [IO.Path]::Combine($base, $sub)
    }
    function children([string]$base, [string]$like) {
        if ($base -and (Test-Path -LiteralPath $base)) {
            Get-ChildItem -LiteralPath $base -ErrorAction SilentlyContinue | Where-Object { $_.Name -like $like } |
                ForEach-Object { $_.FullName }
        }
    }
    function exe([string]$dir) { if ($dir) { [IO.Path]::Combine($dir, 'bin', 'ffmpeg.exe') } }
    $c += exe $places.mod
    $c += exe $places.cffmpeg
    foreach ($d in @(children $places.cffmpeg 'ffmpeg*')) { $c += exe $d }
    $winget = under $places.localAppData 'Microsoft'
    if ($winget) {
        $c += [IO.Path]::Combine($winget, 'WinGet', 'Links', 'ffmpeg.exe')
        foreach ($pk in @(children ([IO.Path]::Combine($winget, 'WinGet', 'Packages')) '*ffmpeg*')) {
            foreach ($d in @(children $pk 'ffmpeg*')) { $c += exe $d }
        }
    }
    if ($places.userProfile) { $c += [IO.Path]::Combine($places.userProfile, 'scoop', 'shims', 'ffmpeg.exe') }
    if ($places.programData) { $c += [IO.Path]::Combine($places.programData, 'chocolatey', 'bin', 'ffmpeg.exe') }
    $c += exe (under $places.programFiles 'ffmpeg')
    foreach ($x in $c) { if ($x -and (Test-Path -LiteralPath $x)) { return $x } }
    if ($places.onPath) { return $places.onPath }
    return $null
}

# What is there: @{ parsec; vdd; ffmpeg }. The drivers are looked for as
# install.ps1 does. When Windows lists no devices at all, that says nothing, and
# both count as there.
function Get-InstalledParts {
    $pnp = @(Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue)
    $parsec = $pnp.Count -eq 0 -or [bool]($pnp | Where-Object { $_.FriendlyName -like '*Parsec Virtual Display*' })
    $vdd = $pnp.Count -eq 0 -or [bool]($pnp | Where-Object { ($_.HardwareID -contains 'Root\MttVDD') -or ($_.HardwareID -contains 'MttVDD') })
    $onPath = (Get-Command ffmpeg -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
    $ffmpeg = Find-Ffmpeg @{ mod = $here; cffmpeg = 'C:\ffmpeg'; localAppData = $env:LOCALAPPDATA; userProfile = $env:USERPROFILE
                             programData = $env:ProgramData; programFiles = $env:ProgramFiles; onPath = $onPath }
    return @{ parsec = $parsec; vdd = $vdd; ffmpeg = [bool]$ffmpeg }
}

# What to offer: 'driver' (Parsec's), 'ffmpeg', both or neither. With "driver":
# "vdd" the pilot has chosen the other driver, so Parsec's is never offered.
function Get-MissingParts($found, [string]$driver, [bool]$ffmpegDeclined) {
    $haveDriver = switch ($driver) {
        'parsec' { $found.parsec }
        'vdd'    { $true }
        default  { $found.parsec -or $found.vdd }
    }
    if (-not $haveDriver) { 'driver' }
    if (-not $found.ffmpeg -and -not $ffmpegDeclined) { 'ffmpeg' }
}

function Find-Winget { return (Get-Command winget -ErrorAction SilentlyContinue).Source }
# In its own window, as the launcher's is hidden. Waits for winget only, not for
# anything an installer leaves running.
function Invoke-Winget([string]$winget, [string]$id) {
    Log "winget install $id"
    $p = Start-Process -FilePath $winget -WindowStyle Normal -PassThru -ArgumentList @(
        'install', '--id', $id, '-e', '--accept-source-agreements', '--accept-package-agreements')
    $null = $p.Handle   # or Windows PowerShell loses the exit code
    $p.WaitForExit()
    Log "winget install $id ended with $($p.ExitCode)"
}

# Offers what is missing for the TGP stream, in one question. Nothing is shown
# when all is there, and nothing is installed without a Yes.
function Install-MissingParts([string]$driver, [string]$file) {
    $need = @(Get-MissingParts (Get-InstalledParts) $driver ([bool]$settings.no_ffmpeg_offer))
    if (-not $need) { return }
    $parts = @{
        driver = @{ id = 'Parsec.ParsecVDD'; name = 'Parsec Virtual Display Adapter (the hidden screen for the pod picture)'; from = 'parsec.app' }
        ffmpeg = @{ id = 'Gyan.FFmpeg'; name = 'ffmpeg (sends the pod video)'; from = 'gyan.dev/ffmpeg, unzipped into C:\ffmpeg' }
    }
    $names = ($need | ForEach-Object { '- ' + $parts[$_].name }) -join "`n"
    $winget = Find-Winget
    if (-not $winget) {
        $where = ($need | ForEach-Object { '- ' + $parts[$_].name + ': ' + $parts[$_].from }) -join "`n"
        Say "The TGP video stream needs:`n$where`n`nwinget is not on this PC, so install it from there." 'Warning' | Out-Null
        if ($need -contains 'ffmpeg') { Save-Setting $file 'no_ffmpeg_offer' $true }   # said once
        return
    }
    $ids = ($need | ForEach-Object { $parts[$_].id }) -join ', '
    $a = Say ("The TGP video stream needs:`n$names`n`nDownload and install now with winget ($ids)? Yes means you accept " +
              "their licence terms. Windows may ask for permission.") 'Question' 'YesNo'
    if ($a -ne 'Yes') {
        Log "not installed (pilot): $($need -join ', ')"
        if ($need -contains 'ffmpeg') { Save-Setting $file 'no_ffmpeg_offer' $true }
        return
    }
    foreach ($n in $need) {
        try { Invoke-Winget $winget $parts[$n].id } catch { Log "winget install $($parts[$n].id) failed: $_" }
    }
    $left = @(Get-MissingParts (Get-InstalledParts) $driver $false | Where-Object { $need -contains $_ })
    if ($left) {
        $names = ($left | ForEach-Object { '- ' + $parts[$_].name }) -join "`n"
        Say "Still missing:`n$names`n`nA restart of Windows may be needed. If it is still missing after that, install it by hand." 'Warning' | Out-Null
    }
}

# ---------------------------------------------------------------- desktop shortcut
function Save-TgpShortcut([string]$link, [string]$folder, [string]$dcs) {
    $lnk = (New-Object -ComObject WScript.Shell).CreateShortcut($link)
    $lnk.TargetPath = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $lnk.Arguments = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + (Join-Path $folder 'Start-DCS-TGP.ps1') + '"'
    $lnk.WorkingDirectory = $folder
    $lnk.Description = 'DCS with a hidden screen for the DCS Data Gateway TGP video stream'
    if ($dcs) { $lnk.IconLocation = "$dcs,0" }
    $lnk.Save()
}
# Once per DCS folder: $note says it has been done. A shortcut that is already
# there is left as it is. A failure leaves no note, so the next run tries again.
function Add-FirstRunShortcut([string]$desktop, [string]$note, [string]$folder, [string]$dcs) {
    if (-not $desktop -or (Test-Path -LiteralPath $note)) { return }
    $link = Join-Path $desktop 'DCS - TGP stream.lnk'
    if (-not (Test-Path -LiteralPath $link)) {
        Save-TgpShortcut $link $folder $dcs
        Log "desktop shortcut made: $link"
    }
    New-Item -ItemType Directory -Force (Split-Path $note) | Out-Null
    Set-Content -LiteralPath $note -Value 'The "DCS - TGP stream" desktop shortcut has been set up. Delete this file to have the next start make it again.'
}

# ---------------------------------------------------------------- options.lua
# Edits keys of the ["graphics"] table only, leaving the rest of the file as DCS wrote it.
function Read-Text([string]$path) {
    $bytes = [IO.File]::ReadAllBytes($path)
    $bom = $bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF
    return @{ text = [Text.Encoding]::UTF8.GetString($bytes, $(if ($bom) { 3 } else { 0 }), $bytes.Length - $(if ($bom) { 3 } else { 0 })); bom = $bom }
}
function Write-Text([string]$path, [string]$text, [bool]$bom) {
    [IO.File]::WriteAllText($path, $text, (New-Object Text.UTF8Encoding($bom)))
}
# The inside of table $name (["name"] = { or name = {): @{ start; end } | $null.
# $name '*' = the whole file, at any depth.
function Table-Span([string]$text, [string]$name = 'graphics') {
    if ($name -eq '*') { return @{ start = 0; end = $text.Length; any = $true } }
    $m = [regex]::Match($text, '(\["' + [regex]::Escape($name) + '"\]|(?<![\w"])' + [regex]::Escape($name) + ')\s*=\s*\{')
    if (-not $m.Success) { return $null }
    $depth = 0
    for ($i = $m.Index + $m.Length - 1; $i -lt $text.Length; $i++) {
        $ch = $text[$i]
        if ($ch -eq '"') {   # skip a string
            $i++
            while ($i -lt $text.Length -and $text[$i] -ne '"') { if ($text[$i] -eq '\') { $i++ }; $i++ }
            continue
        }
        if ($ch -eq '{') { $depth++ }
        elseif ($ch -eq '}') { $depth--; if ($depth -eq 0) { return @{ start = $m.Index + $m.Length; end = $i } } }
    }
    return $null
}
# Puts table $name of $text back to what $saved says (@{ present; body }): the
# body between its braces, or no table at all. DCS writes appSettings.lua
# monitors = { ... } on exit, with the hidden screen in it. -> new text
function Restore-TableBody([string]$text, [string]$name, $saved) {
    $span = Table-Span $text $name
    if ($saved.present) {
        if ($span) { return $text.Substring(0, $span.start) + $saved.body + $text.Substring($span.end) }
        return $text   # gone now: DCS rebuilds it, leave it
    }
    if (-not $span) { return $text }
    $m = [regex]::Match($text, '(?m)^[ \t]*(\["' + [regex]::Escape($name) + '"\]|(?<![\w"])' + [regex]::Escape($name) + ')\s*=\s*\{')
    if (-not $m.Success) { return $text }
    $end = $span.end + 1
    $rest = [regex]::Match($text.Substring($end), '^[ \t]*[,;]?[ \t]*\r?\n?')
    return $text.Substring(0, $m.Index) + $text.Substring($end + $rest.Length)
}
# The first match of $rx in $body that is not inside a nested table.
function Top-Match([string]$body, [regex]$rx) {
    foreach ($m in $rx.Matches($body)) {
        $depth = 0
        for ($i = 0; $i -lt $m.Index; $i++) {
            $ch = $body[$i]
            if ($ch -eq '"') { $i++; while ($i -lt $m.Index -and $body[$i] -ne '"') { if ($body[$i] -eq '\') { $i++ }; $i++ }; continue }
            if ($ch -eq '{') { $depth++ } elseif ($ch -eq '}') { $depth-- }
        }
        if ($depth -eq 0) { return $m }
    }
    return $null
}
function Graphics-Span([string]$text) { return Table-Span $text 'graphics' }
function Set-GraphicsKey([string]$text, [string]$key, $literal) { return Set-TableKey $text 'graphics' $key $literal }
function Get-GraphicsKey([string]$text, [string]$key) { return Get-TableKey $text 'graphics' $key }
# Sets ["key"] = literal directly inside table $table ($null literal: removes it).
# -> @{ text = new text; old = the old literal, or $null when the key was absent }
function Set-TableKey([string]$text, [string]$table, [string]$key, $literal) {
    $span = Table-Span $text $table
    if (-not $span) { throw "no [`"$table`"] table" }
    $body = $text.Substring($span.start, $span.end - $span.start)
    $rx = [regex]('(?m)^(\s*\["' + [regex]::Escape($key) + '"\]\s*=\s*)([^,\r\n]+)(,?)')
    $m = if ($span.any) { $x = $rx.Match($body); if ($x.Success) { $x } else { $null } } else { Top-Match $body $rx }
    $old = $null
    if ($m) {
        $old = $m.Groups[2].Value.Trim()
        if ($null -eq $literal) {   # drop the line, and its line break
            $at = $m.Index; $n = $m.Length
            if ($at -gt 0 -and $body[$at - 1] -eq "`n") { $at--; $n++ }
            if ($at -gt 0 -and $body[$at - 1] -eq "`r") { $at--; $n++ }
            $body = $body.Remove($at, $n)
        }
        else { $body = $body.Substring(0, $m.Groups[2].Index) + $literal + $body.Substring($m.Groups[2].Index + $m.Groups[2].Length) }
    } elseif ($null -ne $literal) {
        $body = "`n`t`t[`"$key`"] = $literal," + $body
    }
    return @{ text = $text.Substring(0, $span.start) + $body + $text.Substring($span.end); old = $old }
}
function Get-TableKey([string]$text, [string]$table, [string]$key) {
    $span = Table-Span $text $table
    if (-not $span) { return $null }
    $body = $text.Substring($span.start, $span.end - $span.start)
    $rx = [regex]('(?m)^\s*\["' + [regex]::Escape($key) + '"\]\s*=\s*([^,\r\n]+)')
    $m = if ($span.any) { $x = $rx.Match($body); if ($x.Success) { $x } else { $null } } else { Top-Match $body $rx }
    if ($m) { return $m.Groups[1].Value.Trim() } else { return $null }
}

# Puts back what a run changed (from tgp-restore.json).
function Restore-Settings {
    if (-not (Test-Path $restoreFile)) { return }
    $r = Get-Content $restoreFile -Raw | ConvertFrom-Json
    foreach ($e in @($r.changes)) {
        $path = Join-Path $SavedGames $e.file
        if (-not (Test-Path $path)) { continue }
        try {
            $f = Read-Text $path
            $old = if ($e.old -eq '<absent>') { $null } else { $e.old }
            Write-Text $path (Set-TableKey $f.text $e.table $e.key $old).text $f.bom
        } catch { Log "restore $($e.file) $($e.table).$($e.key) failed: $_" }
    }
    if ($r.appsettings_monitors) {
        $path = Join-Path $SavedGames 'Config\appSettings.lua'
        if (Test-Path $path) {
            try {
                $f = Read-Text $path
                $t = Restore-TableBody $f.text 'monitors' $r.appsettings_monitors
                if ($t -ne $f.text) { Write-Text $path $t $f.bom }
            } catch { Log "restore appSettings.lua monitors failed: $_" }
        }
    }
    if ($r.monitor_backup -eq 'copy' -and (Test-Path $monitorBackup)) {
        Copy-Item $monitorBackup $monitorFile -Force; Remove-Item $monitorBackup
    } elseif ($r.monitor_backup -eq 'none' -and (Test-Path $monitorFile)) {
        Remove-Item $monitorFile
    }
    if ($r.monitor_virtual_w -and (Test-Path $monitorFile)) {   # restore files from before 2026-12-22
        $f = Read-Text $monitorFile
        Write-Text $monitorFile ([regex]::Replace($f.text, '(?m)^local VIRTUAL_W = [^\r\n-]*', "local VIRTUAL_W = $($r.monitor_virtual_w) ")) $f.bom
    }
    if ($r.gpu_exe) {
        try {
            if ($r.gpu_old -eq '<absent>') { Remove-ItemProperty -Path $gpuKey -Name $r.gpu_exe -ErrorAction SilentlyContinue }
            else { Set-ItemProperty -Path $gpuKey -Name $r.gpu_exe -Value $r.gpu_old }
        } catch { Log "restore gpu preference failed: $_" }
    }
    Remove-Item $restoreFile
    Log 'settings restored'
}

# ---------------------------------------------------------------- layout
# Where the hidden screen goes, in desktop pixels. $screens: the real
# monitors; $own: the rectangle DCS normally uses (x, y, w, h). Tries above
# it, then right of it, below it, and right of the rightmost monitor; the
# first spot that overlaps no monitor and touches one wins. -> @{x; y; where} | $null
function Pick-HiddenSpot($screens, $own, [int]$vw, [int]$vh, [string]$prefer = 'above') {
    $right = ($screens | ForEach-Object { $_.x + $_.w } | Measure-Object -Maximum).Maximum
    $all = [ordered]@{
        above     = @{ x = $own.x; y = $own.y - $vh }
        right     = @{ x = $own.x + $own.w; y = $own.y }
        below     = @{ x = $own.x; y = $own.y + $own.h }
        rightmost = @{ x = [int]$right; y = $own.y }
    }
    $order = @($prefer) + @($all.Keys | Where-Object { $_ -ne $prefer })
    foreach ($k in $order) {
        if (-not $all.Contains($k)) { continue }
        $c = $all[$k]
        $overlap = $false; $touch = $false
        foreach ($s in $screens) {
            $ix = [math]::Min($c.x + $vw, $s.x + $s.w) - [math]::Max($c.x, $s.x)
            $iy = [math]::Min($c.y + $vh, $s.y + $s.h) - [math]::Max($c.y, $s.y)
            if ($ix -gt 0 -and $iy -gt 0) { $overlap = $true; break }
            if (($ix -eq 0 -and $iy -gt 0) -or ($iy -eq 0 -and $ix -gt 0)) { $touch = $true }
        }
        if (-not $overlap -and $touch) { return @{ x = [int]$c.x; y = [int]$c.y; where = $k } }
    }
    return $null
}

# The monitor setup DCS uses for this run: the pilot's own setup (run with
# `screen` as their usual window, every viewport moved by dx, dy if the window
# now starts higher or further left), then the MFCD / TEDAC on the hidden screen.
function New-TgpMonitorSetup([string]$baseName, [string]$baseText, [int]$dx, [int]$dy, [int]$w, [int]$h,
                             [int]$tx, [int]$ty, [int]$size, [int]$winX, [int]$winY) {
    if (-not $baseText) {
        $baseText = "Viewports = { Center = { x = 0, y = 0, width = screen.width, height = screen.height, viewDx = 0, viewDy = 0, aspect = screen.aspect } }`nUIMainView = Viewports.Center`nGU_MAIN_VIEWPORT = Viewports.Center`n"
    }
    # the name goes into a Lua comment and a Lua string
    $safe = $baseName -replace '[^\w .()+-]', '_'
    $nl = "`n"
    return (@(
        '-- ArmaTAK TGP: written by Start-DCS-TGP.ps1 for this DCS run only; put back when DCS exits.'
        "-- The pilot's own monitor setup ""$safe"", plus the TGP display on the hidden screen."
        '_ = _ or function(p) return p end'
        "local ARMATAK = { dx = $dx, dy = $dy, w = $w, h = $h }"
        'local armatak_screen = screen'
        'screen = { width = ARMATAK.w, height = ARMATAK.h, aspect = ARMATAK.w / ARMATAK.h }'
        "-- ---- begin $safe"
        $baseText.TrimEnd()
        "-- ---- end $safe"
        'screen = armatak_screen'
        'if ARMATAK.dx ~= 0 or ARMATAK.dy ~= 0 then'
        '    -- DCS''s cockpit scripts run this file with only `screen` and `_` (no type, pairs,'
        '    -- getfenv): with those missing, the viewports are moved by name.'
        '    local type, pairs, getfenv = type, pairs, getfenv'
        '    local seen = {}'
        '    local function shift(t)'
        '        if t and not seen[t] and (not type or (type(t) == "table" and type(t.x) == "number" and type(t.y) == "number"))'
        '           and t.x and t.y and t.width and t.height then'
        '            seen[t] = true; t.x = t.x + ARMATAK.dx; t.y = t.y + ARMATAK.dy'
        '        end'
        '    end'
        '    if type and pairs then'
        '        local env = getfenv and getfenv(1)'
        '        if type(env) == "table" then for _, v in pairs(env) do shift(v) end end'
        '        if type(Viewports) == "table" then for _, v in pairs(Viewports) do shift(v) end end'
        '    elseif Viewports then'
        '        shift(Viewports.Center); shift(Viewports.Left); shift(Viewports.Right); shift(Viewports.Top); shift(Viewports.Bottom)'
        '    end'
        '    shift(UIMainView); shift(GU_MAIN_VIEWPORT)'
        '    shift(LEFT_MFCD); shift(CENTER_MFCD); shift(RIGHT_MFCD); shift(EHSI); shift(TEDAC)'
        '    shift(LEFT_MFD); shift(RIGHT_MFD); shift(CENTER_MFD); shift(LEFT_DDI); shift(RIGHT_DDI); shift(AMPCD)'
        'end'
        '-- The menu and other UI go on the main view, not over the whole window (DCS'
        "-- 1camera.lua sets neither; tested 2026-12-22: the menu filled the 2560x2520 window)."
        'if Viewports and Viewports.Center then'
        '    UIMainView = UIMainView or Viewports.Center'
        '    GU_MAIN_VIEWPORT = GU_MAIN_VIEWPORT or Viewports.Center'
        'end'
        "name = _('ArmaTAK TGP')"
        "Description = 'Your monitor setup ($safe) plus the TGP display for the DCS Data Gateway stream'"
        "RIGHT_MFCD = { x = $tx, y = $ty, width = $size, height = $size }"
        "TEDAC = { x = $tx, y = $ty, width = $size, height = $size }"
        "ARMATAK_WINDOW = { x = $winX, y = $winY }   -- where the DCS window starts on the desktop"
    ) -join $nl) + $nl
}

$shortcutNote = Join-Path $SavedGames 'Config\ArmaTAK-TGP-shortcut.txt'
if ($MakeShortcut) {   # asked for: written whether or not there is one
    $desktop = [Environment]::GetFolderPath('Desktop')
    if (-not $desktop) { return }   # a server's service account may have none
    $link = Join-Path $desktop 'DCS - TGP stream.lnk'
    Save-TgpShortcut $link $here (Find-Dcs)
    Add-FirstRunShortcut $desktop $shortcutNote $here ''
    Write-Host "Desktop shortcut: $link"
    return
}

# ---------------------------------------------------------------- screens
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class ArmaTakScreens {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct DISPLAY_DEVICE {
        public int cb;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string DeviceName;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceString;
        public int StateFlags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceID;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceKey;
    }
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct DEVMODE {
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmDeviceName;
        public short dmSpecVersion, dmDriverVersion, dmSize, dmDriverExtra;
        public int dmFields, dmPositionX, dmPositionY, dmDisplayOrientation, dmDisplayFixedOutput;
        public short dmColor, dmDuplex, dmYResolution, dmTTOption, dmCollate;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmFormName;
        public short dmLogPixels;
        public int dmBitsPerPel, dmPelsWidth, dmPelsHeight, dmDisplayFlags, dmDisplayFrequency;
        public int dmICMMethod, dmICMIntent, dmMediaType, dmDitherType, dmReserved1, dmReserved2, dmPanningWidth, dmPanningHeight;
    }
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern bool EnumDisplayDevices(string dev, int i, ref DISPLAY_DEVICE dd, int flags);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern bool EnumDisplaySettings(string dev, int mode, ref DEVMODE dm);
    // "name x y w h primary virtual" per attached display, in physical pixels.
    public static string[] List() {
        var res = new System.Collections.Generic.List<string>();
        var ad = new DISPLAY_DEVICE(); ad.cb = Marshal.SizeOf(ad);
        for (int i = 0; EnumDisplayDevices(null, i, ref ad, 0); i++, ad.cb = Marshal.SizeOf(ad)) {
            if ((ad.StateFlags & 1) == 0) continue;   // DISPLAY_DEVICE_ATTACHED_TO_DESKTOP
            // Virtual only if every active monitor on it is virtual: a virtual display
            // duplicated with the laptop panel shares the panel's source, which is real.
            bool hasVirt = false, hasReal = false;
            var md = new DISPLAY_DEVICE(); md.cb = Marshal.SizeOf(md);
            for (int j = 0; EnumDisplayDevices(ad.DeviceName, j, ref md, 0); j++, md.cb = Marshal.SizeOf(md)) {
                if ((md.StateFlags & 1) == 0) continue;   // DISPLAY_DEVICE_ACTIVE
                if (md.DeviceID != null && (md.DeviceID.Contains("PSCCDD") || md.DeviceID.Contains("MTT1337"))) hasVirt = true;   // Parsec, open-source VDD
                else hasReal = true;
            }
            bool virt = hasVirt && !hasReal;
            var dm = new DEVMODE(); dm.dmSize = (short)Marshal.SizeOf(dm);
            if (!EnumDisplaySettings(ad.DeviceName, -1, ref dm)) continue;   // ENUM_CURRENT_SETTINGS
            res.Add(string.Format("{0} {1} {2} {3} {4} {5} {6}", ad.DeviceName, dm.dmPositionX, dm.dmPositionY,
                dm.dmPelsWidth, dm.dmPelsHeight, (ad.StateFlags & 4) != 0 ? 1 : 0, virt ? 1 : 0));
        }
        return res.ToArray();
    }
}
'@
function Get-Screens {
    foreach ($l in [ArmaTakScreens]::List()) {
        $p = $l -split ' '
        [pscustomobject]@{ name = $p[0]; x = [int]$p[1]; y = [int]$p[2]; w = [int]$p[3]; h = [int]$p[4]
                           primary = $p[5] -eq '1'; virtual = $p[6] -eq '1' }
    }
}

# ---------------------------------------------------------------- run
Log "---- start (saved games $SavedGames)"
try { Restore-Settings } catch { Log "restore failed: $_" }
if ($Restore) { return }
$running = [bool](Get-Process -Name DCS -ErrorAction SilentlyContinue)
$dcs = Find-Dcs
# Asked before the shortcut is made: the shortcut takes its icon from DCS.exe.
if (-not $dcs -and -not $running -and -not $NoWait) {
    try { $dcs = Request-DcsExe $settingsFile } catch { Log "asking for DCS.exe failed: $_" }
}
if (-not $NoWait) {
    # Never in the way of starting DCS.
    try { Add-FirstRunShortcut ([Environment]::GetFolderPath('Desktop')) $shortcutNote $here $dcs }
    catch { Log "desktop shortcut not made: $_" }
}

if ($running) {
    Say 'DCS is already running. Quit it first, then use this shortcut to start it with the TGP stream screen.' 'Warning' | Out-Null
    return
}
if (-not $dcs -and -not $NoWait) {
    Say 'DCS.exe was not chosen, so nothing was started. Use the shortcut again to choose it.' 'Error' | Out-Null
    return
}
if (-not (Test-Path $optionsFile)) {
    Say "Start DCS once the usual way first ($optionsFile is missing)." 'Error' | Out-Null
    return
}

# Which driver provides the hidden screen: "driver" = auto (default), parsec or vdd.
$driver = if ($settings.driver) { ([string]$settings.driver).ToLower() } else { 'auto' }
if ($driver -notin 'auto', 'parsec', 'vdd') { Log "launcher-settings.json: unknown driver '$driver', using auto"; $driver = 'auto' }
if (-not $NoWait) {
    # Never in the way of starting DCS.
    try { Install-MissingParts $driver $settingsFile }
    catch { Log "check for the driver and ffmpeg failed: $_" }
}

$vdd = Join-Path $here 'bin\armatak_vdd.exe'
if (-not (Test-Path $vdd)) { $vdd = Join-Path $here 'armatak_vdd.exe' }

# The pilot's usual DCS: its window (from the primary monitor's top-left, at
# the resolution in options.lua) and its monitor setup, kept for this run.
$opt = (Read-Text $optionsFile).text
$real = @(Get-Screens | Where-Object { -not $_.virtual })
$primary = $real | Where-Object { $_.primary } | Select-Object -First 1
if (-not $primary) { $primary = [pscustomobject]@{ x = 0; y = 0; w = 1920; h = 1080 } }
$ownW = [int](Get-TableKey $opt 'graphics' 'width'); if ($ownW -le 0) { $ownW = $primary.w }
$ownH = [int](Get-TableKey $opt 'graphics' 'height'); if ($ownH -le 0) { $ownH = $primary.h }
$own = @{ x = $primary.x; y = $primary.y; w = $ownW; h = $ownH }
$baseName = [string](Get-TableKey $opt 'graphics' 'multiMonitorSetup')
$baseName = $baseName.Trim('"')
if (-not $baseName -or $baseName -eq $setupName) { $baseName = if ($baseName -eq $setupName) { $setupName } else { '1camera' } }
Log ('screens: ' + (($real | ForEach-Object { "$($_.name) $($_.x),$($_.y) $($_.w)x$($_.h)$(if ($_.primary) {' primary'})" }) -join '; ') +
     "; DCS window ${ownW}x${ownH}, monitor setup $baseName")
$prefer = if ($settings.position) { [string]$settings.position } else { 'above' }
$spot = Pick-HiddenSpot $real $own $Width $Height $prefer
if ($spot) { Log "hidden screen $($spot.where): $($spot.x),$($spot.y) ${Width}x${Height}" } else { Log 'no free spot next to the DCS window' }

$virtual = $null
if ((Test-Path $vdd) -and $spot) {
    $vddArgs = @('--width', $Width, '--height', $Height, '--x', $spot.x, '--y', $spot.y, '--until-exit', 'DCS.exe')
    if ($driver -ne 'auto') { $vddArgs += '--driver', $driver }
    Start-Process -FilePath $vdd -ArgumentList $vddArgs | Out-Null
    $ready = Start-Process -FilePath $vdd -ArgumentList '--wait-ready', '20' -Wait -PassThru
    if ($ready.ExitCode -eq 0) {
        Start-Sleep -Milliseconds 500
        $virtual = Get-Screens | Where-Object { $_.virtual } | Select-Object -First 1
        if ($virtual -and ($virtual.x -ne $spot.x -or $virtual.y -ne $spot.y)) {
            Log "virtual screen at $($virtual.x),$($virtual.y), not where asked"; $virtual = $null
        }
    }
} elseif (-not (Test-Path $vdd)) { Log "no $vdd" }

if (-not $virtual) {
    if (Test-Path $vdd) { & $vdd --stop 2>$null }
    $a = Say ("The hidden screen for the TGP stream did not come up. Check that a virtual display driver is installed " +
              "(the Parsec Virtual Display Adapter or the open-source Virtual Display Driver). If it was just installed, " +
              "restart Windows. Details: %TEMP%\armatak_vdd.log.`n`nStart DCS anyway, the usual way?") 'Warning' 'YesNo'
    if ($a -eq 'Yes' -and $dcs) { Start-Process -FilePath $dcs -WorkingDirectory (Split-Path $dcs) }
    return
}

# One DCS window over the usual one and the hidden screen.
$winX = [math]::Min($own.x, $virtual.x); $winY = [math]::Min($own.y, $virtual.y)
$totalW = [math]::Max($own.x + $own.w, $virtual.x + $virtual.w) - $winX
$totalH = [math]::Max($own.y + $own.h, $virtual.y + $virtual.h) - $winY
$size = [math]::Min(600, [math]::Min($virtual.w, $virtual.h))
$tgpX = $virtual.x - $winX; $tgpY = $virtual.y - $winY

# The pilot's own monitor setup file (Saved Games, else the DCS install's).
$baseText = $null
$baseFiles = @((Join-Path $SavedGames "Config\MonitorSetup\$baseName.lua"))
if ($dcs) { $baseFiles += (Join-Path (Split-Path (Split-Path $dcs)) "Config\MonitorSetup\$baseName.lua") }
if ($baseName -eq $setupName) { $baseFiles = @((Join-Path $here 'monitor\ArmaTAK-TGP.lua')) }
foreach ($f in $baseFiles) { if (Test-Path $f) { $baseText = (Read-Text $f).text; Log "base monitor setup: $f"; break } }
if (-not $baseText) { Log "monitor setup $baseName not found, using one screen" }

# DCS settings for this run; the old values go to tgp-restore.json first.
#  - options.lua graphics: resolution over the whole window, windowed, the monitor setup
#  - appSettings.lua windowPlacement: DCS keeps its window at this size and
#    place in windowed mode (tested 2026-12-22: it stayed 2560 wide without this)
#  - options.lua miscellaneous.launcher = false: straight into DCS, no DCS
#    Launcher window (only when the key is there)
$plan = @(
    @{ file = 'Config\options.lua'; table = 'graphics'; keys = [ordered]@{ width = [string]$totalW; height = [string]$totalH
        aspect = ([string]([math]::Round($totalW / $totalH, 13))).Replace(',', '.')
        fullScreen = 'false'; multiMonitorSetup = '"' + $setupName + '"' } },
    @{ file = 'Config\appSettings.lua'; table = 'windowPlacement'; keys = [ordered]@{ x = [string]$winX; y = [string]$winY; w = [string]$totalW; h = [string]$totalH } },
    @{ file = 'Config\options.lua'; table = 'miscellaneous'; keys = [ordered]@{ launcher = 'false' }; only_if_present = $true }
)
$changes = @()
$writes = [ordered]@{}   # path -> @{ text; bom }, so two tables of one file both land
foreach ($p in $plan) {
    $path = Join-Path $SavedGames $p.file
    if (-not (Test-Path $path)) { Log "no $($p.file), skipped"; continue }
    if (-not $writes.Contains($path)) { $f0 = Read-Text $path; $writes[$path] = @{ text = $f0.text; bom = $f0.bom } }
    $t = $writes[$path].text
    if (-not (Table-Span $t $p.table)) { Log "$($p.file) has no $($p.table) table, skipped"; continue }
    foreach ($k in $p.keys.Keys) {
        if ($p.only_if_present -and $null -eq (Get-TableKey $t $p.table $k)) { continue }
        $r = Set-TableKey $t $p.table $k $p.keys[$k]
        $t = $r.text
        $changes += [pscustomobject]@{ file = $p.file; table = $p.table; key = $k; old = $(if ($null -eq $r.old) { '<absent>' } else { $r.old }); new = $p.keys[$k] }
    }
    $writes[$path].text = $t
}
# Optional: which GPU Windows gives DCS (Settings > Display > Graphics), for
# hybrid laptops where DCS froze rendering on the iGPU across the virtual screen.
$gpuExe = $null; $gpuOld = $null
if ($Gpu -and $dcs) {
    $gpuExe = $dcs
    $gpuOld = (Get-ItemProperty -Path $gpuKey -Name $gpuExe -ErrorAction SilentlyContinue).$gpuExe
    if ($null -eq $gpuOld) { $gpuOld = '<absent>' }
}
# DCS also writes its monitor list (monitors = { ... }) into appSettings.lua on
# exit, hidden screen included: keep the pilot's own list to put back.
$appSettings = Join-Path $SavedGames 'Config\appSettings.lua'
$appMonitors = $null
if (Test-Path $appSettings) {
    $a0 = (Read-Text $appSettings).text
    $sp = Table-Span $a0 'monitors'
    $appMonitors = if ($sp) { @{ present = $true; body = $a0.Substring($sp.start, $sp.end - $sp.start) } } else { @{ present = $false; body = '' } }
}
$hadMonitor = Test-Path $monitorFile
if ($hadMonitor) { Copy-Item $monitorFile $monitorBackup -Force }
@{ changes = $changes; monitor_backup = $(if ($hadMonitor) { 'copy' } else { 'none' }); appsettings_monitors = $appMonitors
   gpu_exe = $gpuExe; gpu_old = $gpuOld } |
    ConvertTo-Json -Depth 4 | Set-Content -Path $restoreFile -Encoding UTF8
foreach ($path in $writes.Keys) { Write-Text $path $writes[$path].text $writes[$path].bom }
New-Item -ItemType Directory -Force (Split-Path $monitorFile) | Out-Null
Write-Text $monitorFile (New-TgpMonitorSetup $baseName $baseText ($own.x - $winX) ($own.y - $winY) $own.w $own.h $tgpX $tgpY $size $winX $winY) $false
Log "monitor setup: $baseName + TGP ${size}px at $tgpX,$tgpY in a ${totalW}x${totalH} window at $winX,$winY"
if ($gpuExe) {
    if (-not (Test-Path $gpuKey)) { New-Item -Path $gpuKey -Force | Out-Null }
    $pref = if ($Gpu -eq 'high') { 'GpuPreference=2;' } else { 'GpuPreference=1;' }
    Set-ItemProperty -Path $gpuKey -Name $gpuExe -Value $pref
    Log "gpu preference for $gpuExe = $pref (was $gpuOld)"
}
Log ('set: ' + (($changes | ForEach-Object { "$($_.file) $($_.table).$($_.key)=$($_.new) (was $($_.old))" }) -join '; '))

if ($NoWait) { Restore-Settings; & $vdd --stop 2>$null; return }

try {
    Log "starting $dcs"
    Start-Process -FilePath $dcs -WorkingDirectory (Split-Path $dcs) | Out-Null
    # Wait for DCS to come and go (it may restart itself, e.g. after an update).
    $seen = $false; $goneSince = $null; $t0 = Get-Date
    while ($true) {
        Start-Sleep -Seconds 2
        $running = [bool](Get-Process -Name DCS -ErrorAction SilentlyContinue)
        if ($running) { $seen = $true; $goneSince = $null; continue }
        if (-not $seen) { if (((Get-Date) - $t0).TotalMinutes -gt 10) { Log 'DCS never started'; break }; continue }
        if (-not $goneSince) { $goneSince = Get-Date }
        elseif (((Get-Date) - $goneSince).TotalSeconds -ge 10) { Log 'DCS exited'; break }
    }
} finally {
    Restore-Settings
    & $vdd --stop 2>$null
}
