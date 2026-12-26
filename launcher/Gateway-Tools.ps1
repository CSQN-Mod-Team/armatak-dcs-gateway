<#
Gateway-Tools.ps1 -- the "DCS Data Gateway help" window: report a bug, update the gateway,
go back to the version before. Opened from Ctrl+Shift+D > HELP in DCS, or from the Start menu.

  powershell -ExecutionPolicy Bypass -File Gateway-Tools.ps1 [-Page report|updates]
  ... -Background   what the gateway runs once when DCS starts: writes status.json for the
                    HELP tab, no window
  ... -SelfTest <folder>   build the window, save a picture of each page there, close

The work is in Gateway-Lib.ps1. Nothing is sent or installed without a click.
Data: Saved Games\DCS\ArmaTAK-Gateway (reports, the previous version, update.log).
#>
param(
    [ValidateSet('report', 'updates')][string]$Page = 'report',
    [string]$SavedGames = '',
    [switch]$Background,
    [string]$SelfTest = ''
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Gateway-Lib.ps1')
# This script lives in Saved Games\DCS\Mods\tech\ArmaTAK-SADL.
if (-not $SavedGames) { $SavedGames = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).ProviderPath }
$paths = Get-GatewayPaths $SavedGames

if ($Background) {
    try { Update-Status $paths $PublicRepo } catch { Write-Text $paths.ToolError "$(Get-Date -Format s) background: $_`r`n$($_.ScriptStackTrace)" }
    return
}

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type -Namespace ArmaTak -Name Win -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
[DllImport("user32.dll")] public static extern bool GetWindowRect(System.IntPtr h, out RECT r);
[DllImport("user32.dll")] public static extern bool PrintWindow(System.IntPtr h, System.IntPtr dc, uint flags);
[DllImport("user32.dll")] public static extern bool IsIconic(System.IntPtr h);
public struct RECT { public int L, T, R, B; }
'@
[void][ArmaTak.Win]::SetProcessDPIAware()
[Windows.Forms.Application]::EnableVisualStyles()
$title = 'DCS Data Gateway help'

$mutex = New-Object Threading.Mutex $false, 'ArmaTAK-Gateway-Tools'
$mine = try { $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $true }
if (-not $mine -and -not $SelfTest) {
    [void][Windows.Forms.MessageBox]::Show('This window is already open. Look for it on the taskbar.', $title)
    return
}

# A picture of the DCS window. The window draws itself (PrintWindow), so whatever lies on top
# of DCS, a mail or a document, is never in it. JPEG bytes, or $null when it stays black.
function Get-DcsPicture {
    try {
        $p = Get-Process DCS -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 } | Select-Object -First 1
        if (-not $p -or [ArmaTak.Win]::IsIconic($p.MainWindowHandle)) { return $null }
        $r = New-Object ArmaTak.Win+RECT
        if (-not [ArmaTak.Win]::GetWindowRect($p.MainWindowHandle, [ref]$r)) { return $null }
        $w = $r.R - $r.L; $h = $r.B - $r.T
        if ($w -lt 100 -or $h -lt 100) { return $null }
        $b = New-Object Drawing.Bitmap $w, $h
        $g = [Drawing.Graphics]::FromImage($b)
        $dc = $g.GetHdc()
        $drawn = [ArmaTak.Win]::PrintWindow($p.MainWindowHandle, $dc, 2)      # 2: also what the graphics card draws
        $g.ReleaseHdc($dc); $g.Dispose()
        $lit = 0
        for ($x = 1; $x -lt 20; $x++) { for ($y = 1; $y -lt 20; $y++) { if ($b.GetPixel([int]($w * $x / 20), [int]($h * $y / 20)).GetBrightness() -gt 0.05) { $lit++ } } }
        if (-not $drawn -or $lit -lt 4) { $b.Dispose(); return $null }
        $m = New-Object IO.MemoryStream
        $b.Save($m, [Drawing.Imaging.ImageFormat]::Jpeg)
        $b.Dispose()
        , $m.ToArray()
    }
    catch { $null }
}

$picture = Get-DcsPicture
$version = Get-InstalledVersion $paths
$haveRepo = Test-Repo $PublicRepo
$omm = Test-Omm $paths

