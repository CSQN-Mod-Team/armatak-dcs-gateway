# Tests hub\Setup-Hub.cmd on temp folders only, with -Quiet: no window, no
# firewall rule, no shortcut, nothing started. Needs Python 3.11+ and openssl.
#   powershell -ExecutionPolicy Bypass -File tests\test_hub_setup.ps1
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
$cmd = [IO.Path]::Combine($root, 'hub', 'Setup-Hub.cmd')
$text = [IO.File]::ReadAllText($cmd)
$setup = [scriptblock]::Create($text.Substring($text.IndexOf('#POWERSHELL' + '-PART#')))

$script:passed = 0; $script:failed = 0
function Check([string]$name, [bool]$ok, $detail = '') {
    if ($ok) { $script:passed++ } else { $script:failed++; Write-Host "FAIL $name $detail" }
}
function Join([string]$a, [string]$b) { [IO.Path]::Combine($a, $b.Replace('/', [IO.Path]::DirectorySeparatorChar)) }
function Read([string]$path) { [IO.File]::ReadAllText($path) }

$temp = Join ([IO.Path]::GetTempPath()) ('dgs-hub-test-' + [guid]::NewGuid().ToString('N'))
$odd = "Ren$([char]0xE9) & O'Brien (1) 100%"   # space, & ' ( ) % and an accent
$base = Join $temp $odd

# A stand-in release: the real hub folder, and an install.ps1 input that is real too.
$release = Join $base 'release'
foreach ($d in 'hub', 'lua', 'out') { [IO.Directory]::CreateDirectory((Join $release $d)) | Out-Null }
Copy-Item -Path (Join $root 'hub/*') -Destination (Join $release 'hub') -Recurse
Copy-Item -Path (Join $root 'lua/*') -Destination (Join $release 'lua')
Copy-Item -LiteralPath (Join $root 'install.ps1') -Destination $release
[IO.File]::WriteAllText((Join $release 'out/armatak_sadl.dll'), 'stand-in')

function Run($name, $more) {
    $log = Join $base "$name.log"
    $a = @{ Source = (Join $release 'hub'); InstallDir = (Join $base "$name/hub"); SavedGames = (Join $base "$name/Saved Games")
            LogPath = $log; Quiet = $true }
    foreach ($k in $more.Keys) { $a[$k] = $more[$k] }
    $code = @(& $setup @a 6>$null)[-1]
    @{ Code = $code; Log = (Read $log); Dir = $a.InstallDir }
}

