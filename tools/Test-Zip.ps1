<#
Checks a DCS Data Gateway release zip and tries both installers from it, in a fake user folder.
  .\tools\Test-Zip.ps1 -Zip <folder>\ArmaTAK-DCS-gateway-vX.Y.Z.zip -Commit <full sha>
The expected version is the one in the zip's name, and the expected DLL is out\armatak_sadl.dll of
this checkout; -Version and -DllSha256 name others.
Private details are looked for by kind, plus the user name, computer name and git e-mail of
whoever runs this. Text packed inside the PDF cannot be read here: look through it by eye.
-Uninstall is not tried: install.ps1 then looks at the real Start menu and Desktop.
#>
param(
    [Parameter(Mandatory = $true)][string]$Zip,
    [Parameter(Mandatory = $true)][string]$Commit,
    [string]$Version = '',
    [string]$DllSha256 = '',
    [string]$Repo = ''     # default: the repo this script is in
)
$ErrorActionPreference = 'Stop'
if (-not $Repo) { $Repo = Split-Path $PSScriptRoot }
Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
$Zip = (Resolve-Path -LiteralPath $Zip).ProviderPath
if (-not $Version) {
    if ((Split-Path $Zip -Leaf) -notmatch '-v(\d+(\.\d+){1,3})[^\\]*\.zip\z') { throw 'no version in the zip name: give -Version' }
    $Version = $Matches[1]
}
if (-not $DllSha256) {
    $built = Join-Path $Repo 'out\armatak_sadl.dll'
    if (-not (Test-Path -LiteralPath $built)) { throw 'no out\armatak_sadl.dll to compare with: build, or give -DllSha256' }
    $DllSha256 = (Get-FileHash -LiteralPath $built -Algorithm SHA256).Hash
}
$script:bad = 0
function Check($name, [bool]$ok, $detail = '') { if ($ok) { Write-Host "ok    $name" } else { $script:bad++; Write-Host "FAIL  $name  $detail" } }
function Hash($p) { (Get-FileHash -LiteralPath $p).Hash }

Write-Host "== C. contents ($Version)"
$z = [IO.Compression.ZipFile]::OpenRead($Zip)
$names = @($z.Entries | ForEach-Object { $_.FullName })
$z.Entries | ForEach-Object { Write-Host ("{0,9}  {1}" -f $_.Length, $_.FullName) }
$z.Dispose()
$tops = @($names | ForEach-Object { $_.Split('/')[0] } | Select-Object -Unique)
Check "one top folder ($($tops -join ', '))" ($tops.Count -eq 1)
Check 'no backslashes' (-not ($names -match '\\'))
Check 'no tests or __pycache__' (-not ($names -match '(^|/)test_[^/]*\.py$|__pycache__'))
Check 'no DCS-SADL-FIELDS.md' (-not ($names -match 'DCS-SADL-FIELDS'))