$form = New-Object Windows.Forms.Form
$form.Text = $title
$form.Font = New-Object Drawing.Font 'Segoe UI', 9
$form.AutoScaleDimensions = New-Object Drawing.SizeF 96, 96
$form.AutoScaleMode = 'Dpi'
$form.ClientSize = New-Object Drawing.Size 660, 620
$form.FormBorderStyle = 'FixedSingle'
$form.MaximizeBox = $false
$form.StartPosition = 'CenterScreen'
$tabs = New-Object Windows.Forms.TabControl
$tabs.Dock = 'Fill'
$pageReport = New-Object Windows.Forms.TabPage 'Report a bug'
$pageUpdate = New-Object Windows.Forms.TabPage 'Updates'
foreach ($t in $pageReport, $pageUpdate) { $t.UseVisualStyleBackColor = $true; $tabs.TabPages.Add($t) }
$form.Controls.Add($tabs)

function Add-Control($page, [string]$type, [string]$text, [int]$x, [int]$y, [int]$w, [int]$h) {
    $c = New-Object "Windows.Forms.$type"
    if ($text) { $c.Text = $text }
    $c.SetBounds($x, $y, $w, $h)
    $page.Controls.Add($c)
    $c
}
# Runs a button's work; an error is shown, and kept for the next report.
function Invoke-Safely([scriptblock]$work) {
    try { & $work }
    catch {
        try { Write-Text $paths.ToolError "$(Get-Date -Format s) $_`r`n$($_.ScriptStackTrace)" } catch { }
        [void][Windows.Forms.MessageBox]::Show($form, "$_", $title, 'OK', 'Warning')
    }
}

# ---------------------------------------------------------------- Report a bug
$null = Add-Control $pageReport Label 'Title (short)' 12 12 300 18
$bTitle = Add-Control $pageReport TextBox '' 12 30 624 24
$box = @{}
$y = 60
foreach ($f in @('What', 'What happened?', 110), @('Steps', 'What did you do just before? (optional)', 70), @('Expected', 'What did you expect? (optional)', 50)) {
    $null = Add-Control $pageReport Label $f[1] 12 $y 400 18
    $b = Add-Control $pageReport TextBox '' 12 ($y + 18) 624 $f[2]
    $b.Multiline = $true; $b.ScrollBars = 'Vertical'; $b.AcceptsReturn = $true; $b.MaxLength = 10000
    $box[$f[0]] = $b
    $y += $f[2] + 26
}
$cSettings = Add-Control $pageReport CheckBox 'Add my settings (without passwords and server names)' 12 $y 440 22
$cSettings.Checked = $true
$cPicture = Add-Control $pageReport CheckBox $(if ($picture) { 'Add this picture of DCS' } else { 'No picture of DCS available' }) 12 ($y + 24) 280 22
$cPicture.Checked = [bool]$picture; $cPicture.Enabled = [bool]$picture
if ($picture) {
    $thumb = Add-Control $pageReport PictureBox '' 460 $y 176 99
    $thumb.SizeMode = 'Zoom'
    $thumb.Image = [Drawing.Image]::FromStream((New-Object IO.MemoryStream (, $picture)))
}
$where = if ($haveRepo) { 'Reports on GitHub are public. You submit them yourself.' }
else { 'Reports are saved on this PC. Send the zip to the people who gave you the gateway.' }
$null = Add-Control $pageReport Label ("The gateway's logs are added, without passwords, addresses or your Windows name. " + $where) 12 ($y + 52) 440 70
$bGitHub = Add-Control $pageReport Button 'Open on GitHub' 12 ($y + 126) 200 34
$bGitHub.Enabled = $haveRepo
$bSave = Add-Control $pageReport Button 'Save the zip only' 224 ($y + 126) 200 34
$bCopy = Add-Control $pageReport Button 'Copy the report text' 436 ($y + 126) 200 34
$lReport = Add-Control $pageReport Label '' 12 ($y + 168) 624 40

function New-FilledReport {
    if (-not $bTitle.Text.Trim() -and -not $box.What.Text.Trim()) { throw 'Fill in a title, or what happened.' }
    $lReport.Text = 'Reading the logs...'; $form.UseWaitCursor = $true; [Windows.Forms.Application]::DoEvents()
    try {
        New-Report @{ Title = $bTitle.Text; What = $box.What.Text; Steps = $box.Steps.Text; Expected = $box.Expected.Text; Settings = $cSettings.Checked } (Get-ReportFacts $paths)
    }
    finally { $lReport.Text = ''; $form.UseWaitCursor = $false }
}
function Save-FilledReport($r) {
    $zip = Save-Report $paths $r $(if ($cPicture.Checked) { $picture } else { $null })
    Start-Process explorer.exe "/select,`"$zip`""
    $lReport.Text = "Saved: $zip"
    $zip
}
$bGitHub.Add_Click({ Invoke-Safely {
    $r = New-FilledReport
    $null = Save-FilledReport $r
    Start-Process (Get-IssueUrl $PublicRepo $r)
    $lReport.Text += "`nNow drag the zip into the page in your browser and press Submit."
} })
$bSave.Add_Click({ Invoke-Safely { $null = Save-FilledReport (New-FilledReport) } })
$bCopy.Add_Click({ Invoke-Safely { [Windows.Forms.Clipboard]::SetText((Format-Report (New-FilledReport))); $lReport.Text = 'Copied. Paste it into a chat or an email.' } })

