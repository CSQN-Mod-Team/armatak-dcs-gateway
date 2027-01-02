<#
Packages the DCS Data Gateway release zip from a commit and its build.
  .\tools\Make-Zip.ps1 -Commit <sha> -Version <x.y.z> -OutDir <new folder outside the repo>
Run build.cmd at that commit first. Does not sign, publish or install.
The zip keeps the name ArmaTAK-DCS-gateway-vX.Y.Z.zip: installed gateways build
the download address from it.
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
$utf8 = New-Object Text.UTF8Encoding $false, $true     # no BOM; throws on bytes that are not UTF-8

function Invoke-Git {
    $r = & git -C $Repo @args
    if ($LASTEXITCODE) { throw "git $args failed" }
    $r
}

if ($Version -notmatch '\A\d+(\.\d+){1,3}\z') { throw "not a version: $Version" }
$sha = "$(Invoke-Git rev-parse --verify "$Commit^{commit}")".Trim()
if ($sha -notmatch '\A[0-9a-f]{40}\z') { throw "no full commit id for $Commit" }

# The build in out\ must belong to this commit.
if ("$(Invoke-Git rev-parse HEAD)".Trim() -ne $sha) { throw "$Repo is not at $sha, so its build is not this release's" }
if (Invoke-Git status --porcelain) { throw "$Repo has uncommitted changes" }
$dll = Join-Path $Repo 'out\armatak_sadl.dll'
$vdd = Join-Path $Repo 'out\armatak_vdd.exe'
foreach ($f in $dll, $vdd) { if (-not (Test-Path -LiteralPath $f)) { throw "missing, run build.cmd first: $f" } }
$text = [Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($dll))
$built = @([regex]::Matches($text, 'armatak_sadl (\d+(\.\d+)+)') | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)
if (($built -join ',') -ne $Version) { throw "the DLL says '$($built -join ',')', not $Version" }
$newest = Invoke-Git ls-files src tests/lua_host.cpp tools/armatak_vdd.cpp build.cmd |
    ForEach-Object { Get-Item -LiteralPath (Join-Path $Repo $_) } | Sort-Object LastWriteTimeUtc | Select-Object -Last 1
foreach ($f in $dll, $vdd) {
    if ((Get-Item -LiteralPath $f).LastWriteTimeUtc -lt $newest.LastWriteTimeUtc) { throw "$f is older than $($newest.Name): run build.cmd again" }
}

New-Item -ItemType Directory -Force $OutDir | Out-Null
$OutDir = (Resolve-Path -LiteralPath $OutDir).ProviderPath.TrimEnd('\')
$name = "ArmaTAK-DCS-gateway-v$Version"
$stage = Join-Path $OutDir $name
$zip = Join-Path $OutDir "$name.zip"
foreach ($p in $stage, $zip) { if (Test-Path -LiteralPath $p) { throw "already there, use a new -OutDir: $p" } }

# The commit's files with the line endings git stores (LF), whatever core.autocrlf says here.
$tmp = Join-Path $OutDir ("archive-" + [guid]::NewGuid().ToString('N') + '.zip')
try {
    Invoke-Git -c core.autocrlf=false -c core.eol=lf archive --format=zip "--prefix=$name/" -o $tmp $sha `
        README.md CHANGELOG.md LICENSE THIRD-PARTY.md install.ps1 Install-Release.ps1 lua launcher monitor hub docs
    [IO.Compression.ZipFile]::ExtractToDirectory($tmp, $OutDir)
} finally { if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp } }

New-Item -ItemType Directory (Join-Path $stage 'out') | Out-Null
Copy-Item -LiteralPath $dll, $vdd (Join-Path $stage 'out')
[IO.File]::WriteAllText((Join-Path $stage 'VERSION.txt'), "gateway $sha`n", $utf8)

# Not for users
Get-ChildItem (Join-Path $stage 'hub') -Filter 'test_*.py' -File | Remove-Item
Get-ChildItem $stage -Recurse -Directory -Filter '__pycache__' | Remove-Item -Recurse
$fields = Join-Path $stage 'docs\DCS-SADL-FIELDS.md'
if (Test-Path -LiteralPath $fields) { Remove-Item -LiteralPath $fields }

# cmd.exe needs CRLF
$cmd = Join-Path $stage 'launcher\Start-DCS-TGP.cmd'
$t = $utf8.GetString([IO.File]::ReadAllBytes($cmd))
[IO.File]::WriteAllText($cmd, ($t -replace "`r?`n", "`r`n"), $utf8)

# What CONTRIBUTING "Releases" says the zip must hold.
foreach ($f in 'LICENSE', 'Install-Release.ps1', 'launcher\Gateway-Tools.ps1', 'launcher\Gateway-Lib.ps1') {
    if (-not (Test-Path -LiteralPath (Join-Path $stage $f) -PathType Leaf)) { throw "the release is missing $f" }
}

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

$i = Get-Item -LiteralPath $zip
Write-Host "DCS Data Gateway $Version"
Write-Host "commit  $sha"
Write-Host "zip     $($i.FullName)"
Write-Host "size    $($i.Length)"
Write-Host "sha256  $((Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant())"
Write-Host "dll     $((Get-FileHash -LiteralPath $dll -Algorithm SHA256).Hash.ToLowerInvariant())"
