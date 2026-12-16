<#
.SYNOPSIS
  Open the mic, wait for speech, record until a pause or a keyword, transcribe locally with whisper.cpp.
.DESCRIPTION
  Prints the transcript on stdout (nothing if no speech was heard). Keywords stay in the
  transcript; the caller decides what they mean.

  - ffmpeg streams 16 kHz mono PCM from a DirectShow mic. It is placed in a Windows job
    object that kills it when this script's process ends, however it ends (Esc, crash, kill).
  - Speech detection: background = quietest of the first 10 non-silent frames (the zeros a mic
    sends while waking up are skipped); trigger = 4x that, clamped 120-250. Speech starts, and
    later resets the quiet clock, only after 3 loud frames in a row, so clicks don't count.
  - Ending: say an ending phrase at the end and it stops: "send it", "stop listening" /
    "mic off", "never mind", or a closing phrase ("all done", "I'm done", "that's all"...).
    It only counts if you then stay quiet for -GraceSeconds. Keep talking within that time and
    the phrase was part of your sentence: recording carries on and the words stay in the text.
    The pause check itself takes 1-2 s, so usually the grace time has already passed when the
    phrase is recognised and the mic closes at once; otherwise a soft tick marks the wait.
    Otherwise it stops after -PauseSeconds of quiet (-LongPauseSeconds once you've talked
    -DictationAfter seconds), or at -MaxSeconds.
  - Hold: "hold on" / "wait a second" / "one moment" / "give me a minute" at a pause beeps once
    (high) and stretches the quiet limit to -HoldSeconds until an ending phrase or -MaxSeconds.
  - Keyword check: at each pause of 0.6 s, the audio since the previous check is transcribed in the background
    while recording continues. If the quiet limit is reached while a check is still running,
    recording waits up to 4 s more for its result, so a keyword said just before a pause counts.
  - Preview: while you talk, the audio since the last check is re-transcribed about once a second
    (quick -ac setting) and written to the status file as tentative text for the teleprompter.
  - If %LOCALAPPDATA%\claude-voice\mic-off exists, it never opens the mic (see mic-off / mic-on).
  - Noise filter: -Filter (CLAUDE_MIC_FILTER, default 'highpass=f=100,afftdn=nf=-25', 'none' to
    turn off) cleans a second copy of the audio that only the talking/quiet decisions use. What
    is recorded and transcribed stays raw, because filtered audio made Whisper mishear words.
  - Mic: -Mic (CLAUDE_MIC) if set, otherwise the mic Windows has as default (Sound settings >
    Input), read through Core Audio each round, so nothing is hard-coded.
  - Mic fallback: if that mic quits before sending any audio
    (unplugged, undocked, held by another app), it lists the DirectShow mics and retries once on
    the best one: real mics first, virtual ones such as NVIDIA Broadcast last. If none opens, it
    plays a low two-tone beep and logs "no mic would open".