# ---------------------------------------------------------------- Updates
$lVersion = Add-Control $pageUpdate Label "Installed: $(if ($version) { "gateway $version" } else { 'no gateway found' })" 12 16 624 20
$lLatest = Add-Control $pageUpdate Label '' 12 42 624 64
$bCheck = Add-Control $pageUpdate Button 'Check now' 12 112 200 34
$bUpdate = Add-Control $pageUpdate Button 'Update now' 224 112 200 34
$bNotes = Add-Control $pageUpdate Button 'What changed' 436 112 200 34
$bar = Add-Control $pageUpdate ProgressBar '' 12 158 624 14
$lStep = Add-Control $pageUpdate Label '' 12 178 624 60
$cAuto = Add-Control $pageUpdate CheckBox 'Look for a new version once a day, when DCS starts' 12 246 500 22
$cAuto.Checked = [bool](Get-Setting $paths 'auto_check' $true)
$lAbout = Add-Control $pageUpdate Label ('Update now downloads the release, checks its signature and size, keeps the version you have, and then installs. ' +
    'DCS must be closed for the last step; if it is running, this window waits for it. Your settings are not touched.') 12 280 624 76
$bBack = Add-Control $pageUpdate Button '' 12 366 300 34
$lBack = Add-Control $pageUpdate Label '' 12 408 624 80
$bUpdate.Enabled = $false; $bCheck.Enabled = $haveRepo; $bNotes.Enabled = $haveRepo; $cAuto.Enabled = $haveRepo
if (-not $haveRepo) { $lLatest.Text = 'Updates are not set up in this version. Install new releases by hand.' }
if ($omm) {
    # Only OMM may change these files. Reports work as usual.
    foreach ($c in $bCheck, $bUpdate, $bar, $lStep, $cAuto, $lAbout) { $c.Visible = $false }
    $bNotes.Left = 12
    $lLatest.Text = "Open Mod Manager installed this gateway, so new versions come from there. Close DCS, open Open Mod Manager, " +
        'download the new version from the gateway repository, and press Install.'
}
$script:announced = $null
$script:working = $false
$script:cancel = $false

function Show-Undo {
    $u = Get-UndoInfo $paths
    $bBack.Visible = [bool]$u
    $lBack.Text = ''
    if ($u) {
        $bBack.Text = "Go back to $($u.From)"
        if (Test-UpdateDidNotStart $paths) {
            $lBack.ForeColor = [Drawing.Color]::Firebrick
            $lBack.Text = "DCS has run since the update, but gateway $($u.To) did not start in it. You can go back to $($u.From), and report it on the other page."
        }
    }
}
function Show-Announced {
    $a = $script:announced
    $newer = Test-Newer $a.Version $version
    $bUpdate.Enabled = $newer -and $a.Signed
    $lLatest.ForeColor = if ($newer -and -not $a.Signed) { [Drawing.Color]::Firebrick } else { [Drawing.SystemColors]::ControlText }
    $lLatest.Text = if (-not $newer) { 'You have the newest version.' }
    elseif ($a.Signed) { "New version: $($a.Version) ($([Math]::Round($a.Size / 1MB, 1)) MB), signed with the gateway's release key." }
    else { "Version $($a.Version) is listed, but its signature is missing or wrong. It will not be installed, and don't install it by hand either until the people who make the gateway say it is theirs." }
}
function Set-Working([bool]$on) {
    $script:working = $on
    foreach ($c in $bCheck, $bBack) { $c.Enabled = -not $on }
    $bCheck.Enabled = $haveRepo -and -not $on
    $bUpdate.Text = if ($on) { 'Cancel' } else { 'Update now' }
    $bUpdate.Enabled = $on -or ($script:announced -and $script:announced.Signed -and (Test-Newer $script:announced.Version $version))
    if (-not $on) { $bar.Value = 0; $bar.Style = 'Continuous' }
}
$pump = { [Windows.Forms.Application]::DoEvents() }