$tmp = Join-Path ([IO.Path]::GetTempPath()) ('armatak-ziptest-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory $tmp | Out-Null
Write-Host "temp folder $tmp"
[IO.Compression.ZipFile]::ExtractToDirectory($Zip, $tmp)
$src = Join-Path $tmp $tops[0]
foreach ($f in 'LICENSE', 'Install-Release.ps1', 'launcher\Gateway-Tools.ps1', 'launcher\Gateway-Lib.ps1', 'install.ps1',
               'out\armatak_sadl.dll', 'out\armatak_vdd.exe', 'docs\user-manual.pdf', 'VERSION.txt') {
    Check "has $f" (Test-Path -LiteralPath (Join-Path $src $f) -PathType Leaf)
}
$licence = Join-Path $src 'LICENSE'
if (Test-Path -LiteralPath $licence) { Check 'LICENSE is the GPL' ([IO.File]::ReadAllText($licence) -match 'GNU GENERAL PUBLIC LICENSE') }

# Private details. Text files are read as UTF-8; the others as bytes, both as ASCII and as UTF-16.
$binary = '.dll', '.exe', '.pdf', '.jpg', '.png'
$all = @(Get-ChildItem $src -Recurse -File -Force)
$text = @($all | Where-Object { $_.Extension -notin $binary })
$mine = @($env:USERNAME, $env:COMPUTERNAME, "$(& git -C $Repo config user.email)") |
    Where-Object { $_ -and $_.Length -ge 4 } | ForEach-Object { [regex]::Escape($_) }
$rules = [ordered]@{
    'no clearedhot address but omm.clearedhot.ca' = '(?<![A-Za-z0-9-])(?<![A-Za-z0-9-]\.)(?!omm\.clearedhot\.ca(?![A-Za-z0-9-]|\.[A-Za-z0-9]))(?:[A-Za-z0-9-]+\.)*[A-Za-z0-9-]*clearedhot[A-Za-z0-9-]*(?:\.[A-Za-z0-9-]+)*'
    'no Windows user folder' = '[A-Za-z]:(?:\\|/)+Users(?:\\|/)+(?!(?:you|name|Public|Default)(?![\w.-]))[\w.-]+'
}
if ($mine) { $rules['no user name, computer name or git e-mail of this PC'] = "(?<![A-Za-z0-9])(?:$($mine -join '|'))(?![A-Za-z0-9])" }
# Addresses: only looked for in text, a binary's bytes match by chance.
$textRules = [ordered]@{
    # Ranges (x/nn) and the examples the documents use are fine.
    'no private network address' = '(?<![\d.])(?!(?:192\.168\.1\.(?:10|20|50)|10\.0\.0\.5)(?![\d.]))(?:10\.\d{1,3}|192\.168|172\.(?:1[6-9]|2\d|3[01])|100\.(?:6[4-9]|[7-9]\d|1[01]\d|12[0-7]))\.\d{1,3}\.\d{1,3}(?![\d.]|/\d)'
    'no tailnet name' = '[A-Za-z0-9-]+\.ts\.net'
    'no e-mail address but example ones' = '[A-Za-z0-9._%+-]+@(?!example\.(?:com|org|net)(?![A-Za-z0-9.-]))[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}'
}
$latin = [Text.Encoding]::GetEncoding(28591)
foreach ($name in @($rules.Keys) + @($textRules.Keys)) {
    $rx = New-Object Text.RegularExpressions.Regex (@($rules[$name], $textRules[$name]) -ne $null)[0], 'IgnoreCase'
    $found = @()
    foreach ($f in $all) {
        $isText = $f.Extension -notin $binary
        if (-not $isText -and -not $rules.Contains($name)) { continue }
        $bytes = [IO.File]::ReadAllBytes($f.FullName)
        $views = if ($isText) { @([Text.Encoding]::UTF8.GetString($bytes)) } else { @($latin.GetString($bytes), [Text.Encoding]::Unicode.GetString($bytes)) }
        foreach ($v in $views) { foreach ($m in $rx.Matches($v)) { $found += "$($f.FullName.Substring($src.Length + 1)): $($m.Value)" } }
    }
    Check $name ($found.Count -eq 0) (($found | Select-Object -Unique -First 10) -join '; ')
}

Check 'VERSION.txt' ([IO.File]::ReadAllText((Join-Path $src 'VERSION.txt')) -ceq "gateway $Commit`n")
$dllPath = Join-Path $src 'out\armatak_sadl.dll'
Check 'the DLL is the tested build' ((Hash $dllPath) -eq $DllSha256) "$(Hash $dllPath) is not $DllSha256"
$said = @([regex]::Matches($latin.GetString([IO.File]::ReadAllBytes($dllPath)), 'armatak_sadl (\d+(\.\d+)+)') | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)
Check "the DLL says $Version" (($said -join ',') -eq $Version) ($said -join ',')
Check "the hub says $Version" ([IO.File]::ReadAllText((Join-Path $src 'hub\sadl_hub.py')) -match "(?m)^VERSION = `"$([regex]::Escape($Version))`"")
$b = [IO.File]::ReadAllBytes((Join-Path $src 'docs\tgp-video.md'))
Check 'tgp-video.md: no BOM, LF, placeholder host' ($b[0] -ne 0xEF -and $b -notcontains 13 -and [Text.Encoding]::UTF8.GetString($b).Contains('video.example.com'))
$c = [IO.File]::ReadAllText((Join-Path $src 'launcher\Start-DCS-TGP.cmd'))
Check 'Start-DCS-TGP.cmd is CRLF' ($c -match "`r`n" -and $c -notmatch "(?<!`r)`n")
Write-Host '-- possible secrets, to read by eye'
$text | Where-Object { $_.Name -notmatch '_data\.lua$' -and $_.Name -ne 'LICENSE' } |
    Select-String -Pattern 'eyJ[\w-]{10,}|etl\.[\w.-]{8,}|gh[pousr]_\w{20,}|BEGIN [A-Z ]*PRIVATE KEY|[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}|(token|password|passwd|publish_pass|read_pass|secret|passphrase)["'']?\s*[=:]\s*["''][^"'']{4,}|[A-Za-z0-9+/_-]{40,}' |
    ForEach-Object { $l = $_.Line.Trim(); Write-Host ("  {0}:{1}: {2}" -f $_.Path.Substring($src.Length + 1), $_.LineNumber, $l.Substring(0, [Math]::Min(170, $l.Length))) }
$inst = [IO.File]::ReadAllText((Join-Path $src 'install.ps1'))
$need = @([regex]::Matches($inst, "Join-Path \`$here '([^']+)'") | ForEach-Object { $_.Groups[1].Value }) +
        @([regex]::Matches($inst, "'(armatak_\w+\.lua)'") | ForEach-Object { 'lua\' + $_.Groups[1].Value }) | Select-Object -Unique
$missing = @($need | Where-Object { -not (Test-Path -LiteralPath (Join-Path $src $_)) })
Check "all $($need.Count) files install.ps1 copies are there" ($missing.Count -eq 0) ($missing -join ', ')

# A child PowerShell with a fake user folder and no keyboard, so nothing can ask to install ffmpeg.
$user = Join-Path $tmp 'user'
$dcs = Join-Path $user 'Saved Games\DCS'
$srv = Join-Path $user 'Saved Games\DCS.release_server'
New-Item -ItemType Directory $dcs, $srv | Out-Null
function Run([string]$file, [string]$arguments) {
    $si = New-Object Diagnostics.ProcessStartInfo 'powershell.exe', "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$file`" $arguments"
    $si.UseShellExecute = $false; $si.CreateNoWindow = $true
    $si.RedirectStandardInput = $true; $si.RedirectStandardOutput = $true; $si.RedirectStandardError = $true
    $si.EnvironmentVariables['USERPROFILE'] = $user
    $si.WorkingDirectory = $src
    $p = [Diagnostics.Process]::Start($si)
    $p.StandardInput.Close()
    $err = $p.StandardError.ReadToEndAsync(); $out = $p.StandardOutput.ReadToEnd(); $p.WaitForExit()
    $all = ($out + $err.Result).Trim()
    Write-Host ($all -replace '(?m)^', '   | ')
    [pscustomobject]@{ code = $p.ExitCode; text = $all }
}
function List($root) { Get-ChildItem $root -Recurse -File | ForEach-Object { Write-Host ("{0,9}  {1}" -f $_.Length, $_.FullName.Substring($root.Length + 1)) } }
# Every installed .lua/.ps1/... must be byte for byte one of the zip's files.
function Compare-Installed($root, [string[]]$except) {
    $known = @{}; Get-ChildItem $src -Recurse -File | ForEach-Object { $known[(Hash $_.FullName)] = 1 }
    $odd = @(Get-ChildItem $root -Recurse -File | Where-Object { $_.Name -notin $except -and -not $known.ContainsKey((Hash $_.FullName)) } | ForEach-Object Name)
    Check "installed files match the zip's (apart from $($except -join ', '))" ($odd.Count -eq 0) ($odd -join ', ')
}

