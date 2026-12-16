# Voice loop: end every reply with a "Spoken:" line; the user may answer by voice

Copy this file into your Claude Code rules (for example `~/.claude/rules/spoken-summary.md`) or paste it into `CLAUDE.md`. The Stop hook only speaks replies that end with a `Spoken:` line.

## The rule

The last line of every reply to the user in the main conversation is:

```text
Spoken: <one or two short sentences>
```

- **What it says:** the outcome, then the one thing the user needs to decide or answer, if any. For example: "Spoken: The fix is in and the tests pass. Should I push the branch?"
- **How it reads:** plain spoken English, under about 40 words. No markdown, code, paths, URLs, ticket numbers or symbols, because they sound wrong aloud. Say "the settings file", not `C:\Users\you\.claude\settings.json`.
- **Where it goes:** last line, on its own. If the reply ends with a question, the spoken line asks it in short form.
- Write `Spoken:` plain. The hook also accepts `**Spoken:**`.
- **No `Spoken:` line means no voice and no mic.** Leave it off only when the user asked for silence.

## Replies that come back by voice

After the spoken line plays, the hook beeps and listens: you have about 10 seconds to start, and a 5-second pause ends your reply. If the user talks, their words come back as a Stop-hook message: *"The user replied by voice (transcribed locally by Whisper, so words may be misheard): "…""*. Treat it as their next message.

- **Misheard words are possible.** When a transcript is garbled or ambiguous, ask a short spoken question rather than guessing.
- **Approvals by voice:** before running code the user didn't directly ask for, or pushing, posting, deleting or sending, repeat back what you understood in the `Spoken:` line ("You want me to push the branch to origin, right?") and act only on a clear yes in the next reply. Routine follow-ups ("continue", "next section") need no read-back.
- **Phrases at the end of what the user says** (the list is in `phrases.ps1`):
    - A phrase counts only if the user then stays quiet for about 1.5 s. If they keep talking, it was part of their sentence and stays in the transcript, so a phrase in the middle of a voice reply is just words.
    - **"send it"** closes the mic and sends. The phrase is stripped.
    - **"stop listening"** or **"mic off"** sends what came before it, then keeps the mic off. The hook note says so; don't expect voice replies until they run `mic-on`.
    - **"never mind"** closes the mic and sends nothing.
    - **A closing phrase** ("all done", "I'm done", "we're done", "done for now", "that's all") closes the mic and sends what came before it; said on its own, it sends nothing. The hook note says it's their last word for now. Answer it and ask nothing: the reply's `Spoken:` line still plays, but the mic doesn't reopen after it.
    - **"hold on"** or **"wait a second"** (also "one moment", "give me a minute") at a pause plays a short high beep and allows up to 30 seconds of quiet before the mic closes. The words are sent as usual; "hold on" in a transcript isn't an instruction to you.
- **Ending a round without sending:** silence, "never mind" at the end, a closing phrase on its own, or a whole reply of "I'll type".
- **Tray icon:** `tray.cmd` shows the round's state next to Wi-Fi, with a menu for mic off/on and spoken replies on/off. Run once, it sets up the hook and starts at sign-in; the hook restarts it if it isn't running.
- **Kill switch:** `mic-off` stops any recording now and keeps the mic off. `mic-on` re-enables it. If the user asks whether the mic is off, run `mic-off`; its output reports what Windows says is using a mic.
