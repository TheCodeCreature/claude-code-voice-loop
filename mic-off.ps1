<#
.SYNOPSIS
  Kill switch: close any open Claude voice recording now and keep the mic off until mic-on.
.DESCRIPTION
  1. Sets %LOCALAPPDATA%\claude-voice\mic-off, so listen.ps1 won't open the mic again
     (Claude's replies are still spoken).
  2. Kills every ffmpeg recording that listen.ps1 or mic-levels.ps1 started (DirectShow input).
  3. Asks Windows which desktop apps are using a microphone right now and reports them,
     so you can see that ffmpeg is no longer on the list.
  Hotkey: Ctrl+Alt+M (Start menu shortcut "Claude Mic Off").
#>
$dir = Join-Path $env:LOCALAPPDATA 'claude-voice'
New-Item -ItemType Directory -Force $dir | Out-Null
Set-Content -LiteralPath (Join-Path $dir 'mic-off') -Value (Get-Date -Format o) -Encoding UTF8

$recorders = @(Get-CimInstance Win32_Process -Filter "Name='ffmpeg.exe'" | Where-Object { $_.CommandLine -match '-f dshow' })
foreach ($p in $recorders) { Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue }
Start-Sleep -Milliseconds 300

# Windows privacy store: LastUsedTimeStop = 0 means the app is using the mic right now.
$store = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\microphone\NonPackaged'
$inUse = @()
if (Test-Path $store) {
    $inUse = @(Get-ChildItem $store | Where-Object { (Get-ItemProperty $_.PSPath).LastUsedTimeStop -eq 0 } |
        ForEach-Object { Split-Path ($_.PSChildName -replace '#', '\') -Leaf })
}

"Mic off. Stopped $($recorders.Count) recording process(es). Run mic-on to listen again."
if ($inUse | Where-Object { $_ -match 'ffmpeg' }) { "WARNING: Windows still lists ffmpeg as using the mic." }
if ($inUse.Count) { "Other apps using a mic right now: $($inUse -join ', ')" } else { "Windows reports no desktop app using a mic." }
[Console]::Beep(440, 120); [Console]::Beep(330, 200)