Write-Host '== D1. install.ps1'
$install = "-SavedGames `"$dcs`" -NoShortcut -NoDriver"
$r = Run (Join-Path $src 'install.ps1') $install
Check 'install exits 0' ($r.code -eq 0)
List $dcs
Compare-Installed $dcs @('launcher-settings.json', 'ArmaTAK-TGP-shortcut.txt')
$mod = Join-Path $dcs 'Mods\tech\ArmaTAK-SADL'
foreach ($p in @{ 'Install-Release.ps1' = 'Install-Release.ps1'; 'Gateway-Tools.ps1' = 'launcher\Gateway-Tools.ps1'; 'Gateway-Lib.ps1' = 'launcher\Gateway-Lib.ps1'
                  'bin\armatak_sadl.dll' = 'out\armatak_sadl.dll'; 'bin\armatak_vdd.exe' = 'out\armatak_vdd.exe'
                  'docs\user-manual.md' = 'docs\user-manual.md'; 'docs\user-manual.pdf' = 'docs\user-manual.pdf' }.GetEnumerator()) {
    $f = Join-Path $mod $p.Key
    Check "installed $($p.Key)" ((Test-Path -LiteralPath $f) -and (Hash $f) -eq (Hash (Join-Path $src $p.Value)))
}
$cfg = Join-Path $dcs 'Config\ArmaTAK-SADL.lua'
Check 'config is there' (Test-Path -LiteralPath $cfg)
Add-Content -LiteralPath $cfg '-- edited by the test'
$h = Hash $cfg
$r = Run (Join-Path $src 'install.ps1') $install
Check 'second install exits 0' ($r.code -eq 0)
Check 'edited config kept' ((Hash $cfg) -eq $h)
Write-Host 'skip  -Uninstall (see the top of this script)'

Write-Host '== D2. install.ps1 -ServerOnly'
$r = Run (Join-Path $src 'install.ps1') '-ServerOnly -HubUrl wss://hub.example:17300/sadl -HubPin TESTPIN -HubToken a-test-token-0123456789'
Check 'server install exits 0' ($r.code -eq 0)
List $srv
Compare-Installed $srv @('ArmaTAK-SADL-hub.lua')
$sd = Join-Path $srv 'Mods\tech\ArmaTAK-SADL\bin\armatak_sadl.dll'
Check 'the real DLL' ((Test-Path -LiteralPath $sd) -and (Hash $sd) -eq (Hash $dllPath) -and (Get-Item $sd).Length -gt 100000)
$sc = [IO.File]::ReadAllText((Join-Path $srv 'Config\ArmaTAK-SADL-hub.lua'))
Write-Host ($sc.TrimEnd() -replace '(?m)^', '   | ')
Check 'server config filled in' ($sc.Contains("url = 'wss://hub.example:17300/sadl'") -and $sc.Contains("pin = 'TESTPIN'") -and $sc.Contains("admin_token = 'a-test-token-0123456789'"))

Write-Host '== D3. Install-Release.ps1 -CheckOnly, unsigned zip'
Check 'the zip has no signature beside it' (-not (Test-Path -LiteralPath "$Zip.sig.json"))
$r = Run (Join-Path $src 'Install-Release.ps1') "`"$Zip`" -CheckOnly"
Check 'refused: signature missing' ($r.code -ne 0 -and ($r.text -replace '\s+', ' ') -match 'NOT INSTALLED: the signature file is missing')

Remove-Item -LiteralPath $tmp -Recurse -Force
Write-Host "== $script:bad failed"
if ($script:bad) { exit 1 }
