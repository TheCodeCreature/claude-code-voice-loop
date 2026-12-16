<#
.SYNOPSIS
  Stop hook: speak Claude's "Spoken:" line with Piper, then listen for the user's spoken reply.
.DESCRIPTION
  1. Reads the Stop hook JSON on stdin and finds the last "Spoken:" line of Claude's
     final reply (rule/spoken-summary.md makes Claude write one).
  2. Plays it with speak.ps1 (Piper) from this folder.
  3. Beeps, opens the mic (listen.ps1 in this folder) for a few seconds,
     and transcribes any speech locally with whisper.cpp.
  4. If the user spoke, prints {"decision":"block","reason":...} so Claude continues with
     his words; silence or "never mind" ends the loop and the session goes idle. A closing
     phrase ("all done", "that's all"...) sends what came before it and sets a one-shot
     close-round flag, so the next reply is spoken but the mic stays shut.

  CLAUDE_SPEAK=0   mute everything (no speech, no mic)
  CLAUDE_LISTEN=0  speak only, never open the mic
  CLAUDE_TRAY=0    don't restart the tray icon when it isn't running
  CLAUDE_MIC       DirectShow mic name (default: whichever mic Windows has as default; if it
                   won't open, listen.ps1 falls back to the best mic present)
#>
$ErrorActionPreference = 'Stop'

# Bring the tray back if it isn't running (crash, exit, sleep, never started). It holds the
# 'Local\ClaudeVoiceTray' mutex while it runs, so the check is one handle lookup. This comes before
# the mute checks below, so the tray's "Speak replies" switch is always there to turn speech back on.
if ($env:CLAUDE_TRAY -ne '0') {
    try {
        $trayMutex = $null
        if ([Threading.Mutex]::TryOpenExisting('Local\ClaudeVoiceTray', [ref]$trayMutex)) { $trayMutex.Dispose() }
        else {
            Start-Process powershell.exe -WindowStyle Hidden -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}" -NoSetup' -f (Join-Path $PSScriptRoot 'tray.ps1'))
        }
    } catch {}
}

if ($env:CLAUDE_SPEAK -eq '0') { exit 0 }
# The tray menu's "Speak replies" switch: this flag mutes everything, like CLAUDE_SPEAK=0.
if (Test-Path -LiteralPath (Join-Path $env:LOCALAPPDATA 'claude-voice\speak-off')) { exit 0 }

$logFile = Join-Path $env:TEMP 'claude-voice.log'
function Write-VoiceLog([string]$msg) {
    try { Add-Content -LiteralPath $logFile -Value ("{0:HH:mm:ss.fff} {1}" -f (Get-Date), $msg) -Encoding UTF8 } catch {}
}
trap { Write-VoiceLog "ERROR: $_"; exit 0 }

[Console]::InputEncoding = [System.Text.Encoding]::UTF8
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$stdin = [Console]::In.ReadToEnd()
if (-not $stdin.Trim()) { Write-VoiceLog 'start: empty stdin'; exit 0 }
$payload = $stdin | ConvertFrom-Json

# Newer Claude Code versions hand over the final text directly; otherwise read the transcript.
$text = $payload.last_assistant_message
if (-not $text -and $payload.transcript_path -and (Test-Path -LiteralPath $payload.transcript_path)) {
    $lines = @(Get-Content -LiteralPath $payload.transcript_path -Tail 300 -Encoding UTF8)   # @(): one line would come back as a string
    for ($i = $lines.Count - 1; $i -ge 0 -and -not $text; $i--) {
        try { $entry = $lines[$i].TrimStart([char]0xFEFF) | ConvertFrom-Json } catch { continue }
        if ($entry.type -ne 'assistant') { continue }
        $parts = @($entry.message.content | Where-Object { $_.type -eq 'text' } | ForEach-Object { $_.text })
        if ($parts.Count) { $text = $parts -join "`n" }
    }
}
if (-not $text) { Write-VoiceLog 'start: no assistant text found'; exit 0 }

$spoken = $null
foreach ($line in ($text -split "`r?`n")) {
    if ($line -match '^\s*(?:\*\*)?Spoken:(?:\*\*)?\s*(.+)$') { $spoken = $Matches[1] }
}
if (-not $spoken) { Write-VoiceLog 'start: no Spoken: line'; exit 0 }   # no spoken line: stay silent and don't open the mic

$speak  = Join-Path $PSScriptRoot 'speak.ps1'
$listen = Join-Path $PSScriptRoot 'listen.ps1'
. (Join-Path $PSScriptRoot 'phrases.ps1')
. (Join-Path $PSScriptRoot 'status.ps1')   # live state for the tray icon
$flagDir = Join-Path $env:LOCALAPPDATA 'claude-voice'

