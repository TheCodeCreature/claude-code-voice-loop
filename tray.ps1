<#
.SYNOPSIS
  Tray icon for the voice loop: shows what the mic is doing, next to Wi-Fi and battery.
.DESCRIPTION
  Reads %LOCALAPPDATA%\claude-voice\live.json (written by voice-loop.ps1 and listen.ps1, see
  status.ps1) a few times a second and changes the icon and tooltip:
    ready (grey mic), speaking (speaker), speak-only round (speaker with x), listening (blue)
    holding (amber), transcribing (blue ring), mic off (slashed mic)
  It only reads that file, so if the tray app crashes or is closed, recording is unaffected.
  A writer that died mid-round (Esc, crash, timeout) is treated as ready.

  Click the icon for the teleprompter flyout (flyout.cs): state, mic level, silence countdown and
  the transcript as it's recognised. It also pops up by itself while you talk, without taking
  focus, and hides once the round ends. Right-click for the menu: mic off/on, speak replies
  on/off, teleprompter pop-up on/off, open the log, test mic levels, exit. One copy runs at a time.

  It is also the installer (install.ps1). The first time it runs it adds the Stop hook to Claude
  Code's settings.json and registers itself to start at sign-in ("Start at sign-in" in the menu
  turns that off). Later starts offer to re-add the hook if it's gone, and say which speech tools
  are missing. The hook itself (voice-loop.ps1) restarts the tray, with -NoSetup, when it finds it
  not running. Errors that would stop the tray go to the voice log.

  Start it with tray.cmd (no console window). -RenderIcons / -RenderFlyout -OutDir <folder> save
  the state icons or the flyout's states as PNGs instead, to check the drawing.
#>
param([switch]$RenderIcons, [switch]$RenderFlyout, [string]$OutDir, [int]$Size = 32, [switch]$NoSetup)
$ErrorActionPreference = 'Stop'
$logFile = Join-Path $env:TEMP 'claude-voice.log'
function Write-TrayLog([string]$msg) {
    try { Add-Content -LiteralPath $logFile -Value ("{0:HH:mm:ss.fff} tray: {1}" -f (Get-Date), $msg) -Encoding UTF8 } catch {}
}
# A hidden window has nowhere to show an error, so anything that would stop the tray is logged.
trap { Write-TrayLog "stopped by error: $_ (line $($_.InvocationInfo.ScriptLineNumber))"; break }
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$root = $PSScriptRoot
. (Join-Path $root 'status.ps1')
. (Join-Path $root 'install.ps1')
$micOffFlag = Join-Path $VoiceStateDir 'mic-off'
$speakOffFlag = Join-Path $VoiceStateDir 'speak-off'
$prompterOffFlag = Join-Path $VoiceStateDir 'prompter-off'
$setupDoneFlag = Join-Path $VoiceStateDir 'setup-done'

# The flyout is C# (flyout.cs), compiled once into vendor\ and reused. The file name carries a
# hash of the source, so an edited flyout.cs compiles afresh.
$src = Join-Path $root 'flyout.cs'
$hash = (Get-FileHash -LiteralPath $src -Algorithm SHA256).Hash.Substring(0, 10)
$flyDll = Join-Path $root "vendor\VoiceFlyout-$hash.dll"
if (-not ('VoiceFlyout' -as [type])) {
    if (-not (Test-Path -LiteralPath $flyDll)) {
        New-Item -ItemType Directory -Force (Split-Path $flyDll) | Out-Null
        Add-Type -TypeDefinition ([IO.File]::ReadAllText($src)) -ReferencedAssemblies System.Windows.Forms, System.Drawing -OutputAssembly $flyDll
    }
    Add-Type -Path $flyDll
}

