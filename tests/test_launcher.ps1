# Tests the options.lua editing, the hidden screen's place and the generated monitor
# setup in launcher\Start-DCS-TGP.ps1 (no DCS, no screens; the monitor setup part needs lua5.1).
#   powershell -ExecutionPolicy Bypass -File tests\test_launcher.ps1
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
$ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'launcher/Start-DCS-TGP.ps1'), [ref]$null, [ref]$null)
foreach ($fn in $ast.FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $false)) {
    if ($fn.Name -in 'Read-Text', 'Write-Text', 'Table-Span', 'Graphics-Span', 'Top-Match', 'Set-GraphicsKey', 'Get-GraphicsKey',
                     'Set-TableKey', 'Get-TableKey', 'Pick-HiddenSpot', 'New-TgpMonitorSetup', 'Restore-TableBody',
                     'Save-TgpShortcut', 'Add-FirstRunShortcut', 'Get-VdfLibraries', 'Get-SteamDcsCandidates', 'Save-Setting',
                     'Request-DcsExe', 'Find-Ffmpeg', 'Get-MissingParts', 'Install-MissingParts') {
        . ([scriptblock]::Create($fn.Extent.Text))
    }
}
$script:passed = 0; $script:failed = 0
function Check([string]$name, [bool]$ok, $detail = '') {
    if ($ok) { $script:passed++ } else { $script:failed++; Write-Host "FAIL $name $detail" }
}

# Shaped like the options.lua DCS writes (tabs, sorted keys, nested tables).
$sample = @"
options = {
	["VR"] = {
		["width"] = 999,
		["enable"] = false,
	}, -- end of ["VR"]
	["graphics"] = {
		["DOF"] = 0,
		["VR"] = {
			["height"] = 777,
		}, -- end of ["VR"]
		["aspect"] = 1.7777777777778,
		["fullScreen"] = true,
		["height"] = 1440,
		["multiMonitorSetup"] = "1camera",
		["preset"] = "Custom",
		["note"] = "a } brace { in a string",
		["width"] = 2560,
	}, -- end of ["graphics"]
	["sound"] = {
		["width"] = 5,
	}, -- end of ["sound"]
} -- end of options
"@
Check 'get width' ((Get-GraphicsKey $sample 'width') -eq '2560') (Get-GraphicsKey $sample 'width')
Check 'get height skips nested VR' ((Get-GraphicsKey $sample 'height') -eq '1440') (Get-GraphicsKey $sample 'height')
$r = Set-GraphicsKey $sample 'width' '4480'
Check 'set width old' ($r.old -eq '2560') $r.old
Check 'set width new' ((Get-GraphicsKey $r.text 'width') -eq '4480')
Check 'other width untouched' ($r.text.Contains('["width"] = 999,') -and $r.text.Contains('["width"] = 5,'))
$r = Set-GraphicsKey $r.text 'multiMonitorSetup' '"ArmaTAK-TGP"'
Check 'set setup' ($r.old -eq '"1camera"' -and $r.text.Contains('["multiMonitorSetup"] = "ArmaTAK-TGP",'))
$r2 = Set-GraphicsKey $r.text 'newKey' 'false'
Check 'add absent key' ($null -eq $r2.old -and (Get-GraphicsKey $r2.text 'newKey') -eq 'false')
$r3 = Set-GraphicsKey $r2.text 'newKey' $null
Check 'remove added key' ($null -eq (Get-GraphicsKey $r3.text 'newKey') -and $r3.text -eq $r.text)
# round trip back to the original
$t = (Set-GraphicsKey $r.text 'width' '2560').text
$t = (Set-GraphicsKey $t 'multiMonitorSetup' '"1camera"').text
Check 'round trip' ($t -eq $sample)
# files: a BOM survives
$tmp = Join-Path ([IO.Path]::GetTempPath()) 'armatak_launcher_test.lua'
Write-Text $tmp $sample $true
$f = Read-Text $tmp
Check 'bom kept' ($f.bom -and $f.text -eq $sample)
Write-Text $tmp $sample $false
Check 'no bom' (-not (Read-Text $tmp).bom)
Remove-Item $tmp
$threw = $false
try { Set-GraphicsKey 'options = {}' 'width' '1' | Out-Null } catch { $threw = $true }
Check 'no graphics table throws' $threw

