# After a release: downloads what installed gateways will see (latest.json, then its zip)
# from the public repository and checks both with the keys in this repo. Installs nothing.
#   powershell -ExecutionPolicy Bypass -File tools\Check-Published.ps1
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$root = Split-Path $PSScriptRoot
. (Join-Path $root 'launcher\Gateway-Lib.ps1')
$checker = Join-Path $root 'Install-Release.ps1'
$tmp = New-TempFolder
try {
    $json = Join-Path $tmp 'latest.json'
    Get-WebFile "https://raw.githubusercontent.com/$PublicRepo/main/latest.json" $json 64KB
    $a = Read-Announcement $json $checker
    if (-not $a.Signed) { throw "latest.json ($($a.Version)) is not signed with the release key" }
    $url = Get-ReleaseUrl $PublicRepo $a.Version
    $zip = Join-Path $tmp 'release.zip'
    Get-WebFile $url $zip $MaxZipBytes
    & $checker $zip -Signature $json -CheckOnly
    Write-Host "PASS  $url"
}
finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
