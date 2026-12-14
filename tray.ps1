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

  Click or right-click for the menu: mic off/on, speak replies on/off, open the log, test mic
  levels, exit. One copy runs at a time.

  Start it with tray.cmd (no console window). -RenderIcons -OutDir <folder> saves the state
  icons as PNGs instead, to check the drawing.
#>
param([switch]$RenderIcons, [string]$OutDir, [int]$Size = 32)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$root = $PSScriptRoot
. (Join-Path $root 'status.ps1')
$micOffFlag = Join-Path $VoiceStateDir 'mic-off'
$speakOffFlag = Join-Path $VoiceStateDir 'speak-off'
$logFile = Join-Path $env:TEMP 'claude-voice.log'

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

$icons = @{}
foreach ($k in $kinds) { $icons[$k] = [Drawing.Icon]::FromHandle((New-StateBitmap $k 32).GetHicon()) }

# ---------- Reading the live state ----------
function Get-TrayView {
    $state = 'idle'; $left = -1
    try {
        if (Test-Path -LiteralPath $VoiceStatusFile) {
            $s = [IO.File]::ReadAllText($VoiceStatusFile) | ConvertFrom-Json
            $state = $s.state; $left = [double]$s.left
            if ($state -ne 'idle') {
                $alive = [bool](Get-Process -Id $s.pid -ErrorAction SilentlyContinue)
                $age = ((Get-Date) - [datetime]$s.updated).TotalSeconds
                # listening/holding refresh every ~120 ms; anything older means the writer stopped.
                if (-not $alive -or ($state -in 'listening', 'holding' -and $age -gt 3)) { $state = 'idle' }
            }
        }
    } catch { }   # half-written file: keep going with idle this tick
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
        default        { 'Voice loop' }
    }
    if ($tip.Length -gt 63) { $tip = $tip.Substring(0, 63) }   # NotifyIcon.Text limit
    [pscustomobject]@{ Kind = $(if ($icons.ContainsKey($state)) { $state } else { 'idle' }); Tip = $tip; MicOff = $micOff; Muted = $muted }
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
[void]$menu.Items.Add((New-Object Windows.Forms.ToolStripSeparator))
$miLog = $menu.Items.Add('Open voice log')
$miLevels = $menu.Items.Add('Test mic levels')
[void]$menu.Items.Add((New-Object Windows.Forms.ToolStripSeparator))
$miExit = $menu.Items.Add('Exit tray icon')
$notify.ContextMenuStrip = $menu

$menu.add_Opening({
    $v = Get-TrayView
    $miMic.Text = if ($v.MicOff) { 'Turn mic on' } else { 'Turn mic off   (Ctrl+Alt+M)' }
    $miSpeak.Checked = -not $v.Muted
})
$miMic.add_Click({ if (Test-Path -LiteralPath $micOffFlag) { Start-Hidden 'mic-on.ps1' } else { Start-Hidden 'mic-off.ps1' } })
$miSpeak.add_Click({
    if (Test-Path -LiteralPath $speakOffFlag) { Remove-Item -LiteralPath $speakOffFlag -ErrorAction SilentlyContinue }
    else { New-Item -ItemType Directory -Force $VoiceStateDir | Out-Null; Set-Content -LiteralPath $speakOffFlag -Value (Get-Date -Format o) }
})
$miLog.add_Click({ if (Test-Path -LiteralPath $logFile) { Start-Process notepad.exe -ArgumentList "`"$logFile`"" } })
$miLevels.add_Click({ Start-Hidden 'mic-levels.ps1' -Visible })
$miExit.add_Click({ $timer.Stop(); $notify.Visible = $false; [Windows.Forms.Application]::Exit() })

# Left click opens the same menu (the teleprompter flyout comes in phase 2).
$showMenu = [Windows.Forms.NotifyIcon].GetMethod('ShowContextMenu', [Reflection.BindingFlags]'Instance,NonPublic')
$notify.add_MouseUp({ param($s, $e) if ($e.Button -eq 'Left') { $showMenu.Invoke($notify, $null) } })

$script:lastKind = ''; $script:lastTip = ''
$timer = New-Object Windows.Forms.Timer
$timer.Interval = 150
$timer.add_Tick({
    try {
        $v = Get-TrayView
        if ($v.Kind -ne $script:lastKind) { $notify.Icon = $icons[$v.Kind]; $script:lastKind = $v.Kind }
        if ($v.Tip -ne $script:lastTip) { $notify.Text = $v.Tip; $script:lastTip = $v.Tip }
    } catch { }
})
$timer.Start()

try { [Windows.Forms.Application]::Run() }
finally { $notify.Visible = $false; $notify.Dispose(); $single.ReleaseMutex() }