# A closing phrase ("all done", "that's all"...) last round: speak this reply, but don't reopen the mic.
# The flag holds the session id, so another session's reply doesn't use it up.
$closeFlag = Join-Path $flagDir 'close-round'
$closing = $false
if (Test-Path -LiteralPath $closeFlag) {
    $flagSession = (Get-Content -LiteralPath $closeFlag -Raw -Encoding UTF8).Trim()
    if ($flagSession -eq [string]$payload.session_id) {
        Remove-Item -LiteralPath $closeFlag -ErrorAction SilentlyContinue
        $closing = $true
        Write-VoiceLog 'close-round flag: speaking only, mic stays shut'
    }
}

# One voice at a time across sessions.
$mutex = New-Object System.Threading.Mutex($false, 'Global\ClaudeSpeakSummary')
$heard = $null
try {
    [void]$mutex.WaitOne(120000)
    Write-VoiceLog "speak: $spoken"
    Set-VoiceStatus $(if ($closing) { 'closing' } else { 'speaking' })
    if (Test-Path -LiteralPath $speak) { & $speak $spoken.Trim() | Out-Null }
    if (-not $closing -and $env:CLAUDE_LISTEN -ne '0' -and (Test-Path -LiteralPath $listen)) {
        Write-VoiceLog 'listen: mic open'
        $heard = (& $listen -Beep -WaitSeconds 10 -PauseSeconds 5 -LongPauseSeconds 5 -DictationAfter 5 -MaxSeconds 300 -LogFile $logFile) -join ' '
        Write-VoiceLog "listen: heard [$heard]"
    }
} finally {
    Set-VoiceStatus 'idle'
    $mutex.ReleaseMutex(); $mutex.Dispose()
}

if (-not $heard -or -not $heard.Trim()) { exit 0 }
$heard = $heard.Trim()
$original = $heard
# How the round ended, for the teleprompter: shown for a few seconds, then back to ready.
function Exit-Discarded([string]$phrase) { Set-VoiceStatus 'discarded' 0 -1 0 (ConvertTo-VoiceJson $original) '""' $phrase; exit 0 }
$phrase = ''

# Keywords at the end; the lists are in phrases.ps1.
#   "stop listening" / "mic off": send what came before, keep the mic off until mic-on.
#   "send it": send what came before.
#   "never mind": send nothing.
#   closing phrase ("all done", "that's all"...): send what came before; Claude's reply is
#   spoken but the mic doesn't reopen.
$note = ''
if ($heard -match ('(?i)^(.*?)[\s,.;:!?-]*\b(' + $VoicePhrases.MicOff + ')\b\W*$')) {
    $heard = $Matches[1].Trim(); $phrase = $Matches[2]
    New-Item -ItemType Directory -Force $flagDir | Out-Null
    Set-Content -LiteralPath (Join-Path $flagDir 'mic-off') -Value (Get-Date -Format o) -Encoding UTF8
    Write-VoiceLog 'voice keyword: mic off (flag set)'
    $note = ' They then turned the mic off by voice: replies are still spoken, but nothing listens until they run mic-on.'
} elseif ($heard -match ('(?i)^(.*?)[\s,.;:!?-]*\b(' + $VoicePhrases.Send + ')\b\W*$')) {
    $heard = $Matches[1].Trim(); $phrase = $Matches[2]
}
if (-not $heard) { Exit-Discarded $phrase }

if ($heard -match ('(?i)\b(' + $VoicePhrases.Discard + ')\W*$')) { Write-VoiceLog 'voice keyword: never mind (nothing sent)'; Exit-Discarded 'never mind' }

if ($heard -match ('(?i)^(.*?)[\s,.;:!?-]*\b(' + $VoicePhrases.Close + ')\b\W*$')) {
    $heard = $Matches[1].Trim(); $phrase = $Matches[2]
    Write-VoiceLog "voice keyword: closing '$phrase'"
    if (-not $heard) { Exit-Discarded $phrase }   # just the closing phrase: nothing to send
    New-Item -ItemType Directory -Force $flagDir | Out-Null
    Set-Content -LiteralPath $closeFlag -Value ([string]$payload.session_id) -Encoding UTF8
    $note += ' They ended with a closing phrase, so this is their last word for now: answer it, ask nothing, and the mic will not open after your reply.'
}

# Whole-reply ways to end this round without sending anything.
if ($heard -match '^(?i)\W*(i''?ll type|nothing( else)?|no thanks?)\W*$') { Exit-Discarded '' }

Set-VoiceStatus 'sent' 0 -1 0 (ConvertTo-VoiceJson $heard) '""' $phrase
$reason = "The user replied by voice (transcribed locally by Whisper, so words may be misheard): `"$heard`".$note " +
          "Treat this as their reply to your last message and continue. Follow the spoken-summary rule for approvals given by voice."
@{ decision = 'block'; reason = $reason } | ConvertTo-Json -Compress