# appSettings.lua windowPlacement (bare name) and config.lua launcher (any depth)
$app = "windowPlacement = {`n`t[`"y`"] = 0,`n`t[`"x`"] = 0,`n`t[`"w`"] = 2560,`n`t[`"h`"] = 1440,`n}`nother = { [`"w`"] = 1 }`n"
$r = Set-TableKey $app 'windowPlacement' 'w' '4480'
Check 'windowPlacement w' ($r.old -eq '2560' -and (Get-TableKey $r.text 'windowPlacement' 'w') -eq '4480' -and $r.text.Contains('["w"] = 1 }'))
Check 'windowPlacement restore' ((Set-TableKey $r.text 'windowPlacement' 'w' '2560').text -eq $app)
$cfg = "config = {`n`t[`"misc`"] = {`n`t`t[`"launcher`"] = true,`n`t},`n}`n"
$r = Set-TableKey $cfg '*' 'launcher' 'false'
Check 'launcher any depth' ($r.old -eq 'true' -and (Get-TableKey $r.text '*' 'launcher') -eq 'false')
Check 'no table span' ($null -eq (Table-Span 'x = 1' 'windowPlacement'))
# appSettings.lua monitors: DCS adds the hidden screen on exit; the launcher puts the list back.
$before = "settings = {`n`tmonitors = {`n`t`t[1] = { x = 0, y = 0 },`n`t},`n`twindowPlacement = { x = 0 },`n}`n"
$after  = "settings = {`n`tmonitors = {`n`t`t[1] = { x = 0, y = 0 },`n`t`t[2] = { x = 0, y = -1080 },`n`t},`n`twindowPlacement = { x = 0 },`n}`n"
$sp = Table-Span $before 'monitors'
$saved = @{ present = $true; body = $before.Substring($sp.start, $sp.end - $sp.start) }
Check 'monitors restored' ((Restore-TableBody $after 'monitors' $saved) -eq $before)
Check 'monitors unchanged stays' ((Restore-TableBody $before 'monitors' $saved) -eq $before)
$none = "settings = {`n`twindowPlacement = { x = 0 },`n}`n"
$added = "settings = {`n`tmonitors = {`n`t`t[1] = { x = 0, y = -1080 },`n`t},`n`twindowPlacement = { x = 0 },`n}`n"
Check 'monitors added is removed' ((Restore-TableBody $added 'monitors' @{ present = $false; body = '' }) -eq $none) (Restore-TableBody $added 'monitors' @{ present = $false; body = '' })
Check 'monitors absent stays absent' ((Restore-TableBody $none 'monitors' @{ present = $false; body = '' }) -eq $none)
Check 'aspect key' ((Get-GraphicsKey $sample 'aspect') -eq '1.7777777777778')