function Start-Check {
    $lLatest.Text = 'Checking...'; & $pump
    try { $script:announced = Get-Announcement $paths $PublicRepo; Show-Announced }
    catch { $script:announced = $null; $bUpdate.Enabled = $false; $lLatest.Text = "Could not check: $($_.Exception.Message)" }
}
function Start-Update {
    $a = $script:announced
    $script:cancel = $false
    Set-Working $true
    $tmp = New-TempFolder
    try {
        $zip = Join-Path $tmp "ArmaTAK-DCS-gateway-v$($a.Version).zip"
        $lStep.Text = 'Downloading...'
        Get-WebFile (Get-ReleaseUrl $PublicRepo $a.Version) $zip ([Math]::Min($a.Size, $MaxZipBytes)) {
            param($got)
            $bar.Value = [int][Math]::Min(100, 100 * $got / $a.Size)
            & $pump
            if ($script:cancel) { throw 'Cancelled. Nothing was changed.' }
        }
        while ($busy = Get-Busy) {
            $lStep.Text = "Downloaded. Waiting for $busy to close: quit DCS when you are done flying, and leave this window open. It installs by itself then."
            $bar.Style = 'Marquee'
            for ($i = 0; $i -lt 20; $i++) { Start-Sleep -Milliseconds 100; & $pump; if ($script:cancel) { throw 'Cancelled. Nothing was changed.' } }
        }
        $lStep.Text = 'Checking and installing. This takes up to a minute...'
        $bUpdate.Enabled = $false
        $bar.Style = 'Marquee'
        # only refresh a desktop shortcut that is still there
        $noShortcut = -not (Test-Path -LiteralPath (Join-Path ([Environment]::GetFolderPath('Desktop')) 'DCS - TGP stream.lnk'))
        Install-Update $paths $a $zip $noShortcut $pump
        $script:version = Get-InstalledVersion $paths
        $lVersion.Text = "Installed: gateway $version"
        $lStep.Text = "Gateway $version is installed. Start DCS to use it. If something is wrong with it, Go back brings back the version you had."
        Update-Status $paths ''
        Show-Announced
    }
    catch { $lStep.Text = "$($_.Exception.Message)" ; Add-UpdateLog $paths "window: $($_.Exception.Message)" }
    finally {
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
        Set-Working $false
        Show-Undo
    }
}
$bCheck.Add_Click({ Invoke-Safely { Start-Check } })
$bUpdate.Add_Click({ if ($script:working) { $script:cancel = $true } else { Invoke-Safely { Start-Update } } })
$bNotes.Add_Click({ Invoke-Safely { Start-Process "https://github.com/$PublicRepo/releases" } })
$cAuto.Add_Click({ Invoke-Safely { Set-Setting $paths 'auto_check' $cAuto.Checked } })
$bBack.Add_Click({ Invoke-Safely {
    $u = Get-UndoInfo $paths
    if ([Windows.Forms.MessageBox]::Show($form, "Go back from gateway $($u.To) to $($u.From)? Your settings stay as they are.", $title, 'OKCancel', 'Question') -ne 'OK') { return }
    $null = Undo-Update $paths
    $script:version = Get-InstalledVersion $paths
    $lVersion.Text = "Installed: gateway $version"
    $lStep.Text = "Gateway $version is back."
    if ($script:announced) { Show-Announced }
    Show-Undo
} })
$form.Add_FormClosing({
    param($s, $e)
    # Closing while files are being replaced would leave a half-installed gateway.
    if ($script:working -and -not $bUpdate.Enabled) { $e.Cancel = $true; return }
    $script:cancel = $true
})

Show-Undo
if ($Page -eq 'updates') { $tabs.SelectedTab = $pageUpdate }
if ($SelfTest) {
    $form.Show()
    foreach ($t in $pageReport, $pageUpdate) {
        $tabs.SelectedTab = $t
        $form.Refresh(); & $pump
        $b = New-Object Drawing.Bitmap $form.Width, $form.Height
        $form.DrawToBitmap($b, (New-Object Drawing.Rectangle 0, 0, $form.Width, $form.Height))
        $b.Save((Join-Path $SelfTest "$($t.Text -replace ' ', '-').png"))
    }
    $form.Close()
    return
}
$form.Add_Shown({ $form.Activate(); if ($Page -eq 'updates' -and $haveRepo -and -not $omm) { Invoke-Safely { Start-Check } } })
[void]$form.ShowDialog()