if ($RenderFlyout) {
    if (-not $OutDir) { $OutDir = Join-Path $env:TEMP 'voice-tray-flyout' }
    New-Item -ItemType Directory -Force $OutDir | Out-Null
    $f = New-Object VoiceFlyout 1.0
    $wave = 0.1, 0.3, 0.6, 0.9, 0.5, 0.7, 1.0, 0.4, 0.2, 0.6, 0.9, 0.8, 0.3, 0.5, 0.8, 1.0, 0.7, 0.4, 0.2, 0.5, 0.8, 0.6, 0.3, 0.1, 0.3, 0.6, 0.4, 0.7, 0.9, 0.5, 0.3, 0.1, 0.4, 0.8, 0.6, 0.9, 0.7, 0.3, 0.5, 0.8
    $samples = @(
        @('listening', 1.6, 2, 'Okay, for the release notes,', 'pull the three tickets we closed today and group them by repo', '', 'pull the three tickets we close to day and group'),
        @('holding', 21.4, 30, 'Okay, for the release notes, pull the three tickets we closed today and group them by repo.', 'Hold on.', ''),
        @('transcribing', -1, 0, 'Okay, for the release notes, pull the three tickets we closed today and group them by repo.', 'Then draft the summary. Send it.', ''),
        @('sent', -1, 0, 'Okay, for the release notes, pull the three tickets we closed today and group them by repo. Then draft the summary.', '', 'send it'),
        @('discarded', -1, 0, 'Push the branch and open the PR. Actually, never mind.', '', 'never mind'),
        @('idle', -1, 0, '', '', '')
    )
    foreach ($smp in $samples) {
        $live = $smp[0] -in 'listening', 'holding'
        if ($smp.Count -gt 6) { $f.SetState($smp[0], 0, $smp[1], $smp[2], $smp[3], $smp[6], '') }   # earlier preview, so the render shows corrections
        foreach ($l in $wave) { $f.SetState($smp[0], $(if ($smp[0] -eq 'holding') { $l * 0.15 } elseif ($live) { $l } else { 0 }), $smp[1], $smp[2], $smp[3], $smp[4], $smp[5]) }
        $f.SavePng((Join-Path $OutDir "$($smp[0]).png"))
    }
    "Saved $($samples.Count) flyout states to $OutDir"; return
}

