<#
Checks that a DCS Video Downlink zip is the one that was signed. Installs nothing.
  powershell -ExecutionPolicy Bypass -File .\Check-Download.ps1 DCS-Video-Downlink-v1.1.0.zip

The signature is <zip name>.sig.json from the same release page, beside the zip.
It covers the product name, version, size and SHA-256 of the zip.

Take this script from the release page or the repository, not from inside the
zip you are checking: whoever changes a zip can change the script in it too.
The copy in the zip is for checking the next version.

Release key C7AB-773F-E7A8-0F9B, spare 35D7-B0B3-2C3A-C61C.
#>
param(
    [Parameter(Mandatory = $true, Position = 0)][string]$Zip,
    [string]$Signature = ''
)
$ErrorActionPreference = 'Stop'

$Product = 'dcs-video-downlink'
# Public halves of the update key and its spare, the same as in Install-Release.ps1.
$PublicKeys = @(
    'ttkJgQi09weZ03yrPZh8VZET/WJylIN5/cg+b8tIncR5YRsfIbkUMGztZsaT6KuKbuOwu9q9h8PPPa4fYMmZotGlZKEIklBKI3OzjI3p3zag5K+jfj6RLp3ifZ2kbR0hb85xMwlODRU99f+YtZ0Y+sNlx8uEj5AzdlGtud8GJuC73aoSwHYhPcV+TOzL4aT4BNWQtzOF1EwGUHXq5lDVin0w6j4iCks+lNuwOEj7hN1W5WYZA4nvAWJC/lxHsXlSK0sRQYyNCI+XxsaOC+7N0/zim0CBanPBXidwzLCCrfGzgtRlDLhQhvXinMHvcHCmrHRlQ/qKgJ8gutd6bhUXQ3qJFLXaS43mBOO/vECCWu7zueOkwAM8/O5Ab0nNHg7F5hJivcxaTrzqBJ8f/vHa/oXeWAnLkq4hFFjLDXzDspZgEwVV0qQz5cAnDblu1X+LUFb3awTNN+Js7fnc77EVqy90wM+qQcYl0sy6EzTH48AohYN+KS1uTsw6apCitPxt'   # release key, C7AB-773F-E7A8-0F9B
    'mugDQh7f71PDqAWxSUIMU4p3F0ZBQxipiXNsEtxn0sUXpHMa9HtxoTombF9VFiRJ3+L5Ze+9TXQdc05nvE2hrtMYsIs1Zn1oZ9+N8eIBbtZtMlEbQhuTyhKPtFlIKu6rzvxKE7vQ4nQEJnCBX3WFDsIx9/8NkeUp63Z/sRHoOlqrNYlkuNLBC5IiCYe7v2vracGa7S0tvNQY7eaI91cD5An0QnRdFowazGjQ2HgnrwKWPF5D7iVfyts+FNH+x3bcpfYP+EnYLGTmKczFXOL5RA021zYh5mI0P8fh5k73ic6++YZ3t6PVW97CKscxbpZrBbP5wSexxknLYdNgNTJJ/238gZFCUoQS1dOca6U4tTsU1F9nwVliyhfpuETGHb3TwzVtVYtGWQenThv5ZKiJKPjZMYzOonlAnuHM7ub+wRLKYU3YkKk0LmD/8lh8kmYJFGab11KwsHbwcmPtaRqeog3hQpRbgs09IJiRrCToPpjkd4TlJckiXxPI4m1qJAnt'   # spare key, 35D7-B0B3-2C3A-C61C
)

# RSA-3072 with SHA-256, PKCS#1 v1.5.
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

function Confirm-Download([string]$zip, [string]$sigFile, [string[]]$publicKeys) {
    if (-not (Test-Path -LiteralPath $zip -PathType Leaf)) { throw "no such file: $zip" }
    if (-not (Test-Path -LiteralPath $sigFile)) { throw "the signature file is missing: $sigFile" }
    try { $s = Get-Content -LiteralPath $sigFile -Raw | ConvertFrom-Json } catch { throw 'the signature file cannot be read' }
    if ("$($s.product)" -cne $Product) { throw "the signature is for '$($s.product)', not DCS Video Downlink" }
    if ("$($s.version)" -notmatch '\A[0-9]+(\.[0-9]+){1,3}\z' -or "$($s.size)" -notmatch '\A[0-9]{1,12}\z' -or
        "$($s.sha256)" -cnotmatch '\A[0-9a-f]{64}\z') { throw 'the signature file has no usable version, size or SHA-256' }
    $text = "product=$Product`nversion=$($s.version)`nsize=$($s.size)`nsha256=$($s.sha256)`n"
    if (-not ($publicKeys | Where-Object { Test-Signature $text "$($s.signature)" $_ })) { throw 'the signature was not made with the release key' }
    $sha = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant()
    if ("$($s.size)" -ne "$((Get-Item -LiteralPath $zip).Length)" -or "$($s.sha256)" -cne $sha) {
        throw 'the zip is not the file that was signed (damaged, changed, or another build)'
    }
    "$($s.version)"
}

try {
    $path = (Resolve-Path -LiteralPath $Zip).ProviderPath
    $sig = if ($Signature) { (Resolve-Path -LiteralPath $Signature).ProviderPath } else { "$path.sig.json" }
    $version = Confirm-Download $path $sig $PublicKeys
    Write-Host "GENUINE: DCS Video Downlink $version, as signed."
} catch {
    Write-Host "NOT VERIFIED: $($_.Exception.Message)"
    Write-Host 'Do not install it.'
    exit 1
}