# ---------------------------------------------------------------- where the hidden screen goes
function Scr([int]$x, [int]$y, [int]$w, [int]$h) { return [pscustomobject]@{ x = $x; y = $y; w = $w; h = $h } }
function Spot($s) { if ($null -eq $s) { return 'none' } else { return "$($s.where) $($s.x),$($s.y)" } }
$main = Scr 0 0 2560 1440
$own = @{ x = 0; y = 0; w = 2560; h = 1440 }
$s = Pick-HiddenSpot @($main) $own 1920 1080
Check 'spot: one monitor -> above' ((Spot $s) -eq 'above 0,-1080') (Spot $s)
Check 'spot: ints' ($s.x -is [int] -and $s.y -is [int])
$s = Pick-HiddenSpot @($main, (Scr 0 -1080 1920 1080)) $own 1920 1080
Check 'spot: monitor above -> right' ((Spot $s) -eq 'right 2560,0') (Spot $s)
$s = Pick-HiddenSpot @($main, (Scr 320 -1080 1920 1080)) $own 1920 1080
Check 'spot: monitor above, offset -> right' ((Spot $s) -eq 'right 2560,0') (Spot $s)
$s = Pick-HiddenSpot @($main, (Scr 2560 0 1920 1080), (Scr 0 -1080 1920 1080)) $own 1920 1080
Check 'spot: monitors right and above -> below' ((Spot $s) -eq 'below 0,1440') (Spot $s)
$s = Pick-HiddenSpot @($main, (Scr 2560 0 1920 1080), (Scr 0 -1080 1920 1080), (Scr 0 1440 1920 1080)) $own 1920 1080
Check 'spot: right, above and below taken -> rightmost' ((Spot $s) -eq 'rightmost 4480,0') (Spot $s)
$s = Pick-HiddenSpot @($main, (Scr -1920 0 1920 1080)) $own 1920 1080
Check 'spot: monitor on the left -> above' ((Spot $s) -eq 'above 0,-1080') (Spot $s)
$s = Pick-HiddenSpot @((Scr 0 0 1366 768)) @{ x = 0; y = 0; w = 1366; h = 768 } 1920 1080
Check 'spot: 1366x768 main -> above' ((Spot $s) -eq 'above 0,-1080') (Spot $s)
$s = Pick-HiddenSpot @((Scr 0 0 3440 1440)) @{ x = 0; y = 0; w = 3440; h = 1440 } 1920 1080
Check 'spot: ultrawide -> above' ((Spot $s) -eq 'above 0,-1080') (Spot $s)
$s = Pick-HiddenSpot @($main) $own 1920 1080 'right'
Check 'spot: prefer right' ((Spot $s) -eq 'right 2560,0') (Spot $s)
$s = Pick-HiddenSpot @($main) $own 1920 1080 'below'
Check 'spot: prefer below' ((Spot $s) -eq 'below 0,1440') (Spot $s)
$s = Pick-HiddenSpot @($main, (Scr 2560 0 1920 1080)) $own 1920 1080 'rightmost'
Check 'spot: prefer rightmost' ((Spot $s) -eq 'rightmost 4480,0') (Spot $s)
$s = Pick-HiddenSpot @($main) $own 1920 1080 'sideways'
Check 'spot: unknown preference -> above' ((Spot $s) -eq 'above 0,-1080') (Spot $s)
$s = Pick-HiddenSpot @($main, (Scr 2560 0 1920 1080)) $own 1920 1080 'right'
Check 'spot: preferred place taken -> above' ((Spot $s) -eq 'above 0,-1080') (Spot $s)
# DCS at 1920x1080 in a window on a 2560x1440 monitor: above still touches, right would overlap
$s = Pick-HiddenSpot @($main) @{ x = 0; y = 0; w = 1920; h = 1080 } 1920 1080 'right'
Check 'spot: window smaller than the monitor' ((Spot $s) -eq 'above 0,-1080') (Spot $s)
Check 'spot: no monitors' ($null -eq (Pick-HiddenSpot @() $own 1920 1080))

