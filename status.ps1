# Live status for the tray icon (tray.ps1). The hook and the listener write it; the tray only reads it.
# %LOCALAPPDATA%\claude-voice\live.json holds one small JSON object:
#   state    idle | speaking | closing | listening | holding | transcribing
#   level    0..1, the mic's loudness (listening and holding only)
#   left     seconds until silence closes the mic, or -1 when not counting
#   pid      the writer's process id; the tray treats a dead writer as idle (Esc, crash, timeout)
#   updated  when it was written
# Writing never throws: a failed write only means the icon lags for a moment.
$VoiceStateDir = Join-Path $env:LOCALAPPDATA 'claude-voice'
$VoiceStatusFile = Join-Path $VoiceStateDir 'live.json'

function Set-VoiceStatus([string]$State, [double]$Level = 0, [double]$Left = -1) {
    try {
        if (-not (Test-Path -LiteralPath $VoiceStateDir)) { New-Item -ItemType Directory -Force $VoiceStateDir | Out-Null }
        $inv = [Globalization.CultureInfo]::InvariantCulture
        $json = '{{"state":"{0}","level":{1},"left":{2},"pid":{3},"updated":"{4}"}}' -f $State,
            ([Math]::Round([Math]::Min([Math]::Max($Level, 0), 1), 2)).ToString($inv),
            ([Math]::Round($Left, 1)).ToString($inv), $PID, (Get-Date).ToString('o')
        [IO.File]::WriteAllText($VoiceStatusFile, $json)
    } catch {}
}
