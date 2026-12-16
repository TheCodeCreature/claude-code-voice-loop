# Claude Code voice loop (Windows)

Hear Claude Code's replies and answer out loud, without typing. When Claude finishes a reply, a [Stop hook](https://docs.claude.com/en/docs/claude-code/hooks) reads the reply's last `Spoken:` line aloud with [Piper](https://github.com/rhasspy/piper), then listens on your mic and transcribes you with [whisper.cpp](https://github.com/ggml-org/whisper.cpp). If you spoke, your words go back to Claude as your next message. Everything runs locally, on the CPU, with nothing sent to a speech service.

```mermaid
sequenceDiagram
    participant C as "Claude Code"
    participant H as "voice-loop.ps1 (Stop hook)"
    participant P as "speak.ps1 (Piper)"
    participant L as "listen.ps1 (ffmpeg + whisper-cli)"
    participant U as "You"
    C->>H: "Reply ends with a Spoken: line"
    H->>P: "Spoken text"
    P->>U: "Plays it aloud"
    H->>L: "Open the mic (beep)"
    U->>L: "Your answer"
    L->>H: "Transcript"
    alt "You spoke"
        H->>C: "decision: block, with your words"
        C->>H: "Next reply"
    else "Silence or never mind"
        H-->>C: "Session goes idle"
    end
```

## What you can say

Phrases count when they come at the **end** of what you say. The lists live in [`phrases.ps1`](phrases.ps1).

An ending phrase only counts once you stop talking after it. If you keep talking within 1.5 s ("…let me send it, *to Kiki after lunch*"), it was part of your sentence: the mic stays open and the words stay in your message. Usually you won't notice the wait, because recognising the phrase takes about as long. When it doesn't, a soft tick means the mic is about to close. Saying a phrase on its own works the same way: "all done" by itself sends nothing and closes the mic.

| Say at the end | What happens |
|---|---|
| *(just stop talking)* | After a 5 s pause, your words are sent. When the mic first opens, you have 10 s to start talking. |
| "send it" | The mic closes at once and your words are sent. |
| "never mind" | The mic closes at once and nothing is sent. |
| "all done", "I'm done", "we're done", "done for now", "that's all" | Your words are sent. Claude's reply is spoken, but the mic doesn't reopen after it. |
| "stop listening", "mic off" | Your words are sent, and the mic stays off until you run `mic-on`. |
| "hold on", "wait a second", "one moment", "give me a minute" | Not an ending: a short high beep, then up to 30 s of quiet is allowed before the mic closes. |

**Beeps:** a high beep means the mic is open, a higher short beep means it's holding, a soft tick means an ending phrase was heard and the mic closes unless you keep talking, and a falling two-tone beep means it closed and is transcribing. The recording cap is 5 minutes.

**Kill switch:** `mic-off` stops any recording at once and keeps the mic off (Claude's replies are still spoken). It then asks Windows which apps are still using a mic. `mic-on` turns listening back on. Bind `mic-off.cmd` to a hotkey through a Start menu shortcut for a hardware-free off switch.

## Tray icon

`tray.cmd` puts an icon in the notification area, next to Wi-Fi and battery, showing what the voice loop is doing:

| Icon | State | Tooltip |
|---|---|---|
| grey mic | ready | Voice loop: ready |
| speaker | reading Claude's reply | Voice loop: reading Claude's reply |
| speaker with x | speak-only round (after "all done") | Voice loop: reading reply, mic stays shut |
| blue mic | listening | Voice loop: listening, closes in 2 s (counts down) |
| amber pause | holding | Voice loop: holding, closes in 30 s |
| blue dots | transcribing | Voice loop: transcribing your reply |
| slashed red mic | mic off | Voice loop: mic off |

### Teleprompter

Click the icon for the teleprompter: a small panel above the tray showing the round live, with the mic level, a bar counting down to when silence closes the mic, and your words almost as you say them, about a second behind.

While you talk, the listener re-transcribes what you've said since your last pause about once a second, using a quick setting. Those words show in blue-grey because they're still settling: Whisper revises them as it hears more. At each pause, a full-accuracy pass makes them final (white). Each time, the panel compares the new words with what was on screen, and any word Whisper corrected flashes and fades back, so you can watch "the three tickets weekly" turn into "the three tickets we closed today".

The phrase chips light up when one is heard ("send it", "hold on", "never mind", "all done"), and the panel then shows what was sent, or the discarded text struck through.

It also pops up by itself when the mic opens, without taking focus from what you're typing in, and hides a few seconds after the round ends. Opened by a click, it stays until you press Esc, click it or click elsewhere. The panel is C# ([`flyout.cs`](flyout.cs)) compiled once into `vendor\` on first run.

### Menu

Right-click for the menu: turn the mic off or on, switch spoken replies on or off, switch the teleprompter's pop-up on or off, open the log, test mic levels, or exit. It also has **Start at sign-in** (ticked after the first run) and, when the hook is missing from Claude Code's settings, **Add the Claude Code hook**. Windows first puts new icons behind the up-arrow, so drag it out onto the taskbar to keep it visible.

### One app

`tray.cmd` is the only thing you run. The first time, the tray sets itself up ([`install.ps1`](install.ps1)): it adds the Stop hook to Claude Code's `settings.json` (in `CLAUDE_CONFIG_DIR` if set, else `~\.claude`, backed up first to `settings.json.voice-loop.bak`), registers itself to start at sign-in (`HKCU\...\Run\ClaudeVoiceLoop`), and shows a balloon saying what it did and which speech tools are missing. If a hook that runs a `voice-loop.ps1` is already there, it leaves `settings.json` alone. After the first run, the menu owns both settings, so turning one off sticks.

The hook keeps the tray alive: each time Claude finishes a reply, `voice-loop.ps1` checks for the tray's mutex and, if the tray isn't running (crashed, exited, never started), starts it hidden with `-NoSetup`, which changes no settings. Set `CLAUDE_TRAY=0` to turn that off. Anything that would stop the tray is written to the voice log.

The hook and listener write their state to `%LOCALAPPDATA%\claude-voice\live.json` ([`status.ps1`](status.ps1)). The tray only reads that file, so closing or crashing it never affects recording. If a round is cut off (Esc, timeout), the tray sees the writer is gone and goes back to ready. The previews cost CPU only while you speak: about half a second of Whisper per second of talk, on 8 threads, sized to the clip with Whisper's `-ac` option. Keyword detection still uses only the full pass at pauses, so a preview cut off mid-word never triggers "send it".
## Setup

Requires Windows, Windows PowerShell 5.1 (built in), and [Claude Code](https://docs.claude.com/en/docs/claude-code).

1. **Clone** this repo anywhere, for example `C:\src\claude-code-voice-loop`. Everything runs from this one folder.
2. **Download the binaries into `vendor\`** (git-ignored):

    | Put here | What |
    |---|---|
    | `vendor\whisper\` | the whisper.cpp Windows build (`whisper-cli.exe` and its DLLs) from [whisper.cpp releases](https://github.com/ggml-org/whisper.cpp/releases) |
    | `vendor\models\ggml-base.en.bin` | the [base.en model](https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.en.bin) (142 MB) |
    | `vendor\piper\` | the Piper Windows build (`piper.exe`, its DLLs and `espeak-ng-data`) from [Piper releases](https://github.com/rhasspy/piper/releases) |
    | `vendor\voices\` | a Piper voice: the `.onnx` file and its `.onnx.json`, e.g. [lessac medium](https://huggingface.co/rhasspy/piper-voices/tree/main/en/en_US/lessac/medium) |

3. **Install ffmpeg** and make sure it's on PATH (`winget install Gyan.FFmpeg`).
4. **Run `tray.cmd`.** On first run it adds the Stop hook to Claude Code's settings, sets itself to start at sign-in, and says if anything is missing (see [One app](#one-app)). To do this from a terminal instead, `.\setup.ps1` checks each piece; `-InstallHook` adds the hook ([`settings.example.json`](settings.example.json) shows the entry) and `-AddToPath` puts `speak`, `listen`, `mic-off` and `mic-on` on your PATH.
5. **Add the rule.** Copy [`rule/spoken-summary.md`](rule/spoken-summary.md) into your Claude Code rules or `CLAUDE.md`, so every reply ends with a `Spoken:` line.
6. **Pick your mic.** Run `mic-levels` and count aloud after the beep: the device with the highest peak hears you best. Make it the default input in Windows Sound settings: the listener uses whatever Windows has as default, so there's nothing to configure. To pin a different one, set `CLAUDE_MIC` to its name. If the mic isn't there or won't open, the listener falls back to the best mic it finds, real mics before virtual ones, and logs the switch. If no mic opens, it plays a low two-tone beep.

## Settings

| Environment variable | Effect |
|---|---|
| `CLAUDE_SPEAK=0` | No voice and no mic |
| `CLAUDE_LISTEN=0` | Speak only, never open the mic |
| `CLAUDE_MIC` | DirectShow mic name to use instead of the Windows default |
| `CLAUDE_TRAY=0` | The hook doesn't restart the tray icon when it isn't running |
| `CLAUDE_MIC_FILTER` | ffmpeg filter chain that cleans the copy of the audio used to detect speech (default `highpass=f=100,afftdn=nf=-25`; `none` turns it off). What Whisper hears is never filtered. |

The tray menu's "Speak replies" switch does the same as `CLAUDE_SPEAK=0`, without restarting anything: it sets `%LOCALAPPDATA%\claude-voice\speak-off`.

Each step is logged to `%TEMP%\claude-voice.log`, including the mic's background level, trigger threshold, peak, why recording ended, and the transcript.

## How listening works

- ffmpeg streams 16 kHz mono audio. `listen.ps1` reads 30 ms frames and measures loudness.
- The background level is the quietest of the first 10 non-silent frames (the zeros a mic sends while waking up are skipped). Speech is 4× that, clamped to 120–250, for 3 frames in a row; it also takes 3 loud frames in a row to reset the pause clock, so clicks don't hold the mic open. 600 ms of pre-roll keeps the first word.
- At each 0.6 s pause, the audio since the previous pause is transcribed in the background, so a phrase like "send it" stops recording soon after you finish. If you talked again after the pause, or start again within `-GraceSeconds` (1.5 s), the phrase is treated as part of the sentence. If the pause limit arrives while a check is still running, recording waits up to 4 s more for it.
- ffmpeg runs inside a Windows job object that kills it when the listener exits for any reason (Esc, timeout, crash), so the mic is never left open.
- Two sessions never talk over each other: a named mutex lets one voice run at a time.

## Gotchas

- **The hook must be synchronous.** An `async` hook can't return `decision: block`, so the transcript would never reach Claude.
- **Keep the scripts ASCII.** PowerShell 5.1 reads a BOM-less `.ps1` as ANSI, so a curly apostrophe in a regex is garbled. Write it as `\u2019`.
- **A UTF-8 BOM breaks `ConvertFrom-Json`** on stdin. The hook reads stdin as UTF-8 without one.
- **Test with a real voice.** Playing Piper through the speakers into the mic only checks the plumbing.

## License

[MIT](LICENSE)