# ---------------------------------------------------------------- the generated monitor setup
# Run with lua5.1 the three ways it gets loaded: the gateway's sandbox (math,
# string, table, pairs, ipairs, tonumber, tostring, type; no getfenv), a full
# global environment, and bare (only screen and _, as DCS's cockpit scripts do).
$lua = $null
foreach ($n in 'lua5.1', 'lua51', 'luajit', 'lua') { $c = Get-Command $n -ErrorAction SilentlyContinue; if ($c) { $lua = $c.Source; break } }
if ($lua -and -not ((& $lua -v 2>&1 | Out-String) -match 'Lua 5\.1|LuaJIT')) { $lua = $null }
# On Windows, build.cmd's own Lua 5.1 host (takes a script and its arguments like lua5.1)
$hostExe = Join-Path $root 'out\lua_host.exe'
if (-not $lua -and (Test-Path $hostExe)) { $lua = $hostExe }
if (-not $lua) { Write-Host 'launcher: no lua 5.1 found, the monitor setup tests are skipped' }
else {
    $dir = Join-Path ([IO.Path]::GetTempPath()) ('armatak_launcher_test_' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory $dir | Out-Null
    $harness = Join-Path $dir 'harness.lua'
    Write-Text $harness @'
local path, mode, sw, sh = arg[1], arg[2], tonumber(arg[3]), tonumber(arg[4])
local env = { screen = { width = sw, height = sh, aspect = sw / sh }, _ = function(p) return p end }
local given = env.screen
if mode == 'sandbox' then
    setmetatable(env, { __index = { math = math, string = string, table = table, pairs = pairs, ipairs = ipairs,
                                    tonumber = tonumber, tostring = tostring, type = type } })
elseif mode == 'global' then
    setmetatable(env, { __index = _G })
end
local chunk = assert(loadfile(path))
setfenv(chunk, env)
local ok, err = pcall(chunk)
if not ok then print('error=' .. tostring(err)) return end
local function show(n, t)
    if type(t) == 'table' then print(n .. '=' .. tostring(t.x) .. ',' .. tostring(t.y) .. ',' .. tostring(t.width) .. ',' .. tostring(t.height)) end
end
local vp = rawget(env, 'Viewports') or {}
for _, n in ipairs({ 'Center', 'Left', 'Right' }) do show(n, vp[n]) end
for _, n in ipairs({ 'UIMainView', 'GU_MAIN_VIEWPORT', 'LEFT_MFCD', 'CENTER_MFCD', 'RIGHT_MFCD', 'TEDAC', 'ARMATAK_WINDOW' }) do show(n, rawget(env, n)) end
print('name=' .. tostring(rawget(env, 'name')))
print('ui_is_center=' .. tostring(rawget(env, 'UIMainView') == vp.Center))
print('screen_back=' .. tostring(rawget(env, 'screen') == given))
'@ $false
    # -> @{ name = 'x,y,w,h'; ... } from running the generated text
    function Run-Setup([string]$text, [string]$mode, [int]$sw, [int]$sh) {
        $file = Join-Path $dir 'setup.lua'
        Write-Text $file $text $false
        $res = @{}
        foreach ($l in @(& $lua $harness $file $mode $sw $sh 2>&1)) {
            $kv = ([string]$l).Split('=', 2)
            if ($kv.Count -eq 2) { $res[$kv[0]] = $kv[1] } else { $res['error'] = [string]$l }
        }
        return $res
    }
    $base1 = "_  = function(p) return p; end;`r`nname = _('1 Screen');`r`nDescription = 'One monitor configuration'`r`nViewports =`r`n{`r`n     Center =`r`n     {`r`n" +
             "          x = 0;`r`n          y = 0;`r`n          width = screen.width;`r`n          height = screen.height;`r`n          viewDx = 0;`r`n          viewDy = 0;`r`n" +
             "          aspect = screen.aspect;`r`n     }`r`n}`r`n`r`nUIMainView = Viewports.Center`r`nGU_MAIN_VIEWPORT = Viewports.Center`r`n"
    # DCS's own 1camera.lua as on Rob's PC sets no UIMainView: the menu then filled the whole window
    $base1real = $base1.Replace("UIMainView = Viewports.Center`r`nGU_MAIN_VIEWPORT = Viewports.Center`r`n", '')
    $base3 = @"
_ = function(p) return p end
name = _('Three views and an MFCD')
Viewports = {
    Left = { x = 0, y = 0, width = screen.width / 4, height = screen.height, viewDx = -1, viewDy = 0, aspect = screen.aspect / 4 },
    Center = { x = screen.width / 4, y = 0, width = screen.width / 2, height = screen.height, viewDx = 0, viewDy = 0, aspect = screen.aspect / 2 },
    Right = { x = screen.width * 3 / 4, y = 0, width = screen.width / 4, height = screen.height, viewDx = 1, viewDy = 0, aspect = screen.aspect / 4 },
}
LEFT_MFCD = { x = 100, y = screen.height - 500, width = 400, height = 400 }
RIGHT_MFCD = { x = 2000, y = 900, width = 400, height = 400 }
UIMainView = Viewports.Center
GU_MAIN_VIEWPORT = Viewports.Center
-- the end
"@
    $shipped = (Read-Text (Join-Path $root 'monitor/ArmaTAK-TGP.lua')).text
    # a 2560x1440 window and a 1920x1080 hidden screen: above (the window starts
    # at 0,-1080, so everything moves down 1080) and right (nothing moves)
    $layouts = @(
        @{ tag = 'above'; dy = 1080; tx = 0; winY = -1080; sw = 2560; sh = 2520 },
        @{ tag = 'right'; dy = 0; tx = 2560; winY = 0; sw = 4480; sh = 1440 }
    )
    foreach ($L in $layouts) {
        $y = $L.dy
        $bases = @(
            @{ tag = 'no base'; text = $null; bare = $true; want = @{ Center = "0,$y,2560,1440"; UIMainView = "0,$y,2560,1440"; GU_MAIN_VIEWPORT = "0,$y,2560,1440" } },
            @{ tag = '1camera'; text = $base1; bare = $true; want = @{ Center = "0,$y,2560,1440"; UIMainView = "0,$y,2560,1440"; GU_MAIN_VIEWPORT = "0,$y,2560,1440" } },
            @{ tag = '1camera, no UI view'; text = $base1real; bare = $true; want = @{ Center = "0,$y,2560,1440"; UIMainView = "0,$y,2560,1440"; GU_MAIN_VIEWPORT = "0,$y,2560,1440" } },
            @{ tag = '3 views'; text = $base3; bare = $true; want = @{ Left = "0,$y,640,1440"; Center = "640,$y,1280,1440"; Right = "1920,$y,640,1440"
                UIMainView = "640,$y,1280,1440"; GU_MAIN_VIEWPORT = "640,$y,1280,1440"; LEFT_MFCD = "100,$(940 + $y),400,400" } },
            # monitor\ArmaTAK-TGP.lua itself as the base (the pilot had picked it by hand)
            @{ tag = 'own template'; text = $shipped; bare = $true; want = @{ Center = "0,$y,2560,1440"; UIMainView = "0,$y,2560,1440" } }
        )
        foreach ($b in $bases) {
            $text = New-TgpMonitorSetup 'My Setup' $b.text 0 $L.dy 2560 1440 $L.tx 0 600 0 $L.winY
            $modes = @('sandbox', 'global'); if ($b.bare) { $modes += 'bare' }
            foreach ($mode in $modes) {
                $r = Run-Setup $text $mode $L.sw $L.sh
                $t = "setup $($L.tag) / $($b.tag) / $mode"
                Check "$t runs" (-not $r.ContainsKey('error')) $r['error']
                $bad = @($b.want.Keys | Where-Object { $r[$_] -ne $b.want[$_] } | ForEach-Object { "$_=$($r[$_]) want $($b.want[$_])" })
                Check "$t viewports" ($bad.Count -eq 0) ($bad -join '; ')
                Check "$t tgp on the hidden screen" ($r['RIGHT_MFCD'] -eq "$($L.tx),0,600,600" -and $r['TEDAC'] -eq "$($L.tx),0,600,600") "$($r['RIGHT_MFCD']) $($r['TEDAC'])"
                Check "$t window" ($r['ARMATAK_WINDOW'] -eq "0,$($L.winY),nil,nil") $r['ARMATAK_WINDOW']
                Check "$t name, alias, screen" ($r['name'] -eq 'ArmaTAK TGP' -and $r['ui_is_center'] -eq 'true' -and $r['screen_back'] -eq 'true') "$($r['name']) $($r['ui_is_center']) $($r['screen_back'])"
            }
        }
    }
    # an export after a name the setup does not have (no LEFT_MFCD) still moves, also without getfenv
    foreach ($mode in 'sandbox', 'bare') {
        $r = Run-Setup (New-TgpMonitorSetup 'x' ($base1 + "CENTER_MFCD = { x = 10, y = 20, width = 300, height = 300 }`n") 0 1080 2560 1440 0 0 600 0 -1080) $mode 2560 2520
        Check "setup: CENTER_MFCD alone moves ($mode)" ($r['CENTER_MFCD'] -eq '10,1100,300,300') "$($r['CENTER_MFCD']) $($r['error'])"
    }
    # a setup name with a quote in it must not break the Lua string
    $r = Run-Setup (New-TgpMonitorSetup "Rob's `"wide`" setup" $base1 0 1080 2560 1440 0 0 600 0 -1080) 'sandbox' 2560 2520
    Check 'setup: quote in the name' (-not $r.ContainsKey('error') -and $r['Center'] -eq '0,1080,2560,1440') $r['error']
    # a base that ends in a comment without a line break
    $r = Run-Setup (New-TgpMonitorSetup 'x' ($base1.TrimEnd() + ' -- done') 0 1080 2560 1440 0 0 600 0 -1080) 'sandbox' 2560 2520
    Check 'setup: base ends in a comment' ($r['RIGHT_MFCD'] -eq '0,0,600,600') $r['error']
    Remove-Item $dir -Recurse -Force
}

function Log([string]$s) { }

# ---------------------------------------------------------------- DCS in a Steam library
$vdf = @'
"libraryfolders"
{
	"0"
	{
		"path"		"C:\\Program Files (x86)\\Steam"
		"label"		""
		"apps" { "228980" "1" }
	}
	"1"
	{
		"path"		"E:\\Games\\SteamLibrary"
	}
	"2"
	{
		"path"		"F:\\Flight sims \"old\""
	}
}
'@
$libs = @(Get-VdfLibraries $vdf)
Check 'vdf: every library' ($libs.Count -eq 3) ($libs -join ' | ')
Check 'vdf: backslashes unescaped' ($libs[0] -ceq 'C:\Program Files (x86)\Steam' -and $libs[1] -ceq 'E:\Games\SteamLibrary') ($libs -join ' | ')
Check 'vdf: quotes unescaped' ($libs[2] -ceq 'F:\Flight sims "old"') $libs[2]
Check 'vdf: nothing in an empty file' (@(Get-VdfLibraries '').Count -eq 0)

$dir = Join-Path ([IO.Path]::GetTempPath()) ('armatak-setup-' + [guid]::NewGuid().ToString('N'))
$steam = Join-Path $dir 'Steam'
New-Item -ItemType Directory -Force (Join-Path $steam 'steamapps') | Out-Null
$second = Join-Path $dir 'Library'
[IO.File]::WriteAllText([IO.Path]::Combine($steam, 'steamapps', 'libraryfolders.vdf'),
    "`"libraryfolders`" { `"0`" { `"path`" `"$($second.Replace('\', '\\'))`" } `"1`" { `"path`" `"Q:\\not there`" } }")
$c = @(Get-SteamDcsCandidates @($steam, $null))
$want = [IO.Path]::Combine([string[]]@($second, 'steamapps', 'common', 'DCSWorld', 'bin-mt', 'DCS.exe'))
Check 'steam: the second library, bin-mt before bin' ($c.Count -eq 6 -and $c[2] -eq $want -and $c[3] -like '*bin?DCS.exe') ($c -join ' | ')
Check 'steam: a drive that is not there does no harm' ($c[4] -like 'Q:*') ($c -join ' | ')
Check 'steam: no Steam, no candidates' (@(Get-SteamDcsCandidates @()).Count -eq 0)

# ---------------------------------------------------------------- launcher-settings.json
$file = Join-Path $dir 'launcher-settings.json'
Save-Setting $file 'dcs_exe' 'D:\DCS\bin\DCS.exe'
Check 'settings: a new file' ((Get-Content $file -Raw | ConvertFrom-Json).dcs_exe -eq 'D:\DCS\bin\DCS.exe')
Set-Content $file '{"width":2560,"position":"right","dcs_exe":"old","more":{"a":[1,2]}}'
Save-Setting $file 'dcs_exe' 'E:\DCS\bin\DCS.exe'
$j = Get-Content $file -Raw | ConvertFrom-Json
Check 'settings: other keys kept' ($j.width -eq 2560 -and $j.position -eq 'right' -and $j.more.a.Count -eq 2 -and $j.dcs_exe -eq 'E:\DCS\bin\DCS.exe') (Get-Content $file -Raw)
Set-Content $file '{ not json'
Save-Setting $file 'no_ffmpeg_offer' $true
Check 'settings: a bad file is kept aside' ((Test-Path "$file.bad") -and (Get-Content $file -Raw | ConvertFrom-Json).no_ffmpeg_offer -eq $true)

# the DCS.exe box, with the box itself replaced
function Say([string]$s, [string]$icon = 'Information', [string]$buttons = 'OK') { $script:said += $s; return $script:answer }
function Select-DcsExe { $p = $script:picks[0]; $script:picks = @($script:picks | Select-Object -Skip 1); return $p }
Set-Content $file '{"width":1280}'
$script:said = @(); $script:picks = @((Join-Path $dir 'DCS_updater.exe'), (Join-Path $dir 'DCS.exe'))
$got = Request-DcsExe $file
$j = Get-Content $file -Raw | ConvertFrom-Json
Check 'ask: only DCS.exe is taken' ($got -eq (Join-Path $dir 'DCS.exe') -and $script:said.Count -eq 1) "$got $($script:said)"
Check 'ask: saved, the rest kept' ($j.dcs_exe -eq $got -and $j.width -eq 1280)
$script:picks = @($null)
Check 'ask: Cancel gives nothing' ($null -eq (Request-DcsExe $file))

# ---------------------------------------------------------------- what is missing
function Missing($p, $v, $f, $driver, $declined) { return (@(Get-MissingParts @{ parsec = $p; vdd = $v; ffmpeg = $f } $driver $declined) -join ',') }
Check 'missing: all there' ((Missing $true $false $true 'auto' $false) -eq '')
Check 'missing: nothing there' ((Missing $false $false $false 'auto' $false) -eq 'driver,ffmpeg')
Check 'missing: auto takes the open-source driver' ((Missing $false $true $true 'auto' $false) -eq '')
Check 'missing: parsec asked for, only the other there' ((Missing $false $true $true 'parsec' $false) -eq 'driver')
Check 'missing: vdd is never offered Parsec' ((Missing $false $false $true 'vdd' $false) -eq '' -and (Missing $true $false $false 'vdd' $false) -eq 'ffmpeg')
Check 'missing: ffmpeg not offered after a No' ((Missing $false $false $false 'auto' $true) -eq 'driver')

# the offer: what is found, winget and the question are replaced
function Get-InstalledParts { $f = $script:found[0]; if ($script:found.Count -gt 1) { $script:found = @($script:found | Select-Object -Skip 1) }; return $f }
function Find-Winget { return $script:winget }
function Invoke-Winget([string]$winget, [string]$id) { $script:installed += $id; if ($script:fail) { throw 'winget broke' } }
function Offer($found, $answer, $settingsNow = @{}, $winget = 'winget.exe') {
    $script:found = @($found); $script:answer = $answer; $script:winget = $winget; $script:fail = $false
    $script:said = @(); $script:installed = @(); $script:settings = $settingsNow
    Set-Content $file '{"width":1280}'
    Install-MissingParts 'auto' $file
    return (Get-Content $file -Raw | ConvertFrom-Json)
}
$none = @{ parsec = $false; vdd = $false; ffmpeg = $false }
$all = @{ parsec = $true; vdd = $false; ffmpeg = $true }
$j = Offer @($all) 'Yes'
Check 'offer: nothing shown when all is there' ($script:said.Count -eq 0 -and $script:installed.Count -eq 0)
$j = Offer @($none) 'No'
Check 'offer: one question naming both' ($script:said.Count -eq 1 -and $script:said[0] -like '*Parsec.ParsecVDD, Gyan.FFmpeg*licence*') "$($script:said)"
Check 'offer: No installs nothing' ($script:installed.Count -eq 0)
Check 'offer: No to ffmpeg is remembered' ($j.no_ffmpeg_offer -eq $true -and $j.width -eq 1280)
$j = Offer @(@{ parsec = $false; vdd = $false; ffmpeg = $true }) 'No'
Check 'offer: No to the driver alone does not silence ffmpeg' ($null -eq $j.no_ffmpeg_offer)
$j = Offer @(@{ parsec = $true; vdd = $false; ffmpeg = $false }) 'No' @{ no_ffmpeg_offer = $true }
Check 'offer: not asked again about ffmpeg' ($script:said.Count -eq 0)
$j = Offer @($none, $all) 'Yes'
Check 'offer: Yes installs both, then quiet' (($script:installed -join ',') -eq 'Parsec.ParsecVDD,Gyan.FFmpeg' -and $script:said.Count -eq 1 -and $null -eq $j.no_ffmpeg_offer) "$($script:installed)"
$j = Offer @($none, @{ parsec = $true; vdd = $false; ffmpeg = $false }) 'Yes'
Check 'offer: says what is still missing' ($script:said.Count -eq 2 -and $script:said[1] -like 'Still missing*ffmpeg*restart*' -and $script:said[1] -notlike '*Parsec*') "$($script:said)"
$j = Offer @($none) 'Yes' @{} $null
Check 'offer: without winget, both named with where from' ($script:installed.Count -eq 0 -and $script:said.Count -eq 1 -and $script:said[0] -like '*parsec.app*gyan.dev*') "$($script:said)"
$script:found = @($none); $script:winget = 'winget.exe'; $script:answer = 'Yes'; $script:fail = $true; $script:said = @(); $script:installed = @(); $script:settings = @{}
$threw = $false
try { Install-MissingParts 'auto' $file } catch { $threw = $true }
Check 'offer: a winget that fails does not stop the launcher' (-not $threw -and $script:installed.Count -eq 2 -and $script:said[-1] -like 'Still missing*')

# ---------------------------------------------------------------- ffmpeg
function Put([string[]]$parts) { $p = [IO.Path]::Combine($parts); New-Item -ItemType File -Force $p | Out-Null; return $p }
$places = @{ mod = (Join-Path $dir 'mod'); cffmpeg = (Join-Path $dir 'cffmpeg'); localAppData = (Join-Path $dir 'local')
             userProfile = (Join-Path $dir 'user'); programData = (Join-Path $dir 'data'); programFiles = (Join-Path $dir 'pf'); onPath = $null }
Check 'ffmpeg: none' ($null -eq (Find-Ffmpeg $places))
Check 'ffmpeg: no folders at all' ($null -eq (Find-Ffmpeg @{}))
$places.onPath = 'from-path'
Check 'ffmpeg: else the one on PATH' ((Find-Ffmpeg $places) -eq 'from-path')
foreach ($case in @(
        @('Program Files', @($places.programFiles, 'ffmpeg', 'bin', 'ffmpeg.exe')),
        @('chocolatey', @($places.programData, 'chocolatey', 'bin', 'ffmpeg.exe')),
        @('scoop', @($places.userProfile, 'scoop', 'shims', 'ffmpeg.exe')),
        @('winget package', @($places.localAppData, 'Microsoft', 'WinGet', 'Packages', 'Gyan.FFmpeg_x', 'ffmpeg-9.1-full_build', 'bin', 'ffmpeg.exe')),
        @('winget link', @($places.localAppData, 'Microsoft', 'WinGet', 'Links', 'ffmpeg.exe')),
        @('C:\ffmpeg\ffmpeg*', @($places.cffmpeg, 'ffmpeg-9.1', 'bin', 'ffmpeg.exe')),
        @('C:\ffmpeg', @($places.cffmpeg, 'bin', 'ffmpeg.exe')),
        @('mod bin', @($places.mod, 'bin', 'ffmpeg.exe')))) {
    $p = Put $case[1]
    $got = Find-Ffmpeg $places   # each case comes before the ones already there
    Check "ffmpeg: $($case[0])" ($got -eq $p) $got
}
Remove-Item $dir -Recurse -Force

# The first run's desktop shortcut, on a temp "desktop" (never the real one).
$dir = Join-Path ([IO.Path]::GetTempPath()) ('armatak-shortcut-' + [guid]::NewGuid().ToString('N'))
$desk = Join-Path $dir 'Desktop'
New-Item -ItemType Directory -Force $desk | Out-Null
$note = Join-Path $dir 'Config\ArmaTAK-TGP-shortcut.txt'
$link = Join-Path $desk 'DCS - TGP stream.lnk'
$folder = Join-Path $dir 'mod'
$shell = New-Object -ComObject WScript.Shell
try { Add-FirstRunShortcut (Join-Path $dir 'no such folder') $note $folder '' } catch {}
Check 'shortcut: not saved, no note, so the next run tries again' (-not (Test-Path $note))
Add-FirstRunShortcut '' $note $folder ''
Check 'shortcut: no Desktop, nothing done' (-not (Test-Path $note))
Add-FirstRunShortcut $desk $note $folder ''
Check 'shortcut: made on the first run' ((Test-Path $link) -and (Test-Path $note))
$l = $shell.CreateShortcut($link)
Check 'shortcut: starts this launcher' ($l.Arguments -eq ('-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + (Join-Path $folder 'Start-DCS-TGP.ps1') + '"')) $l.Arguments
Remove-Item $link
Add-FirstRunShortcut $desk $note $folder ''
Check 'shortcut: a deleted one stays deleted' (-not (Test-Path $link))
Remove-Item $note
Save-TgpShortcut $link (Join-Path $dir 'other') ''
Add-FirstRunShortcut $desk $note $folder ''
Check 'shortcut: an existing one is left as it is' ($shell.CreateShortcut($link).Arguments -like '*other*' -and (Test-Path $note))
Check 'shortcut: no second one' (@(Get-ChildItem $desk).Count -eq 1)
Remove-Item $dir -Recurse -Force
Write-Host "launcher: $script:passed passed, $script:failed failed"
if ($script:failed -gt 0) { exit 1 }