try {
    Check 'the file is plain ASCII' ($text -notmatch '[^\x00-\x7F]')
    Check 'the file has Windows line ends' ($text.Contains("`r`n") -and $text -notmatch '(?<!\r)\n')

    # DCS server on this PC
    $server = Join $base 'here/Saved Games/DCS.release_server'
    [IO.Directory]::CreateDirectory($server) | Out-Null
    $r = Run 'here' @{ PublicName = 'hub.example.org' }
    Check 'here: succeeds' ($r.Code -eq 0) $r.Log
    $toml = Read (Join $r.Dir 'sadl-hub.toml')
    $token = [regex]::Match($toml, '(?m)^admin_token = "([^"]+)"').Groups[1].Value
    Check 'here: a long random token' ($token.Length -ge 40 -and $token -notlike 'change-me*')
    Check 'here: the token is not logged' (-not $r.Log.Contains($token))
    Check 'here: public_url' ($toml -match '(?m)^public_url = "wss://hub\.example\.org:17300/sadl"')
    Check 'here: server hook stays local' ($toml -match '(?m)^remote = false')
    Check 'here: no allow list' ($toml -notmatch '(?m)^allow\s*=')
    foreach ($f in 'sadl_hub.py', 'placement.py', 'tak_server.py', 'hub-cert.pem', 'hub-key.pem', 'Start-Hub.cmd') {
        Check "here: has $f" ([IO.File]::Exists((Join $r.Dir $f))) $r.Log
    }
    Check 'here: no test files' (-not [IO.File]::Exists((Join $r.Dir 'test_hub.py')))
    $lua = Join $server 'Config/ArmaTAK-SADL-hub.lua'
    Check 'here: server config has the token' ([IO.File]::Exists($lua) -and (Read $lua).Contains("admin_token = '$token'")) $r.Log
    Check 'here: server hook installed' ([IO.File]::Exists((Join $server 'Scripts/Hooks/armatak_hub_server_hook.lua'))) $r.Log

    # a second run keeps settings, token and certificate
    $cert = Read (Join $r.Dir 'hub-cert.pem')
    [IO.File]::WriteAllText((Join $r.Dir 'sadl_hub.py'), 'old')
    $r = Run 'here' @{ }
    Check 'again: succeeds' ($r.Code -eq 0) $r.Log
    Check 'again: settings kept' ((Read (Join $r.Dir 'sadl-hub.toml')) -ceq $toml)
    Check 'again: certificate kept' ((Read (Join $r.Dir 'hub-cert.pem')) -ceq $cert)
    Check 'again: program updated' ((Read (Join $r.Dir 'sadl_hub.py')) -ne 'old')
    Check 'again: no spare config copy' (-not [IO.File]::Exists("$lua.before-hub-setup"))

    # a server config for another hub is copied, not lost
    [IO.File]::WriteAllText($lua, "url = 'wss://old.example:17300/sadl'`r`n")
    $r = Run 'here' @{ }
    Check 'old config: copied' ((Read "$lua.before-hub-setup").Contains('old.example'))
    Check 'old config: replaced' ((Read $lua).Contains($token) -and -not (Read $lua).Contains('old.example'))

    # DCS server on another PC
    $r = Run 'other' @{ PublicName = '203.0.113.7'; DcsServer = 'other' }
    Check 'other: succeeds' ($r.Code -eq 0) $r.Log
    $toml = Read (Join $r.Dir 'sadl-hub.toml')
    Check 'other: server hook remote' ($toml -match '(?m)^remote = true')
    $note = Read (Join $r.Dir 'For-the-DCS-server.txt')
    $token = [regex]::Match($toml, '(?m)^admin_token = "([^"]+)"').Groups[1].Value
    Check 'other: the command' ($note -match '-ServerOnly -HubUrl "wss://203\.0\.113\.7:17300/sadl" -HubPin "[A-Za-z0-9_-]{43}" -HubToken "[A-Za-z0-9_-]{43}"') $note
    Check 'other: same token' ($note.Contains($token))

    # bad answers change nothing
    foreach ($bad in '', 'http://hub.example.org', 'hub.example.org:17300', 'a b', "x`"y") {
        $r = Run 'bad' @{ PublicName = $bad }
        Check "refused: '$bad'" ($r.Code -eq 10 -and -not [IO.Directory]::Exists($r.Dir)) $r.Log
    }
    $r = Run 'nofolder' @{ PublicName = 'hub.example.org'; DcsServer = 'here'; DcsFolder = (Join $base 'none') }
    Check 'refused: no such server folder' ($r.Code -eq 10 -and -not [IO.Directory]::Exists($r.Dir)) $r.Log
    $r = Run 'nossl' @{ PublicName = 'hub.example.org'; OpenSsl = (Join $base 'none') }
    Check 'no openssl: says so, changes nothing' ($r.Code -eq 10 -and $r.Log -like '*needs openssl*' -and -not [IO.Directory]::Exists($r.Dir)) $r.Log

    # what is typed into the window is what gets set up (Windows only; nothing is shown)
    if ([Environment]::OSVersion.Platform -eq 'Win32NT') {
        $wanted = Join $base 'window/hub'
        $typed = {   # runs inside the setup's window function, so it must not share a name with its variables
            param($form)
            function C($n) { $form.Controls.Find($n, $true)[0] }
            (C 'dir').Text = $wanted
            (C 'address').Text = 'typed.example.org'
            (C 'other').Checked = $true
            foreach ($n in 'firewall', 'shortcut', 'autostart', 'start') { (C $n).Checked = $false }
            'OK'
        }
        $code = @(& $setup -Source (Join $release 'hub') -SavedGames (Join $base 'window/Saved Games') -Desktop '' -Startup '' -LogPath (Join $base 'window.log') -OnForm $typed 6>$null)[-1]
        $log = Read (Join $base 'window.log')
        Check 'window: succeeds' ($code -eq 0) $log
        $toml = Join $wanted 'sadl-hub.toml'
        Check 'window: the typed folder and address are used' ([IO.File]::Exists($toml) -and (Read $toml).Contains('wss://typed.example.org:17300/sadl')) $log
        Check 'window: the chosen server answer is used' ([IO.File]::Exists((Join $wanted 'For-the-DCS-server.txt'))) $log
        Check 'window: unticked means not done' (-not $log.Contains('firewall:') -and -not $log.Contains('Opened TCP')) $log
    }
} finally {
    Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
}
Write-Host "$script:passed passed, $script:failed failed"
if ($script:failed) { exit 1 }
