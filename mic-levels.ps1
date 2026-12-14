<#
.SYNOPSIS
  Record a few seconds from every DirectShow mic at once and report quiet and peak levels,
  to see which device actually hears you. Speak (count aloud) after the beep.
#>
param([int]$Seconds = 8)
$ErrorActionPreference = 'Stop'
$tmp = Join-Path $env:TEMP 'mic-levels'; New-Item -ItemType Directory -Force $tmp | Out-Null
$list = Join-Path $tmp 'devices.txt'
Start-Process ffmpeg -ArgumentList '-hide_banner -list_devices true -f dshow -i dummy' -NoNewWindow -Wait -RedirectStandardError $list
$mics = Select-String -Path $list -Pattern '"(.+)" \(audio\)' | ForEach-Object { $_.Matches[0].Groups[1].Value }

[Console]::Beep(880, 150)
$procs = @{}
$i = 0
foreach ($m in $mics) {
    $raw = Join-Path $tmp "mic$i.raw"; $i++
    $procs[$m] = @{ raw = $raw; p = Start-Process ffmpeg -PassThru -WindowStyle Hidden -ArgumentList "-hide_banner -loglevel quiet -y -f dshow -i audio=`"$m`" -t $Seconds -ac 1 -ar 16000 -f s16le `"$raw`"" }
}
foreach ($m in $mics) { $procs[$m].p.WaitForExit() }

foreach ($m in $mics) {
    $raw = $procs[$m].raw
    if (-not (Test-Path $raw) -or (Get-Item $raw).Length -lt 2000) { "{0,-60} no audio captured" -f $m; continue }
    $b = [IO.File]::ReadAllBytes($raw); $frame = 960; $levels = @()
    for ($o = 0; $o + $frame -le $b.Length; $o += $frame) {
        $sum = 0.0; for ($k = $o; $k -lt $o + $frame; $k += 2) { $s = [BitConverter]::ToInt16($b, $k); $sum += $s * $s }
        $levels += [Math]::Sqrt($sum / ($frame / 2))
    }
    $sorted = $levels | Sort-Object
    "{0,-60} quiet {1,6:N0}   peak {2,6:N0}" -f $m, $sorted[[int]($sorted.Count * 0.2)], $sorted[-1]
    Remove-Item $raw
}
