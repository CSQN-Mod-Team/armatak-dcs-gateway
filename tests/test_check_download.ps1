# Tests video\Check-Download.ps1 with throwaway keys, and that its release keys
# are the ones in Install-Release.ps1. Installs nothing, needs no network.
#   powershell -ExecutionPolicy Bypass -File tests\test_check_download.ps1
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
$script:passed = 0; $script:failed = 0
function Check([string]$name, [bool]$ok, $detail = '') {
    if ($ok) { $script:passed++ } else { $script:failed++; Write-Host "FAIL $name $detail" }
}
$check = [IO.File]::ReadAllText((Join-Path $root 'video\Check-Download.ps1'))
$install = [IO.File]::ReadAllText((Join-Path $root 'Install-Release.ps1'))
$keyBlock = '(?s)\$PublicKeys = @\(.*?\r?\n\)'
Check 'the same release keys as Install-Release.ps1' (
    ([regex]::Match($check, $keyBlock).Value -replace "`r") -ceq ([regex]::Match($install, $keyBlock).Value -replace "`r"))

$tmp = Join-Path ([IO.Path]::GetTempPath()) ('armatak-checktest-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory $tmp | Out-Null
try {
    $rsa = New-Object System.Security.Cryptography.RSACryptoServiceProvider 3072
    $rsa.PersistKeyInCsp = $false
    $pub = [Convert]::ToBase64String($rsa.ExportParameters($false).Modulus)
    $script = Join-Path $tmp 'Check-Download.ps1'
    [IO.File]::WriteAllText($script, [regex]::Replace($check, $keyBlock, "`$PublicKeys = @('$pub')"))
    $zip = Join-Path $tmp 'DCS-Video-Downlink-v9.9.9.zip'
    [IO.File]::WriteAllText($zip, 'not really a zip')
    function Sign([string]$product) {
        $size = (Get-Item -LiteralPath $zip).Length
        $sha = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant()
        $sig = $rsa.SignData([Text.Encoding]::UTF8.GetBytes("product=$product`nversion=9.9.9`nsize=$size`nsha256=$sha`n"),
            [System.Security.Cryptography.HashAlgorithmName]::SHA256, [System.Security.Cryptography.RSASignaturePadding]::Pkcs1)
        @{ product = $product; version = '9.9.9'; size = $size; sha256 = $sha; signature = [Convert]::ToBase64String($sig) } |
            ConvertTo-Json | Set-Content -LiteralPath "$zip.sig.json"
    }
    function Run {
        $out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $script $zip | Out-String
        @{ code = $LASTEXITCODE; text = $out }
    }
    Sign 'dcs-video-downlink'
    $r = Run
    Check 'a signed zip is genuine' ($r.code -eq 0 -and $r.text -match 'GENUINE: DCS Video Downlink 9\.9\.9') $r.text
    Add-Content -LiteralPath $zip 'x'
    $r = Run
    Check 'a changed zip is not' ($r.code -eq 1 -and $r.text -match 'NOT VERIFIED: the zip is not the file') $r.text
    Sign 'armatak-dcs-gateway'
    $r = Run
    Check 'another product is not' ($r.code -eq 1 -and $r.text -match 'NOT VERIFIED: the signature is for') $r.text
    Sign 'dcs-video-downlink'
    $other = New-Object System.Security.Cryptography.RSACryptoServiceProvider 3072
    $other.PersistKeyInCsp = $false
    $s = Get-Content -LiteralPath "$zip.sig.json" -Raw | ConvertFrom-Json
    $s.signature = [Convert]::ToBase64String($other.SignData([Text.Encoding]::UTF8.GetBytes('x'),
        [System.Security.Cryptography.HashAlgorithmName]::SHA256, [System.Security.Cryptography.RSASignaturePadding]::Pkcs1))
    $s | ConvertTo-Json | Set-Content -LiteralPath "$zip.sig.json"
    $r = Run
    Check 'another key is not' ($r.code -eq 1 -and $r.text -match 'not made with the release key') $r.text
    Remove-Item -LiteralPath "$zip.sig.json"
    $r = Run
    Check 'no signature is not' ($r.code -eq 1 -and $r.text -match 'signature file is missing') $r.text
} finally { Remove-Item -LiteralPath $tmp -Recurse -Force }
Write-Host "check download: $script:passed passed, $script:failed failed"
if ($script:failed) { exit 1 }
