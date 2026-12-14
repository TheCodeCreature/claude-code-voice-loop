# Live status for the tray icon and teleprompter (tray.ps1). The hook and the listener write it;
# the tray only reads it. %LOCALAPPDATA%\claude-voice\live.json holds one small JSON object:
#   state    idle | speaking | closing | listening | holding | transcribing | sent | discarded
#   level    0..1, the mic's loudness (listening and holding only)
#   left     seconds until silence closes the mic, or -1 when not counting
#   max      the full silence limit those seconds count down from (for the countdown bar)
#   text     transcript so far, before the newest piece (listener), or the final text (sent/discarded)
#   last     the newest transcribed piece, shown brightest in the teleprompter
#   phrase   the voice phrase that ended the round (send it, never mind, all done...), if any
#   pid      the writer's process id; the tray treats a dead writer as idle (Esc, crash, timeout)
#   updated  when it was written; sent/discarded show for a few seconds after this
# Writing never throws: a failed write only means the icon lags for a moment.
$VoiceStateDir = Join-Path $env:LOCALAPPDATA 'claude-voice'
$VoiceStatusFile = Join-Path $VoiceStateDir 'live.json'

# A string as a JSON literal, quotes included. Callers cache it, since text changes far less
# often than the ~120 ms status writes.
function ConvertTo-VoiceJson([string]$s) { if (-not $s) { return '""' }; ConvertTo-Json -InputObject $s -Compress }

function Set-VoiceStatus([string]$State, [double]$Level = 0, [double]$Left = -1, [double]$Max = 0,
                         [string]$TextJson = '""', [string]$LastJson = '""', [string]$Phrase = '') {
    try {
        if (-not (Test-Path -LiteralPath $VoiceStateDir)) { New-Item -ItemType Directory -Force $VoiceStateDir | Out-Null }
        $inv = [Globalization.CultureInfo]::InvariantCulture
        $json = '{{"state":"{0}","level":{1},"left":{2},"max":{3},"text":{4},"last":{5},"phrase":{6},"pid":{7},"updated":"{8}"}}' -f $State,
            ([Math]::Round([Math]::Min([Math]::Max($Level, 0), 1), 2)).ToString($inv),
            ([Math]::Round($Left, 1)).ToString($inv), ([Math]::Round($Max, 1)).ToString($inv),
            $TextJson, $LastJson, (ConvertTo-VoiceJson $Phrase), $PID, (Get-Date).ToString('o')
        [IO.File]::WriteAllText($VoiceStatusFile, $json)
    } catch {}
}