#>
param(
    [double]$WaitSeconds = 10,
    [double]$PauseSeconds = 5.0,
    [double]$LongPauseSeconds = 5.0,
    [double]$DictationAfter = 5,
    [double]$MaxSeconds = 300,
    [double]$HoldSeconds = 30,
    [double]$GraceSeconds = 1.5,
    [string]$Mic = $env:CLAUDE_MIC,
    [string]$Filter = $env:CLAUDE_MIC_FILTER,
    [switch]$Beep,
    [string]$LogFile
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$whisper = Join-Path $root 'vendor\whisper\whisper-cli.exe'
$model = Join-Path $root 'vendor\models\ggml-base.en.bin'
$micOffFlag = Join-Path $env:LOCALAPPDATA 'claude-voice\mic-off'
# Phrases live in phrases.ps1, shared with voice-loop.ps1. Ending phrases stop recording at once.
. (Join-Path $root 'phrases.ps1')
. (Join-Path $root 'status.ps1')   # live state for the tray icon
$keyword = '(?i)\b(' + ($VoicePhrases.Send, $VoicePhrases.MicOff, $VoicePhrases.Discard, $VoicePhrases.Close -join '|') + ')\W*$'
# Hold phrases stretch the quiet limit to -HoldSeconds.
$holdWords = '(?i)\b(' + $VoicePhrases.Hold + ')\W*$'

function Write-ListenLog([string]$msg) {
    if ($LogFile) { try { Add-Content -LiteralPath $LogFile -Value ("{0:HH:mm:ss.fff} listen.ps1 {1}" -f (Get-Date), $msg) -Encoding UTF8 } catch {} }
}
if (Test-Path -LiteralPath $micOffFlag) { Write-ListenLog 'mic-off flag set: not listening'; exit 0 }

# Kill-on-close job object, compiled once and cached next to this script.
$dll = Join-Path $root 'vendor\KillOnClose.dll'
if (-not ('KillOnClose' -as [type])) {
    if (-not (Test-Path -LiteralPath $dll)) {
        Add-Type -OutputAssembly $dll -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public static class KillOnClose {
  [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern IntPtr CreateJobObject(IntPtr a, string n);
  [DllImport("kernel32.dll")] static extern bool SetInformationJobObject(IntPtr j, int c, IntPtr i, uint l);
  [DllImport("kernel32.dll")] static extern bool AssignProcessToJobObject(IntPtr j, IntPtr p);
  [StructLayout(LayoutKind.Sequential)] struct Basic { public long a, b; public uint LimitFlags; public UIntPtr d, e; public uint f; public UIntPtr g; public uint h, i; }
  [StructLayout(LayoutKind.Sequential)] struct Io { public ulong a, b, c, d, e, f; }
  [StructLayout(LayoutKind.Sequential)] struct Ext { public Basic B; public Io I; public UIntPtr p, j, pp, jp; }
  static IntPtr job;
  public static bool Attach(IntPtr process) {
    if (job == IntPtr.Zero) {
      job = CreateJobObject(IntPtr.Zero, null);
      var info = new Ext(); info.B.LimitFlags = 0x2000; // JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
      int len = Marshal.SizeOf(typeof(Ext)); IntPtr ptr = Marshal.AllocHGlobal(len);
      Marshal.StructureToPtr(info, ptr, false);
      bool ok = SetInformationJobObject(job, 9, ptr, (uint)len); Marshal.FreeHGlobal(ptr);
      if (!ok) return false;
    }
    return AssignProcessToJobObject(job, process);
  }
}
'@
    }
    Add-Type -Path $dll
}

# The mic Windows has set as default (Sound settings > Input), via Core Audio. Compiled once
# and cached next to this script, like KillOnClose. Returns $null if there is no default mic.
$micDll = Join-Path $root 'vendor\DefaultMic.dll'
if (-not ('DefaultMic' -as [type])) {
    if (-not (Test-Path -LiteralPath $micDll)) {
        Add-Type -OutputAssembly $micDll -TypeDefinition @'
using System; using System.Runtime.InteropServices;
[ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")] class MMDeviceEnumeratorCom {}
[ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IMMDeviceEnumerator {
  [PreserveSig] int EnumAudioEndpoints(int flow, int mask, out IntPtr devices);
  [PreserveSig] int GetDefaultAudioEndpoint(int flow, int role, out IMMDevice device);
}
[ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IMMDevice {
  [PreserveSig] int Activate(ref Guid iid, int ctx, IntPtr p, out IntPtr o);
  [PreserveSig] int OpenPropertyStore(int access, out IPropertyStore store);
}
[ComImport, Guid("886d8eeb-8cf2-4446-8d02-cdba1dbdcf99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IPropertyStore {
  [PreserveSig] int GetCount(out int c);
  [PreserveSig] int GetAt(int i, out PropertyKey k);
  [PreserveSig] int GetValue(ref PropertyKey k, out PropVariant v);
}
[StructLayout(LayoutKind.Sequential)] struct PropertyKey { public Guid fmtid; public int pid; }
[StructLayout(LayoutKind.Explicit)] struct PropVariant { [FieldOffset(0)] public short vt; [FieldOffset(8)] public IntPtr p; }
public static class DefaultMic {
  // eCapture = 1, eConsole = 0 (the "default device" in Sound settings). PKEY_Device_FriendlyName.
  public static string Name() {
    var e = (IMMDeviceEnumerator)new MMDeviceEnumeratorCom();
    IMMDevice d; if (e.GetDefaultAudioEndpoint(1, 0, out d) != 0 || d == null) return null;
    IPropertyStore s; if (d.OpenPropertyStore(0, out s) != 0) return null;
    var k = new PropertyKey { fmtid = new Guid("a45c254e-df1c-4efd-8020-67d146a850e0"), pid = 14 };
    PropVariant v; if (s.GetValue(ref k, out v) != 0 || v.vt != 31) return null;   // 31 = VT_LPWSTR
    return Marshal.PtrToStringUni(v.p);
  }
}
'@
    }
    Add-Type -Path $micDll
}
# CLAUDE_MIC wins; otherwise follow Windows' default mic, so changing it in Sound settings is enough.
if (-not $Mic) { try { $Mic = [DefaultMic]::Name() } catch { $Mic = $null } }

function Write-Wav([byte[]]$data, [string]$path, [int]$rate) {
    $fs = [System.IO.File]::Create($path); $w = New-Object System.IO.BinaryWriter($fs)
    $w.Write([Text.Encoding]::ASCII.GetBytes('RIFF')); $w.Write([int](36 + $data.Length))
    $w.Write([Text.Encoding]::ASCII.GetBytes('WAVEfmt ')); $w.Write([int]16); $w.Write([int16]1); $w.Write([int16]1)
    $w.Write([int]$rate); $w.Write([int]($rate * 2)); $w.Write([int16]2); $w.Write([int16]16)
    $w.Write([Text.Encoding]::ASCII.GetBytes('data')); $w.Write([int]$data.Length); $w.Write($data)
    $w.Dispose()
}
function Get-Rms([byte[]]$b) {
    $sum = 0.0
    for ($i = 0; $i -lt $b.Length; $i += 2) { $s = [BitConverter]::ToInt16($b, $i); $sum += $s * $s }
    [Math]::Sqrt($sum / ($b.Length / 2))
}

$rate = 16000; $frameMs = 30; $frameBytes = [int]($rate * 2 * $frameMs / 1000)   # s16le mono
# Noise filter for detection only. ffmpeg sends stereo: left = the raw mic (recorded and given to
# Whisper), right = the same audio through $Filter (only used to decide talking vs quiet).
# Filtering what Whisper hears costs accuracy ("rests" became "arrests"), so it never does.
if (-not $Filter) { $Filter = 'highpass=f=100,afftdn=nf=-25' }
$filtered = $Filter -ne 'none'
$readBytes = if ($filtered) { $frameBytes * 2 } else { $frameBytes }
if ($filtered -and -not ('StereoFrame' -as [type])) {
    $sfDll = Join-Path $root 'vendor\StereoFrame.dll'
    if (-not (Test-Path -LiteralPath $sfDll)) {
        Add-Type -OutputAssembly $sfDll -TypeDefinition @'
using System;
public static class StereoFrame {
  // st: interleaved s16le stereo. Copies the left channel into mono; returns the RMS of the right.
  public static double Split(byte[] st, byte[] mono) {
    int n = mono.Length / 2; double sum = 0;
    for (int i = 0; i < n; i++) {
      mono[2 * i] = st[4 * i]; mono[2 * i + 1] = st[4 * i + 1];
      double r = (short)(st[4 * i + 2] | (st[4 * i + 3] << 8)); sum += r * r;
    }
    return Math.Sqrt(sum / n);
  }
}
'@
    }
    Add-Type -Path $sfDll
}
if ($Beep) { [Console]::Beep(880, 120) }   # cue: the mic is about to open

function Start-Recorder([string]$name) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'ffmpeg'
    $out = if ($filtered) {
        "-filter_complex `"[0:a]aresample=$rate,aformat=channel_layouts=mono,asplit[r][d];[d]$Filter[f];[r][f]join=inputs=2:channel_layout=stereo[o]`" -map `"[o]`""
    } else { "-ac 1 -ar $rate" }
    $psi.Arguments = "-hide_banner -loglevel quiet -f dshow -audio_buffer_size 50 -i audio=`"$name`" $out -f s16le -"
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.CreateNoWindow = $true
    $p = [System.Diagnostics.Process]::Start($psi)
    $script:attached = [KillOnClose]::Attach($p.Handle)
    $p
}
# DirectShow audio devices Windows has right now (about 0.5 s). Only called when the mic fails to open.
function Get-AudioDevices {
    $ErrorActionPreference = 'Continue'
    & ffmpeg -hide_banner -list_devices true -f dshow -i dummy 2>&1 | ForEach-Object { if ("$_" -match '"([^"]+)" \(audio\)') { $Matches[1] } }
}
# The mic to try when $failed won't open: real mics first, virtual ones (which can be silent
# when their app isn't running) last.
function Select-FallbackMic([string]$failed) {
    $all = @(Get-AudioDevices | Where-Object { $_ -ne $failed })
    $virtual = '(?i)NVIDIA Broadcast|virtual|CABLE|VB-Audio|Voicemeeter|Steam Streaming'
    @(@($all | Where-Object { $_ -notmatch $virtual }) + @($all | Where-Object { $_ -match $virtual })) | Select-Object -First 1
}

if (-not $Mic) { $Mic = Select-FallbackMic ''; Write-ListenLog "no default mic set in Windows; trying '$Mic'" }
$proc = Start-Recorder $Mic
$stream = $proc.StandardOutput.BaseStream
$retried = $false

$buf = New-Object byte[] $frameBytes
$rbuf = New-Object byte[] $readBytes
$audio = New-Object System.IO.MemoryStream
$pre = New-Object System.Collections.Generic.Queue[byte[]]   # audio kept from just before speech starts
$waitFromMs = 0; $frames = 0; $noise = 0.0; $calFrames = 10; $calCount = 0; $voiced = 0; $peak = 0.0
$started = $false; $loudRun = 0; $quietMs = 0; $speechMs = 0
$ended = 'timeout'; $kw = $null; $kwBase = $null; $checkedThisPause = $false; $hold = $false
# Keyword grace: $spokeSinceCheck notes talking after the running pause check began (so a phrase
# it finds was mid-sentence); $armed holds a phrase that is waiting out the rest of -GraceSeconds.
$spokeSinceCheck = $false; $armed = $null; $graceMs = $GraceSeconds * 1000
# Live transcript for the teleprompter: each pause check transcribes the audio since the previous
# one ($segStart..$kwEnd, in bytes of $audio), so pieces join without gaps or overlaps.
$segStart = 0; $kwEnd = 0; $liveText = ''; $liveLast = ''; $textJson = '""'; $lastJson = '""'
# Preview: while you talk, the open piece ($segStart..now) is re-transcribed about every second
# with a quick setting. It shows as tentative text ($liveLast) that each later preview, and
# finally the pause check, may correct. The teleprompter highlights what changed.
$pv = $null; $pvBase = $null; $pvSeg = -1; $pvLastMs = 0

# whisper-cli arguments for a clip of $bytes: -ac sizes the audio window to the clip (Whisper
# otherwise pads every clip to 30 s), roughly halving the time for short pieces.
function Get-WhisperArgs([string]$base, [int]$bytes, [int]$threads, [int]$margin) {
    $ac = [Math]::Min(1500, [Math]::Max(384, [int][Math]::Ceiling($bytes / ($rate * 2) * 50) + $margin))
    "-m `"$model`" -f `"$base.wav`" -nt -np -t $threads -ac $ac -otxt -of `"$base`""
}
function Read-WhisperText([string]$base) {
    $t = ''; if (Test-Path "$base.txt") { $t = ((Get-Content "$base.txt" -Raw) -replace '\[[^\]]*\]', '' -replace '\([^)]*\)', '' -replace '\s+', ' ').Trim() }
    Remove-Item "$base.wav", "$base.txt" -ErrorAction SilentlyContinue
    # A trimmed audio window sometimes makes Whisper repeat the whole text twice: keep one copy.
    if ($t -match '^(?i)(.{20,}?)[\s,.;!?]*\1\W*$') { $t = $Matches[1].Trim() + $(if ($t -match '[.?!]$') { $t[-1] } else { '' }) }
    $t
}
function Start-Whisper([int]$from, [int]$threads, [int]$margin, [ref]$baseOut, [ref]$endOut) {
    $all = $audio.ToArray(); $take = $all.Length - $from
    $clip = New-Object byte[] $take; [Array]::Copy($all, $from, $clip, 0, $take)
    $base = Join-Path $env:TEMP ("listen-{0}" -f [guid]::NewGuid().ToString('N'))
    Write-Wav $clip "$base.wav" $rate
    $baseOut.Value = $base; $endOut.Value = $all.Length
    Start-Process -FilePath $whisper -PassThru -WindowStyle Hidden -ArgumentList (Get-WhisperArgs $base $take $threads $margin)
}

try {
    while ($true) {
        $got = 0
        while ($got -lt $readBytes) {
            $n = $stream.Read($rbuf, $got, $readBytes - $got)
            if ($n -le 0) { $ended = 'stream closed (mic-off?)'; break }
            $got += $n
        }
        if ($got -lt $readBytes) {
            # ffmpeg quit before sending any audio: the mic isn't there (unplugged, undocked) or
            # another app holds it. Try once more on the best mic Windows does have.
            if ($frames -eq 0 -and $got -eq 0) {
                $proc.Dispose(); $proc = $null
                $fallback = if (-not $retried) { Select-FallbackMic $Mic }
                $retried = $true
                if ($fallback) {
                    Write-ListenLog "mic '$Mic' would not open; trying '$fallback'"
                    $Mic = $fallback; $ended = 'timeout'
                    $proc = Start-Recorder $Mic; $stream = $proc.StandardOutput.BaseStream
                    continue
                }
                $ended = 'no mic would open'
                Write-ListenLog "mic '$Mic' would not open and no other mic is available"
                if ($Beep) { [Console]::Beep(330, 180); [Console]::Beep(262, 260) }   # cue: no mic
            }
            break
        }
        $frames++
        $elapsedMs = $frames * $frameMs
        if ($filtered) { $rms = [StereoFrame]::Split($rbuf, $buf) } else { [Array]::Copy($rbuf, $buf, $frameBytes); $rms = Get-Rms $buf }

        # Calibrate on real frames only: mics send pure zeros for the first ~100 ms while they wake
        # up, which used to make the background 0 every time. Give up after ~1 s of zeros (muted mic).
        # The wait for you to start counts from when calibration ends, so the full -WaitSeconds is
        # yours; until then the teleprompter shows the whole countdown, not one already running.
        if ($calCount -lt $calFrames) {
            if ($rms -ge 2) { if ($calCount -eq 0 -or $rms -lt $noise) { $noise = $rms }; $calCount++ }
            elseif ($frames -ge 33) { $calCount = $calFrames }
            if ($calCount -ge $calFrames) { $waitFromMs = $elapsedMs }
            if ($frames % 4 -eq 0) { Set-VoiceStatus 'listening' 0 $WaitSeconds $WaitSeconds }
            continue
        }
        $threshold = [Math]::Min([Math]::Max($noise * 4.0, 120), 250)
        if ($rms -gt $peak) { $peak = $rms }

        if (-not $started) {
            $pre.Enqueue([byte[]]$buf.Clone()); if ($pre.Count -gt 20) { [void]$pre.Dequeue() }   # ~600 ms pre-roll
            if ($rms -gt $threshold) { $loudRun++ } else { $loudRun = 0 }
            if ($loudRun -ge 3) {
                $started = $true
                foreach ($f in $pre) { $audio.Write($f, 0, $f.Length) }
            } elseif (($elapsedMs - $waitFromMs) -gt $WaitSeconds * 1000) { $ended = 'no speech'; break }
            if ($frames % 4 -eq 0) { Set-VoiceStatus 'listening' ($rms / 1500) ($WaitSeconds - ($elapsedMs - $waitFromMs) / 1000) $WaitSeconds }
            continue
        }

        $audio.Write($buf, 0, $buf.Length); $speechMs += $frameMs
        # Quiet clock: only 3 loud frames in a row (90 ms, as for starting) count as talking again.
        # A single click or bump, common on a laptop's built-in mic, no longer resets it.
        if ($rms -gt $threshold * 0.5) { $voiced++ } else { $voiced = 0 }
        if ($voiced -ge 3) {
            $quietMs = 0; $checkedThisPause = $false
            if ($kw) { $spokeSinceCheck = $true }
            if ($armed) { Write-ListenLog "'$armed' was mid-sentence (talking resumed): kept listening"; $armed = $null }
        } else { $quietMs += $frameMs }

        # An ending phrase that has now had -GraceSeconds of quiet after it ends the recording.
        if ($armed -and $quietMs -ge $graceMs) { $ended = "keyword '$armed'"; break }

        # Keyword: a finished background check whose text ends with an ending phrase stops
        # recording, unless talking resumed after it (then it was part of the sentence).
        if ($kw -and $kw.HasExited) {
            $txt = Read-WhisperText $kwBase
            $kw.Dispose(); $kw = $null
            # The piece is final: commit it and drop its preview (a preview still running for
            # this piece is now stale and is ignored when it finishes).
            $segStart = $kwEnd
            if ($txt -match '\w') { $liveText = ($liveText + ' ' + $txt).Trim() }
            $liveLast = ''
            $textJson = ConvertTo-VoiceJson $liveText; $lastJson = '""'
            if ($txt -match $keyword) {
                $phrase = $Matches[1]
                if ($spokeSinceCheck) { Write-ListenLog "'$phrase' was mid-sentence (talking resumed): kept listening" }
                elseif ($quietMs -ge $graceMs) { $ended = "keyword '$phrase'"; break }
                else {
                    $armed = $phrase
                    if ($Beep) { [Console]::Beep(660, 40) }   # cue: soft tick, closing unless you keep talking
                }
            }
            if (-not $hold -and $txt -match $holdWords) {
                $hold = $true
                Write-ListenLog "hold '$($Matches[1])': quiet limit now $HoldSeconds s"
                if ($Beep) { [Console]::Beep(1175, 90) }   # cue: holding
            }
        }
        # At each 0.6 s pause, transcribe the audio since the last check in the background:
        # its text feeds the teleprompter, and its ending is checked for phrases.
        if (-not $kw -and -not $checkedThisPause -and $quietMs -ge 600) {
            $checkedThisPause = $true; $spokeSinceCheck = $false
            $kw = Start-Whisper $segStart 6 160 ([ref]$kwBase) ([ref]$kwEnd)
        }
        # Preview: a finished preview of the current piece becomes its tentative text.
        if ($pv -and $pv.HasExited) {
            $ptxt = Read-WhisperText $pvBase
            $pv.Dispose(); $pv = $null
            if ($pvSeg -eq $segStart -and $ptxt -match '\w') { $liveLast = $ptxt; $lastJson = ConvertTo-VoiceJson $liveLast }
        }
        # Start the next one while you're talking: about once a second, not during a pause check,
        # and once the piece has at least 0.8 s of audio.
        if (-not $pv -and -not $kw -and $quietMs -lt 600 -and ($elapsedMs - $pvLastMs) -ge 1000 -and
            ($audio.Length - $segStart) -ge $rate * 2 * 0.8) {
            $pvLastMs = $elapsedMs; $pvSeg = $segStart; $pvEnd = 0
            $pv = Start-Whisper $segStart 8 128 ([ref]$pvBase) ([ref]$pvEnd)
        }

        $limit = if ($hold) { $HoldSeconds } elseif ($speechMs -ge $DictationAfter * 1000) { $LongPauseSeconds } else { $PauseSeconds }
        if ($frames % 4 -eq 0) {   # about every 120 ms: level and seconds until silence closes the mic
            Set-VoiceStatus $(if ($hold) { 'holding' } else { 'listening' }) ($rms / 1500) ([Math]::Max(0, $limit - $quietMs / 1000)) $limit $textJson $lastJson
        }
        # A check still running may hold a keyword: give it up to 4 s before ending on the pause.
        if ($quietMs -ge $limit * 1000 -and -not ($kw -and $quietMs -lt ($limit * 1000 + 4000))) {
            $ended = if ($hold) { 'pause (hold)' } else { 'pause' }; break
        }
        if ($speechMs -ge $MaxSeconds * 1000) { $ended = 'max length'; break }
        if (Test-Path -LiteralPath $micOffFlag) { $ended = 'mic-off flag'; break }
    }
} finally {
    if ($proc) { if (-not $proc.HasExited) { $proc.Kill() }; $proc.Dispose() }
    if ($kw) { if (-not $kw.HasExited) { $kw.Kill() }; $kw.Dispose(); Remove-Item "$kwBase.wav", "$kwBase.txt" -ErrorAction SilentlyContinue }
    if ($pv) { if (-not $pv.HasExited) { $pv.Kill() }; $pv.Dispose(); Remove-Item "$pvBase.wav", "$pvBase.txt" -ErrorAction SilentlyContinue }
}
if ($Beep -and $started) { [Console]::Beep(520, 100); [Console]::Beep(440, 140) }   # cue: mic closed, transcribing

Write-ListenLog ("mic='{0}' filter={7} jobKill={1} background={2:N0} threshold={3:N0} peak={4:N0} speech={5} ms ended={6}" -f `
    $Mic, $attached, $noise, [Math]::Min([Math]::Max($noise * 4.0, 120), 250), $peak, $speechMs, $ended, $(if ($filtered) { $Filter } else { "none" }))
if (-not $started -or $audio.Length -lt $rate) { Set-VoiceStatus 'idle'; exit 0 }   # under ~0.5 s of audio: ignore
Set-VoiceStatus 'transcribing' 0 -1 0 $textJson $lastJson

$wav = Join-Path $env:TEMP ("listen-{0}.wav" -f [guid]::NewGuid().ToString('N'))
Write-Wav $audio.ToArray() $wav $rate
try {
    $ErrorActionPreference = 'Continue'
    $text = (& $whisper -m $model -f $wav -nt -np -t 6 2>$null) -join ' '
} finally { Remove-Item $wav -ErrorAction SilentlyContinue; Set-VoiceStatus 'idle' }

# Drop whisper's non-speech tags such as [BLANK_AUDIO] or (wind blowing).
$text = ($text -replace '\[[^\]]*\]', '' -replace '\([^)]*\)', '' -replace '\s+', ' ').Trim()
if ($text -match '\w') { $text }
