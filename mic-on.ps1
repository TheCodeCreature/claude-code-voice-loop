<#
.SYNOPSIS
  Let Claude's voice loop listen again after mic-off (or after saying "stop listening").
#>
$flag = Join-Path $env:LOCALAPPDATA 'claude-voice\mic-off'
Remove-Item -LiteralPath $flag -ErrorAction SilentlyContinue
"Mic on. Claude will listen after its next spoken reply."
[Console]::Beep(660, 120)
