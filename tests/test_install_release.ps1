# Tests Install-Release.ps1 with throwaway keys made in memory for this run.
#   powershell -ExecutionPolicy Bypass -File tests\test_install_release.ps1
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
$script:passed = 0; $script:failed = 0
function Check([string]$name, [bool]$ok, $detail = '') {
    if ($ok) { $script:passed++ } else { $script:failed++; Write-Host "FAIL $name $detail" }
}
$tmp = Join-Path ([IO.Path]::GetTempPath()) ('armatak-sigtest-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory $tmp | Out-Null
try {
    function New-Key([int]$bits = 3072) {
        $k = New-Object System.Security.Cryptography.RSACryptoServiceProvider $bits
        $k.PersistKeyInCsp = $false
        $k
    }
    function Public-Of($key) { [Convert]::ToBase64String($key.ExportParameters($false).Modulus) }
    function Sign($key, [string]$zip, [string]$version, [string]$product = 'armatak-dcs-gateway') {
        $size = (Get-Item $zip).Length
        $sha = (Get-FileHash $zip -Algorithm SHA256).Hash.ToLowerInvariant()
        $text = "product=$product`nversion=$version`nsize=$size`nsha256=$sha`n"
        $sig = $key.SignData([Text.Encoding]::UTF8.GetBytes($text), [System.Security.Cryptography.HashAlgorithmName]::SHA256, [System.Security.Cryptography.RSASignaturePadding]::Pkcs1)
        [ordered]@{ product = $product; version = $version; size = $size; sha256 = $sha; signature = [Convert]::ToBase64String($sig) } |
            ConvertTo-Json | Set-Content "$zip.sig.json" -Encoding UTF8
    }
    function Edit-Sig([string]$zip, [scriptblock]$change) {
        $s = Get-Content "$zip.sig.json" -Raw | ConvertFrom-Json
        & $change $s
        $s | ConvertTo-Json | Set-Content "$zip.sig.json" -Encoding UTF8
    }
    # Runs the script; returns 'ok' or the error text.
    function Run([string]$script, [string]$zip, [hashtable]$more = @{}) {
        try { & $script $zip @more 6>$null | Out-Null; 'ok' } catch { $_.Exception.Message }
    }

    $key = New-Key; $spare = New-Key; $other = New-Key
    $source = [IO.File]::ReadAllText((Join-Path $root 'Install-Release.ps1'))
    $line = [regex]"(?m)^\`$PublicKeys = @\([^)]*\)"
    Check 'the script has one key line' ($line.Matches($source).Count -eq 1)
    $tool = Join-Path $tmp 'Install-Release.ps1'
    [IO.File]::WriteAllText($tool, $line.Replace($source, "`$PublicKeys = @('$(Public-Of $key)', '$(Public-Of $spare)')"))
    $keyless = Join-Path $tmp 'keyless.ps1'
    [IO.File]::WriteAllText($keyless, $line.Replace($source, "`$PublicKeys = @()"))
    $short = Join-Path $tmp 'short.ps1'
    [IO.File]::WriteAllText($short, $line.Replace($source, "`$PublicKeys = @('$(Public-Of (New-Key 2048))')"))

    # A release whose installer only writes down what it was given.
    $rel = Join-Path $tmp 'ArmaTAK-DCS-gateway-v0.9.0'
    New-Item -ItemType Directory $rel | Out-Null
    Set-Content (Join-Path $rel 'install.ps1') 'param([string]$SavedGames, [string]$DcsExe, [switch]$NoShortcut) Set-Content (Join-Path $SavedGames "ran.txt") "$DcsExe|$NoShortcut"'
    $zip = "$rel.zip"
    Compress-Archive $rel $zip
    $sg = Join-Path $tmp 'saved'; New-Item -ItemType Directory $sg | Out-Null
    $ran = Join-Path $sg 'ran.txt'
    $opts = @{ SavedGames = $sg; DcsExe = 'E:\DCS World\DCS.exe'; NoShortcut = $true }

    Check 'no signature file' ((Run $tool $zip $opts) -like '*signature file is missing*')
    Sign $key $zip '0.9.0'
    Check 'check only' ((Run $tool $zip @{ CheckOnly = $true; SavedGames = $sg }) -eq 'ok')
    Check 'check only installs nothing' (-not (Test-Path $ran))
    Check 'no key in the script' ((Run $keyless $zip $opts) -like '*no public key*')

    Check 'a key of the wrong size' ((Run $short $zip $opts) -like '*not an RSA-3072 key*')
    Sign $spare $zip '0.9.0'
    Check 'the spare key' ((Run $tool $zip @{ CheckOnly = $true }) -eq 'ok')

    Sign $other $zip '0.9.0'
    Check 'another key' ((Run $tool $zip $opts) -like '*not made with*')
    Sign $key $zip '0.9.0' 'tabtak'
    Check 'a TABTAK signature' ((Run $tool $zip $opts) -like "*for 'tabtak'*")
    Edit-Sig $zip { param($s) $s.product = 'armatak-dcs-gateway' }
    Check 'a TABTAK signature, renamed' ((Run $tool $zip $opts) -like '*not made with*')
    Sign $key $zip '0.9.0'
    Edit-Sig $zip { param($s) $s.version = '9.9.9' }
    Check 'version changed' ((Run $tool $zip $opts) -like '*not made with*')
    foreach ($bad in '', 'not base64!', 'AAAA', [Convert]::ToBase64String((New-Object byte[] 384))) {
        Sign $key $zip '0.9.0'
        Edit-Sig $zip { param($s) $s.signature = $bad }
        Check "signature '$bad'" ((Run $tool $zip $opts) -like '*NOT INSTALLED*')
    }
    Set-Content "$zip.sig.json" '{ broken'
    Check 'broken signature file' ((Run $tool $zip $opts) -like '*cannot be read*')

    $changed = Join-Path $tmp 'changed.zip'
    Sign $key $zip '0.9.0'
    [byte[]]$b = [IO.File]::ReadAllBytes($zip); $b[40] = $b[40] -bxor 1
    [IO.File]::WriteAllBytes($changed, $b); Copy-Item "$zip.sig.json" "$changed.sig.json"
    Check 'zip changed' ((Run $tool $changed $opts) -like '*not the file that was signed*')
    Edit-Sig $changed { param($s) $s.sha256 = (Get-FileHash $changed -Algorithm SHA256).Hash.ToLowerInvariant() }
    Check 'zip and its hash changed' ((Run $tool $changed $opts) -like '*not made with*')
    Sign $key $zip '0.9.0'
    Check 'version file: genuine' ((& $tool "$zip.sig.json" -VersionFile) -ceq '0.9.0')
    foreach ($e in @('version', '9.9.9'), @('size', 5), @('sha256', ('a' * 64)), @('signature', 'AAAA'), @('product', 'tabtak'), @('size', '1 2')) {
        Sign $key $zip '0.9.0'
        Edit-Sig $zip { param($s) $s.($e[0]) = $e[1] }
        $m = try { & $tool "$zip.sig.json" -VersionFile; 'ok' } catch { $_.Exception.Message }
        Check "version file: $($e[0]) changed to $($e[1])" ($m -like '*signature*') $m
    }
    Sign $key $zip '0.9.0'
    Check 'nothing ran so far' (-not (Test-Path $ran))

    $r = Run $tool $zip $opts
    Check 'genuine release installs' ($r -eq 'ok') $r
    Check 'options reach install.ps1' ((Test-Path $ran) -and ((Get-Content $ran) -eq 'E:\DCS World\DCS.exe|True'))
    $bin = Join-Path $sg 'Mods\tech\ArmaTAK-SADL\bin'
    New-Item -ItemType Directory $bin | Out-Null
    foreach ($t in @('0.10.0', $false, $false), @('0.10.0', $true, $true), @('0.9.0', $false, $true), @('0.8.0', $false, $true)) {
        [IO.File]::WriteAllText((Join-Path $bin 'armatak_sadl.dll'), "MZ`0`0armatak_sadl $($t[0])`0`0")
        Remove-Item $ran -ErrorAction SilentlyContinue
        $r = Run $tool $zip ($opts + @{ AllowOlder = $t[1] })
        Check "0.9.0 over $($t[0]), AllowOlder $($t[1])" ((($r -eq 'ok') -eq $t[2]) -and ((Test-Path $ran) -eq $t[2])) $r
    }
    # The keys in the repo's own copy: two, and a throwaway key is not among them.
    Check 'the real keys refuse a throwaway signature' ((Run (Join-Path $root 'Install-Release.ps1') $zip $opts) -like '*not made with*')
    Check 'temp files removed' (-not (Get-ChildItem ([IO.Path]::GetTempPath()) -Filter 'armatak-gateway-*'))
}
finally { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue }
Write-Host "$script:passed passed, $script:failed failed"
if ($script:failed) { exit 1 }
