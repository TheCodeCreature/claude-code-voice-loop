<#
.SYNOPSIS
  Check that the voice loop has what it needs, from a terminal. Normally you just run tray.cmd:
  the tray does this setup itself on first run.
.DESCRIPTION
  Reports what's missing from vendor\ and PATH, and whether Claude Code's settings.json has the
  Stop hook. Changes nothing unless asked:
  -InstallHook  adds the Stop hook to settings.json (backing it up first), as the tray does
  -AddToPath    adds this folder to your user PATH, so speak, listen, mic-off and mic-on work
                from any terminal
#>
param([switch]$AddToPath, [switch]$InstallHook)
$root = $PSScriptRoot
. (Join-Path $root 'install.ps1')

$missing = @(Get-VoiceMissing $root)
if ($missing.Count) { $missing | ForEach-Object { "MISSING  $_" } } else { 'OK       speech tools (Whisper, Piper, a voice, ffmpeg)' }

$settings = Get-ClaudeSettingsPath
if ($InstallHook) { "Hook     $(Install-VoiceHook $root) in $settings" }
elseif (Test-VoiceHook) { "OK       Stop hook in $settings" }
else {
    "MISSING  Stop hook in $settings (run tray.cmd, or setup.ps1 -InstallHook). The entry:"
    [ordered]@{ Stop = @(@{ hooks = @([ordered]@{ type = 'command'; command = (Get-VoiceHookCommand $root); timeout = 420; statusMessage = 'Speaking, then listening...' }) }) } | ConvertTo-Json -Depth 6
}
"Sign-in  tray starts at sign-in: $(if (Test-VoiceAutostart) { 'yes' } else { 'no' })"

if ($AddToPath) {
    $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
    if (($userPath -split ';') -notcontains $root) {
        [Environment]::SetEnvironmentVariable('Path', ($userPath.TrimEnd(';') + ";$root"), 'User')
        "Added $root to your user PATH (new terminals pick it up)."
    } else { "$root is already on your user PATH." }
}