# ---------- Icons: drawn on a 32x32 grid, scaled to $px ----------
function Get-Capsule([float]$x, [float]$y, [float]$w, [float]$h) {
    $p = New-Object Drawing.Drawing2D.GraphicsPath
    $p.AddArc($x, $y, $w, $w, 180, 180)
    $p.AddLine($x + $w, $y + $w / 2, $x + $w, $y + $h - $w / 2)
    $p.AddArc($x, $y + $h - $w, $w, $w, 0, 180)
    $p.CloseFigure(); $p
}
function New-StateBitmap([string]$kind, [int]$px = 32) {
    $bmp = New-Object Drawing.Bitmap $px, $px
    $g = [Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = 'AntiAlias'; $g.Clear([Drawing.Color]::Transparent)
    $g.ScaleTransform($px / 32.0, $px / 32.0)
    $col = { param($hex) [Drawing.ColorTranslator]::FromHtml($hex) }
    $pen = { param($hex, $w) $p = New-Object Drawing.Pen (& $col $hex), $w; $p.StartCap = 'Round'; $p.EndCap = 'Round'; $p }
    $brush = { param($hex) New-Object Drawing.SolidBrush (& $col $hex) }
    switch ($kind) {
        { $_ -in 'idle', 'off' } {
            $c = if ($kind -eq 'off') { '#FF8A80' } else { '#B4B4B4' }
            $p = & $pen $c 2.4
            $g.DrawPath($p, (Get-Capsule 11.5 3 9 15))
            $g.DrawArc($p, 6.5, 8, 19, 15, 0, 180)
            $g.DrawLine($p, 16, 23, 16, 28)
            if ($kind -eq 'off') { $g.DrawLine((& $pen $c 2.6), 4, 4, 28, 28) }
        }
        'listening' {
            $g.FillEllipse((& $brush '#4CC2FF'), 0, 0, 31, 31)
            $dark = '#0B2533'
            $g.FillPath((& $brush $dark), (Get-Capsule 12.5 5.5 7 12))
            $p = & $pen $dark 2.2
            $g.DrawArc($p, 9, 10, 14, 11, 0, 180)
            $g.DrawLine($p, 16, 21, 16, 25)
        }
        'holding' {
            $g.FillEllipse((& $brush '#FFB02E'), 0, 0, 31, 31)
            $b = & $brush '#2E1C00'
            $g.FillRectangle($b, 10, 8.5, 4, 14); $g.FillRectangle($b, 18, 8.5, 4, 14)
        }
        'transcribing' {
            $g.DrawEllipse((& $pen '#4CC2FF' 2.4), 2, 2, 27, 27)
            $b = & $brush '#4CC2FF'
            foreach ($x in 9.5, 16, 22.5) { $g.FillEllipse($b, $x - 2.4, 13.6, 4.8, 4.8) }
        }
        { $_ -in 'speaking', 'closing' } {
            $w = '#F3F3F3'
            $pts = [Drawing.PointF[]]@((New-Object Drawing.PointF 3, 12), (New-Object Drawing.PointF 8.5, 12),
                (New-Object Drawing.PointF 15, 6.5), (New-Object Drawing.PointF 15, 25.5),
                (New-Object Drawing.PointF 8.5, 20), (New-Object Drawing.PointF 3, 20))
            $g.FillPolygon((& $brush $w), $pts)
            $p = & $pen $w 2.2
            if ($kind -eq 'speaking') {
                $g.DrawArc($p, 12, 10, 8, 12, -60, 120)
                $g.DrawArc($p, 12, 5.5, 15, 21, -60, 120)
            } else {
                $g.DrawLine($p, 20, 12, 27, 19); $g.DrawLine($p, 27, 12, 20, 19)
            }
        }
    }
    $g.Dispose(); $bmp
}
$kinds = 'idle', 'off', 'speaking', 'closing', 'listening', 'holding', 'transcribing'

if ($RenderIcons) {
    if (-not $OutDir) { $OutDir = Join-Path $env:TEMP 'voice-tray-icons' }
    New-Item -ItemType Directory -Force $OutDir | Out-Null
    foreach ($k in $kinds) { $b = New-StateBitmap $k $Size; $b.Save((Join-Path $OutDir "$k.png"), [Drawing.Imaging.ImageFormat]::Png); $b.Dispose() }
    "Saved $($kinds.Count) icons to $OutDir"; return
}

# ---------- One copy at a time ----------
$created = $false
$single = New-Object Threading.Mutex($true, 'Local\ClaudeVoiceTray', [ref]$created)
if (-not $created) { return }
Write-TrayLog $(if ($NoSetup) { 'started by the hook' } else { 'started' })

$scale = [VoiceFlyout]::MakeDpiAware()   # before any window: sharp text on scaled displays
$icons = @{}
foreach ($k in $kinds) { $icons[$k] = [Drawing.Icon]::FromHandle((New-StateBitmap $k 32).GetHicon()) }

# ---------- Reading the live state ----------
$script:lastStatusText = ''; $script:lastStatus = $null
function Get-TrayView {
    $state = 'idle'; $left = -1; $s = $null
    try {
        if (Test-Path -LiteralPath $VoiceStatusFile) {
            $raw = [IO.File]::ReadAllText($VoiceStatusFile)
            if ($raw -ne $script:lastStatusText) { $script:lastStatus = $raw | ConvertFrom-Json; $script:lastStatusText = $raw }
            $s = $script:lastStatus
            $state = $s.state; $left = [double]$s.left
            if ($state -ne 'idle') {
                $age = ((Get-Date) - [datetime]$s.updated).TotalSeconds
                if ($state -in 'sent', 'discarded') {
                    # Written by the hook as it exits: show the outcome for a few seconds.
                    if ($age -gt 4) { $state = 'idle' }
                } else {
                    $alive = [bool](Get-Process -Id $s.pid -ErrorAction SilentlyContinue)
                    # listening/holding refresh every ~120 ms; anything older means the writer stopped.
                    if (-not $alive -or ($state -in 'listening', 'holding' -and $age -gt 3)) { $state = 'idle' }
                }
            }
        }
    } catch { $s = $null }   # half-written file: keep going with idle this tick
    $micOff = Test-Path -LiteralPath $micOffFlag
    $muted = Test-Path -LiteralPath $speakOffFlag
    if ($state -eq 'idle' -and $micOff) { $state = 'off' }
    $secs = [Math]::Ceiling([Math]::Max(0, $left))
    $tip = switch ($state) {
        'idle'         { if ($muted) { 'Voice loop: replies muted' } else { 'Voice loop: ready' } }
        'off'          { 'Voice loop: mic off (click to turn on)' }
        'speaking'     { "Voice loop: reading Claude's reply" }
        'closing'      { 'Voice loop: reading reply, mic stays shut' }
        'listening'    { "Voice loop: listening, closes in $secs s" }
        'holding'      { "Voice loop: holding, closes in $secs s" }
        'transcribing' { 'Voice loop: transcribing your reply' }
        'sent'         { 'Voice loop: sent to Claude' }
        'discarded'    { 'Voice loop: nothing sent' }
        default        { 'Voice loop' }
    }
    if ($tip.Length -gt 63) { $tip = $tip.Substring(0, 63) }   # NotifyIcon.Text limit
    $live = $s -and $state -eq $s.state
    [pscustomobject]@{
        State = $state; Kind = $(if ($icons.ContainsKey($state)) { $state } else { 'idle' }); Tip = $tip; MicOff = $micOff; Muted = $muted
        Level = $(if ($live) { [double]$s.level } else { 0 }); Left = $left; Max = $(if ($live -and $s.max) { [double]$s.max } else { 0 })
        Text = $(if ($live) { [string]$s.text } else { '' }); Last = $(if ($live) { [string]$s.last } else { '' }); Phrase = $(if ($live) { [string]$s.phrase } else { '' })
    }
}

function Start-Hidden([string]$script, [switch]$Visible) {
    $argLine = "-NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $root $script)`""
    if ($Visible) { Start-Process powershell -ArgumentList "-NoExit $argLine" }
    else { Start-Process powershell -WindowStyle Hidden -ArgumentList $argLine }
}

# ---------- Tray icon and menu ----------
$notify = New-Object Windows.Forms.NotifyIcon
$notify.Icon = $icons['idle']; $notify.Text = 'Voice loop'; $notify.Visible = $true

$menu = New-Object Windows.Forms.ContextMenuStrip
$miMic = $menu.Items.Add('Turn mic off')
$miSpeak = New-Object Windows.Forms.ToolStripMenuItem 'Speak replies'; [void]$menu.Items.Add($miSpeak)
$miPrompter = New-Object Windows.Forms.ToolStripMenuItem 'Show teleprompter while I talk'; [void]$menu.Items.Add($miPrompter)
[void]$menu.Items.Add((New-Object Windows.Forms.ToolStripSeparator))
$miLog = $menu.Items.Add('Open voice log')
$miLevels = $menu.Items.Add('Test mic levels')
[void]$menu.Items.Add((New-Object Windows.Forms.ToolStripSeparator))
$miAutostart = New-Object Windows.Forms.ToolStripMenuItem 'Start at sign-in'; [void]$menu.Items.Add($miAutostart)
$miHook = $menu.Items.Add('Add the Claude Code hook')
[void]$menu.Items.Add((New-Object Windows.Forms.ToolStripSeparator))
$miExit = $menu.Items.Add('Exit tray icon')
$notify.ContextMenuStrip = $menu

$menu.add_Opening({
    $v = Get-TrayView
    $miMic.Text = if ($v.MicOff) { 'Turn mic on' } else { 'Turn mic off   (Ctrl+Alt+M)' }
    $miSpeak.Checked = -not $v.Muted
    $miPrompter.Checked = -not (Test-Path -LiteralPath $prompterOffFlag)
    $miAutostart.Checked = Test-VoiceAutostart
    $miHook.Visible = -not (Test-VoiceHook)
})
$miAutostart.add_Click({
    $on = -not (Test-VoiceAutostart)
    if (Set-VoiceAutostart $root $on) { Write-TrayLog "start at sign-in: $(if ($on) { 'on' } else { 'off' })" }
})
function Add-HookFromTray {
    $r = Install-VoiceHook $root
    Write-TrayLog "Claude Code hook: $r"
    $msg = switch -Wildcard ($r) {
        'added'   { 'Added to Claude Code. New Claude sessions will speak and listen.' }
        'present' { 'Claude Code already has the hook.' }
        default   { "Couldn't add it: $r" }
    }
    $notify.ShowBalloonTip(6000, 'Voice loop hook', $msg, $(if ($r -like 'failed*') { 'Warning' } else { 'Info' }))
}
$miHook.add_Click({ Add-HookFromTray })
$miPrompter.add_Click({
    if (Test-Path -LiteralPath $prompterOffFlag) { Remove-Item -LiteralPath $prompterOffFlag -ErrorAction SilentlyContinue }
    else { New-Item -ItemType Directory -Force $VoiceStateDir | Out-Null; Set-Content -LiteralPath $prompterOffFlag -Value (Get-Date -Format o) }
})
$miMic.add_Click({ if (Test-Path -LiteralPath $micOffFlag) { Start-Hidden 'mic-on.ps1' } else { Start-Hidden 'mic-off.ps1' } })
$miSpeak.add_Click({
    if (Test-Path -LiteralPath $speakOffFlag) { Remove-Item -LiteralPath $speakOffFlag -ErrorAction SilentlyContinue }
    else { New-Item -ItemType Directory -Force $VoiceStateDir | Out-Null; Set-Content -LiteralPath $speakOffFlag -Value (Get-Date -Format o) }
})
$miLog.add_Click({ if (Test-Path -LiteralPath $logFile) { Start-Process notepad.exe -ArgumentList "`"$logFile`"" } })
$miLevels.add_Click({ Start-Hidden 'mic-levels.ps1' -Visible })
$miExit.add_Click({ $timer.Stop(); $flyout.Close(); $notify.Visible = $false; [Windows.Forms.Application]::Exit() })

# Left click toggles the teleprompter flyout. Clicking the icon moves focus off the flyout, which
# hides it a moment before this runs: a flyout hidden in the last half second stays hidden.
$flyout = New-Object VoiceFlyout $scale
$notify.add_MouseUp({ param($s, $e)
    if ($e.Button -ne 'Left') { return }
    if ($flyout.Visible -and -not $flyout.AutoShown) { $flyout.Hide() }
    elseif (((Get-Date) - $flyout.HiddenAt).TotalMilliseconds -gt 500) { $flyout.ShowManual() }
    else { $flyout.AutoShown = $false }
})

# Each tick: icon and tooltip, flyout contents, and the flyout's own pop-up. It opens by itself
# (without focus) when the mic opens and hides itself a few seconds after the round ends, unless
# it was opened by a click or the pop-up is switched off.
$script:lastKind = ''; $script:lastTip = ''; $script:lastState = 'idle'
$timer = New-Object Windows.Forms.Timer
$timer.Interval = 150
$timer.add_Tick({
    try {
        $v = Get-TrayView
        if ($v.Kind -ne $script:lastKind) { $notify.Icon = $icons[$v.Kind]; $script:lastKind = $v.Kind }
        if ($v.Tip -ne $script:lastTip) { $notify.Text = $v.Tip; $script:lastTip = $v.Tip }
        $flyout.SetState($v.State, $v.Level, $v.Left, $v.Max, $v.Text, $v.Last, $v.Phrase)
        $active = $v.State -in 'listening', 'holding', 'transcribing', 'sent', 'discarded'
        if ($active -and -not $flyout.Visible -and $script:lastState -notin 'listening', 'holding', 'transcribing', 'sent', 'discarded' -and
            -not (Test-Path -LiteralPath $prompterOffFlag)) { $flyout.ShowAuto() }
        if (-not $active -and $flyout.Visible -and $flyout.AutoShown) { $flyout.Hide() }
        $script:lastState = $v.State
    } catch {
        # Keep running, but leave a trace. Log each distinct error once, not every 150 ms.
        if ("$_" -ne $script:lastTickError) { $script:lastTickError = "$_"; Write-TrayLog "tick error: $_" }
    }
})
$script:lastTickError = ''
$timer.Start()

# ---------- Self-setup ----------
# First run (tray.cmd, not the hook): add the hook and turn on start at sign-in. After that, the
# menu owns both, so turning either off sticks. A tray the hook started (-NoSetup) changes nothing.
if (-not $NoSetup) {
    if (-not (Test-Path -LiteralPath $setupDoneFlag)) {
        $hookResult = Install-VoiceHook $root
        $autoOk = Set-VoiceAutostart $root $true
        Write-TrayLog "first-run setup: hook $hookResult, start at sign-in $(if ($autoOk) { 'on' } else { 'failed' })"
        if ($hookResult -notlike 'failed*' -and $autoOk) {
            New-Item -ItemType Directory -Force $VoiceStateDir | Out-Null
            Set-Content -LiteralPath $setupDoneFlag -Value (Get-Date -Format o)
            $notify.ShowBalloonTip(6000, 'Voice loop is set up',
                "Claude Code hook: $hookResult. Starts at sign-in. Drag this icon onto the taskbar to keep it in view.", 'Info')
        } else {
            $notify.ShowBalloonTip(8000, 'Voice loop setup incomplete', "Hook: $hookResult. Start at sign-in: $(if ($autoOk) { 'on' } else { 'failed' }). See the voice log.", 'Warning')
        }
    } elseif (-not (Test-VoiceHook)) {
        $notify.ShowBalloonTip(8000, 'Claude Code hook missing', 'Claude replies will not be spoken. Right-click the icon and choose "Add the Claude Code hook".', 'Warning')
    }
    $missing = @(Get-VoiceMissing $root)
    if ($missing.Count) {
        Write-TrayLog ("missing: " + ($missing -join ' | '))
        $notify.ShowBalloonTip(8000, 'Voice loop: speech tools missing', (($missing | ForEach-Object { ($_ -split ':')[0] }) -join ', ') + '. See the voice log or run setup.ps1.', 'Warning')
    }
}

try { [Windows.Forms.Application]::Run() }
catch { Write-TrayLog "stopped by error: $_"; throw }
finally { Write-TrayLog 'exited'; $notify.Visible = $false; $notify.Dispose(); $single.ReleaseMutex() }
