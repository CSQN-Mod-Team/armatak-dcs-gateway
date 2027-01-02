<#
Packages DCS Video Downlink, the video-only edition, from a commit and its build.
  .\tools\Make-VideoZip.ps1 -Commit <sha> -Version <x.y.z> -OutDir <new folder outside the repo>
Run build.cmd at that commit first. Does not sign, publish or install.
Only the files the edition needs go in: no composer, datalink, hub or updater.
#>
param(
    [Parameter(Mandatory = $true)][string]$Commit,
    [Parameter(Mandatory = $true)][string]$Version,
    [Parameter(Mandatory = $true)][string]$OutDir,
    [string]$Repo = ''     # default: the repo this script is in
)
$ErrorActionPreference = 'Stop'
if (-not $Repo) { $Repo = Split-Path $PSScriptRoot }
$Repo = (Resolve-Path -LiteralPath $Repo).ProviderPath
Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
$utf8 = New-Object Text.UTF8Encoding $false, $true

function Invoke-Git {
    $r = & git -C $Repo @args
    if ($LASTEXITCODE) { throw "git $args failed" }
    $r
}

if ($Version -notmatch '\A\d+(\.\d+){1,3}\z') { throw "not a version: $Version" }
$sha = "$(Invoke-Git rev-parse --verify "$Commit^{commit}")".Trim()
if ("$(Invoke-Git rev-parse HEAD)".Trim() -ne $sha) { throw "$Repo is not at $sha, so its build is not this release's" }
if (Invoke-Git status --porcelain) { throw "$Repo has uncommitted changes" }
$dll = Join-Path $Repo 'out\video\armatak_sadl.dll'
$vdd = Join-Path $Repo 'out\armatak_vdd.exe'
foreach ($f in $dll, $vdd) { if (-not (Test-Path -LiteralPath $f)) { throw "missing, run build.cmd first: $f" } }

# The DLL must be this version of the video build, with none of the code that writes to the jet.
$text = [Text.Encoding]::GetEncoding(28591).GetString([IO.File]::ReadAllBytes($dll))
if (-not $text.Contains("video_downlink $Version")) { throw "the DLL does not say 'video_downlink $Version'" }
foreach ($s in 'parseIncomingMsg', 'processWilcoCantco', 'send_msg', 'find_sadl', 'l16_inject', 'idm_inject', 'ws_open') {
    if ($text.Contains($s)) { throw "the video DLL holds '$s': it is not the video-only build" }
}
$newest = Invoke-Git ls-files src tools/armatak_vdd.cpp build.cmd |
    ForEach-Object { Get-Item -LiteralPath (Join-Path $Repo $_) } | Sort-Object LastWriteTimeUtc | Select-Object -Last 1
foreach ($f in $dll, $vdd) {
    if ((Get-Item -LiteralPath $f).LastWriteTimeUtc -lt $newest.LastWriteTimeUtc) { throw "$f is older than $($newest.Name): run build.cmd again" }
}

New-Item -ItemType Directory -Force $OutDir | Out-Null
$OutDir = (Resolve-Path -LiteralPath $OutDir).ProviderPath.TrimEnd('\')
$name = "DCS-Video-Downlink-v$Version"
$stage = Join-Path $OutDir $name
$zip = Join-Path $OutDir "$name.zip"
foreach ($p in $stage, $zip) { if (Test-Path -LiteralPath $p) { throw "already there, use a new -OutDir: $p" } }

$files = @('LICENSE', 'install.ps1', 'launcher/Start-DCS-TGP.cmd', 'launcher/Start-DCS-TGP.ps1', 'monitor/ArmaTAK-TGP.lua',
           'lua/armatak_video_hook.lua', 'lua/ArmaTAK-SADL.example.lua', 'lua/ArmaTAK-TAK-server.example.lua', 'video/README.md', 'video/Check-Download.ps1') +
         @('sadl_format', 'dl_ui', 'cot_out', 'spi', 'tgp_video', 'tgp_lease', 'klv', 'geoid', 'geoid_data', 'tak_server' |
           ForEach-Object { "lua/armatak_$_.lua" })
$tmp = Join-Path $OutDir ("archive-" + [guid]::NewGuid().ToString('N') + '.zip')
try {
    Invoke-Git -c core.autocrlf=false -c core.eol=lf archive --format=zip "--prefix=$name/" -o $tmp $sha @files
    [IO.Compression.ZipFile]::ExtractToDirectory($tmp, $OutDir)
} finally { if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp } }

Move-Item -LiteralPath (Join-Path $stage 'video\README.md') (Join-Path $stage 'README.md')
Move-Item -LiteralPath (Join-Path $stage 'video\Check-Download.ps1') (Join-Path $stage 'Check-Download.ps1')
Remove-Item -LiteralPath (Join-Path $stage 'video')
New-Item -ItemType Directory (Join-Path $stage 'out') | Out-Null
Copy-Item -LiteralPath $dll, $vdd (Join-Path $stage 'out')
[IO.File]::WriteAllText((Join-Path $stage 'VERSION.txt'), "video-downlink $sha`n", $utf8)
[IO.File]::WriteAllText((Join-Path $stage 'VIDEO-ONLY.txt'), "DCS Video Downlink $Version, the video-only edition. install.ps1 reads this file's name.`n", $utf8)

$cmd = Join-Path $stage 'launcher\Start-DCS-TGP.cmd'
$t = $utf8.GetString([IO.File]::ReadAllBytes($cmd))
[IO.File]::WriteAllText($cmd, ($t -replace "`r?`n", "`r`n"), $utf8)

$fs = [IO.File]::Open($zip, 'CreateNew')
try {
    $za = New-Object IO.Compression.ZipArchive $fs, ([IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($f in Get-ChildItem $stage -Recurse -File -Force | Sort-Object FullName) {
            $entry = $f.FullName.Substring($OutDir.Length).TrimStart('\', '/').Replace('\', '/')
            [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($za, $f.FullName, $entry, [IO.Compression.CompressionLevel]::Optimal) | Out-Null
        }
    } finally { $za.Dispose() }
} finally { $fs.Dispose() }

Write-Host "DCS Video Downlink $Version"
Write-Host "commit  $sha"
Write-Host "zip     $zip"
Write-Host "size    $((Get-Item -LiteralPath $zip).Length)"
Write-Host "sha256  $((Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant())"
Write-Host "dll     $((Get-FileHash -LiteralPath $dll -Algorithm SHA256).Hash.ToLowerInvariant())"
