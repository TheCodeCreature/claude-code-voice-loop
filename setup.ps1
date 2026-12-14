<#
.SYNOPSIS
  Check that the voice loop has what it needs, and print the Stop hook entry for settings.json.
.DESCRIPTION
  Changes nothing on its own. It reports what's missing from vendor\ and PATH, then prints the
  JSON to add under "hooks" in your Claude Code settings.json, with this folder's real path in it.
  -AddToPath also adds this folder to your user PATH, so speak, listen, mic-off and mic-on work
  from any terminal.
#>
param([switch]$AddToPath)
$root = $PSScriptRoot
$need = [ordered]@{
    'vendor\whisper\whisper-cli.exe'  = 'whisper.cpp Windows build: https://github.com/ggml-org/whisper.cpp/releases (whisper-bin-x64.zip, unzip into vendor\whisper)'
    'vendor\models\ggml-base.en.bin'  = 'Whisper model: https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.en.bin'
    'vendor\piper\piper.exe'          = 'Piper Windows build: https://github.com/rhasspy/piper/releases (piper_windows_amd64.zip, unzip so piper.exe is in vendor\piper)'
}
$ok = $true
foreach ($rel in $need.Keys) {
    if (Test-Path -LiteralPath (Join-Path $root $rel)) { "OK       $rel" } else { "MISSING  $rel`n         $($need[$rel])"; $ok = $false }
}
if (Get-ChildItem (Join-Path $root 'vendor\voices\*.onnx') -ErrorAction SilentlyContinue) { 'OK       vendor\voices\*.onnx' }
else { "MISSING  vendor\voices\*.onnx (plus its .onnx.json)`n         Piper voice, e.g. https://huggingface.co/rhasspy/piper-voices/tree/main/en/en_US/lessac/medium"; $ok = $false }
if (Get-Command ffmpeg -ErrorAction SilentlyContinue) { 'OK       ffmpeg on PATH' }
else { "MISSING  ffmpeg on PATH (for example: winget install Gyan.FFmpeg)"; $ok = $false }

if ($AddToPath) {
    $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
    if (($userPath -split ';') -notcontains $root) {
        [Environment]::SetEnvironmentVariable('Path', ($userPath.TrimEnd(';') + ";$root"), 'User')
        "Added $root to your user PATH (new terminals pick it up)."
    } else { "$root is already on your user PATH." }
}

$cmd = 'powershell -NoProfile -ExecutionPolicy Bypass -File "{0}"' -f ((Join-Path $root 'voice-loop.ps1') -replace '\\', '/')
$hook = [ordered]@{ Stop = @(@{ hooks = @([ordered]@{ type = 'command'; command = $cmd; timeout = 420; statusMessage = 'Speaking, then listening...' }) }) }
""
"Add this under `"hooks`" in settings.json:"
$hook | ConvertTo-Json -Depth 6
if (-not $ok) { ""; "Some pieces are missing (see above)." }
