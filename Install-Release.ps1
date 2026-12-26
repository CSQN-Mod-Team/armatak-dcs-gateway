<#
Checks that a gateway release zip is genuine, then installs it.
  .\Install-Release.ps1 "$env:USERPROFILE\Downloads\ArmaTAK-DCS-gateway-v0.9.0.zip"
  .\Install-Release.ps1 <zip> -CheckOnly                        # check, install nothing
  .\Install-Release.ps1 <zip> -AllowOlder                       # go back to an older release
  .\Install-Release.ps1 latest.json -VersionFile               # check an announced version, return it
  .\Install-Release.ps1 <zip> -DcsExe "E:\DCS World\bin-mt\DCS.exe"   # other options go to install.ps1

The signature is <zip name>.sig.json, beside the zip. It covers the product name,
version, size and SHA-256 of the zip, and is made with the key that also signs
TABTAK's updates.

Use the copy you already have (install.ps1 puts one in
Saved Games\DCS\Mods\tech\ArmaTAK-SADL), not one that came with the zip you are
checking: whoever changes a zip can change the script in it too.
#>
param(
    [Parameter(Mandatory = $true, Position = 0)][string]$Zip,
    [string]$Signature = '',
    [string]$SavedGames = '',
    [string]$DcsExe = '',
    [switch]$NoShortcut,
    [switch]$AllowOlder,
    [switch]$CheckOnly,
    [switch]$VersionFile
)
$ErrorActionPreference = 'Stop'

$Product = 'armatak-dcs-gateway'
# Public halves of the update key and its spare: the RSA-3072 modulus, base64 (exponent 65537).
# A release signed with either is accepted. With no key here, every release is refused.
$PublicKeys = @(
    'ttkJgQi09weZ03yrPZh8VZET/WJylIN5/cg+b8tIncR5YRsfIbkUMGztZsaT6KuKbuOwu9q9h8PPPa4fYMmZotGlZKEIklBKI3OzjI3p3zag5K+jfj6RLp3ifZ2kbR0hb85xMwlODRU99f+YtZ0Y+sNlx8uEj5AzdlGtud8GJuC73aoSwHYhPcV+TOzL4aT4BNWQtzOF1EwGUHXq5lDVin0w6j4iCks+lNuwOEj7hN1W5WYZA4nvAWJC/lxHsXlSK0sRQYyNCI+XxsaOC+7N0/zim0CBanPBXidwzLCCrfGzgtRlDLhQhvXinMHvcHCmrHRlQ/qKgJ8gutd6bhUXQ3qJFLXaS43mBOO/vECCWu7zueOkwAM8/O5Ab0nNHg7F5hJivcxaTrzqBJ8f/vHa/oXeWAnLkq4hFFjLDXzDspZgEwVV0qQz5cAnDblu1X+LUFb3awTNN+Js7fnc77EVqy90wM+qQcYl0sy6EzTH48AohYN+KS1uTsw6apCitPxt'   # release key, C7AB-773F-E7A8-0F9B
    'mugDQh7f71PDqAWxSUIMU4p3F0ZBQxipiXNsEtxn0sUXpHMa9HtxoTombF9VFiRJ3+L5Ze+9TXQdc05nvE2hrtMYsIs1Zn1oZ9+N8eIBbtZtMlEbQhuTyhKPtFlIKu6rzvxKE7vQ4nQEJnCBX3WFDsIx9/8NkeUp63Z/sRHoOlqrNYlkuNLBC5IiCYe7v2vracGa7S0tvNQY7eaI91cD5An0QnRdFowazGjQ2HgnrwKWPF5D7iVfyts+FNH+x3bcpfYP+EnYLGTmKczFXOL5RA021zYh5mI0P8fh5k73ic6++YZ3t6PVW97CKscxbpZrBbP5wSexxknLYdNgNTJJ/238gZFCUoQS1dOca6U4tTsU1F9nwVliyhfpuETGHb3TwzVtVYtGWQenThv5ZKiJKPjZMYzOonlAnuHM7ub+wRLKYU3YkKk0LmD/8lh8kmYJFGab11KwsHbwcmPtaRqeog3hQpRbgs09IJiRrCToPpjkd4TlJckiXxPI4m1qJAnt'   # spare key, 35D7-B0B3-2C3A-C61C
)

