# Voice phrases, shared by listen.ps1 (stops recording at once) and voice-loop.ps1 (decides what
# to send). Each value is a regex alternation; matching ignores case, and each phrase has to come
# at the end of what was said. Keep the regexes ASCII-only: PowerShell 5.1 reads a BOM-less script
# as ANSI, so a literal curly apostrophe would be garbled. [\x27\u2019]? matches ' or the curly one, or neither.
$a = '[\x27\u2019]?'
$VoicePhrases = @{
    # Send what came before, then keep the mic off until mic-on.
    MicOff  = 'stop listening|mic off|microphone off|kill the mic'
    # Send what came before.
    Send    = 'send it'
    # Send nothing.
    Discard = 'never ?mind'
    # Send what came before; Claude's next reply is spoken, but the mic doesn't reopen after it.
    Close   = "all done|i${a}m done|we${a}re done|done for now|that${a}s all|that is all"
    # Not an ending: stretch the quiet limit (listen.ps1 -HoldSeconds) until an ending phrase.
    Hold    = 'hold on|wait a (?:second|sec|moment|minute)|one (?:second|sec|moment)|give me a (?:second|sec|moment|minute)'
}
Remove-Variable a
