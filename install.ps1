# Setup the tray does for itself (tray.ps1 dot-sources this), so running tray.cmd once is the whole
# install: it checks the speech tools, adds the Stop hook to Claude Code's settings.json, and
# registers the tray to start at sign-in. setup.ps1 uses the same checks from a terminal.
# Nothing here throws: each function returns what it did, or why it couldn't.

# Claude Code's user settings: CLAUDE_CONFIG_DIR when set, otherwise ~\.claude.
function Get-ClaudeSettingsPath {
    $dir = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path $env:USERPROFILE '.claude' }
    Join-Path $dir 'settings.json'
}

function Get-VoiceHookCommand([string]$Root) {
    'powershell -NoProfile -ExecutionPolicy Bypass -File "{0}"' -f ((Join-Path $Root 'voice-loop.ps1') -replace '\\', '/')
}

# Missing speech tools, as "what: where to get it" lines. Empty when everything is there.
function Get-VoiceMissing([string]$Root) {
    $need = [ordered]@{
        'vendor\whisper\whisper-cli.exe' = 'whisper.cpp Windows build: https://github.com/ggml-org/whisper.cpp/releases (whisper-bin-x64.zip, unzip into vendor\whisper)'
        'vendor\models\ggml-base.en.bin' = 'Whisper model: https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.en.bin'
        'vendor\piper\piper.exe'         = 'Piper Windows build: https://github.com/rhasspy/piper/releases (piper_windows_amd64.zip, unzip so piper.exe is in vendor\piper)'
    }
    foreach ($rel in $need.Keys) { if (-not (Test-Path -LiteralPath (Join-Path $Root $rel))) { "${rel}: $($need[$rel])" } }
    if (-not (Get-ChildItem (Join-Path $Root 'vendor\voices\*.onnx') -ErrorAction SilentlyContinue)) {
        'vendor\voices\*.onnx (plus its .onnx.json): Piper voice, e.g. https://huggingface.co/rhasspy/piper-voices/tree/main/en/en_US/lessac/medium'
    }
    if (-not (Get-Command ffmpeg -ErrorAction SilentlyContinue)) { 'ffmpeg on PATH: winget install Gyan.FFmpeg' }
}

# True when any Stop hook in settings.json already runs a voice-loop.ps1 (this copy or another).
function Test-VoiceHook {
    $path = Get-ClaudeSettingsPath
    if (-not (Test-Path -LiteralPath $path)) { return $false }
    try { $raw = [IO.File]::ReadAllText($path) } catch { return $false }
    return $raw -match 'voice-loop\.ps1'
}

# Adds the Stop hook when it's missing. Leaves settings.json alone when a voice-loop hook is
# already there, and backs the file up before changing it (Windows PowerShell rewrites the JSON
# with its own indentation). Returns 'present', 'added' or 'failed: <why>'.
function Install-VoiceHook([string]$Root) {
    $path = Get-ClaudeSettingsPath
    if (Test-VoiceHook) { return 'present' }
    try {
        $entry = [pscustomobject][ordered]@{ hooks = @([pscustomobject][ordered]@{
            type = 'command'; command = (Get-VoiceHookCommand $Root); timeout = 420; statusMessage = 'Speaking, then listening...' }) }
        if (Test-Path -LiteralPath $path) {
            $raw = [IO.File]::ReadAllText($path)
            $cfg = if ($raw.Trim()) { $raw | ConvertFrom-Json } else { [pscustomobject]@{} }
            Copy-Item -LiteralPath $path -Destination "$path.voice-loop.bak" -Force
        } else {
            New-Item -ItemType Directory -Force (Split-Path $path) | Out-Null
            $cfg = [pscustomobject]@{}
        }
        if (-not $cfg.PSObject.Properties['hooks']) { $cfg | Add-Member hooks ([pscustomobject]@{}) }
        if (-not $cfg.hooks.PSObject.Properties['Stop']) { $cfg.hooks | Add-Member Stop @() }
        $cfg.hooks.Stop = @($cfg.hooks.Stop) + $entry
        [IO.File]::WriteAllText($path, ($cfg | ConvertTo-Json -Depth 100), (New-Object Text.UTF8Encoding $false))
        return 'added'
    } catch { return "failed: $_" }
}

# Start at sign-in: a value under HKCU Run that launches the tray hidden.
$VoiceRunKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$VoiceRunName = 'ClaudeVoiceLoop'
function Test-VoiceAutostart { [bool](Get-ItemProperty -LiteralPath $VoiceRunKey -Name $VoiceRunName -ErrorAction SilentlyContinue) }
function Set-VoiceAutostart([string]$Root, [bool]$On) {
    try {
        if ($On) {
            $cmd = 'powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}"' -f (Join-Path $Root 'tray.ps1')
            Set-ItemProperty -LiteralPath $VoiceRunKey -Name $VoiceRunName -Value $cmd
        } else { Remove-ItemProperty -LiteralPath $VoiceRunKey -Name $VoiceRunName -ErrorAction SilentlyContinue }
        return $true
    } catch { return $false }
}