# The text that is signed. Must match TABTAK-Sign.exe byte for byte.
function Get-SignedText([string]$product, [string]$version, [long]$size, [string]$sha256) {
    "product=$product`nversion=$version`nsize=$size`nsha256=$sha256`n"
}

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

# Reads a signature file (or latest.json, which is the newest release's signature file) and
# throws unless one of the keys signed exactly the version, size and SHA-256 in it.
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

# Returns the signed version, or throws with the reason.
function Confirm-Release([string]$zip, [string]$sigFile, [string]$product, [string[]]$publicKeys) {
    $s = Read-SignedFile $sigFile $product $publicKeys
    $sha = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant()
    if ("$($s.size)" -ne "$((Get-Item -LiteralPath $zip).Length)" -or "$($s.sha256)" -cne $sha) {
        throw 'the zip is not the file that was signed (damaged, changed, or another build)'
    }
    "$($s.version)"
}

# The version of the gateway DLL that is installed, or $null.
function Get-InstalledVersion([string]$savedGames) {
    $dll = Join-Path $savedGames 'Mods\tech\ArmaTAK-SADL\bin\armatak_sadl.dll'
    if (-not (Test-Path -LiteralPath $dll)) { return $null }
    # Shared read: DCS keeps the DLL open while it runs.
    $f = New-Object IO.FileStream $dll, 'Open', 'Read', 'ReadWrite, Delete'
    try { $text = (New-Object IO.StreamReader $f, ([Text.Encoding]::ASCII)).ReadToEnd() } finally { $f.Dispose() }
    if ($text -match 'armatak_sadl ([0-9]+(\.[0-9]+){1,3})') { $Matches[1] } else { $null }
}

if (-not (Test-Path -LiteralPath $Zip -PathType Leaf)) { throw "No such file: $Zip" }
$Zip = (Resolve-Path -LiteralPath $Zip).ProviderPath
if ($VersionFile) { return "$((Read-SignedFile $Zip $Product $PublicKeys).version)" }
if (-not $Signature) { $Signature = "$Zip.sig.json" }

# Work on a private copy, so the file that is checked is the file that is installed.
$work = Join-Path ([IO.Path]::GetTempPath()) ('armatak-gateway-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory $work | Out-Null
try {
    $copy = Join-Path $work 'release.zip'
    Copy-Item -LiteralPath $Zip $copy
    try { $version = Confirm-Release $copy $Signature $Product $PublicKeys }
    catch { throw "NOT INSTALLED: $($_.Exception.Message)" }
    Write-Host "Genuine: ArmaTAK DCS gateway $version"
    if ($CheckOnly) { return }

    # A signature stays valid for ever, so an old release with a known fault must not pass for an update.
    if (-not $SavedGames) { $target = Join-Path $env:USERPROFILE 'Saved Games\DCS' } else { $target = $SavedGames }
    $installed = Get-InstalledVersion $target
    if ($installed -and [version]$version -lt [version]$installed -and -not $AllowOlder) {
        throw "NOT INSTALLED: this is $version, older than the $installed you have. Add -AllowOlder if you want to go back."
    }

    $files = Join-Path $work 'files'
    Expand-Archive -LiteralPath $copy -DestinationPath $files
    $installer = @(Get-ChildItem -LiteralPath $files -Filter install.ps1 -Recurse)
    if ($installer.Count -ne 1) { throw 'the release has no install.ps1' }
    $pass = @{}
    foreach ($n in 'SavedGames', 'DcsExe', 'NoShortcut') { if ($PSBoundParameters.ContainsKey($n)) { $pass[$n] = $PSBoundParameters[$n] } }
    & $installer[0].FullName @pass
}
finally { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue }
