<#
.SYNOPSIS
  Read text or a .txt/.md file aloud with Piper TTS.
.EXAMPLE
  speak "Hello there"
  speak .\summary.md
  Get-Content notes.txt | speak
  speak -Rate 0.9 .\summary.md     # <1 = faster, >1 = slower
  speak -Out hello.wav "Save instead of playing"
#>
param(
    [Parameter(Position = 0, ValueFromRemainingArguments = $true)]
    [string[]]$Text,
    [double]$Rate = 1.0,
    [string]$Voice,   # defaults to the first .onnx in vendor\voices (set below: $PSScriptRoot is empty in param defaults on PS 5.1)
    [string]$Out,
    [Parameter(ValueFromPipeline = $true)]
    [string]$InputObject
)
begin { $piped = New-Object System.Collections.Generic.List[string] }
process { if ($InputObject) { $piped.Add($InputObject) } }
end {
    $ErrorActionPreference = 'Stop'
    $piper = "$PSScriptRoot\vendor\piper\piper.exe"
    if (-not $Voice) { $Voice = Get-ChildItem "$PSScriptRoot\vendor\voices\*.onnx" -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty FullName }
    if (-not $Voice) { Write-Error "No Piper voice (.onnx) in $PSScriptRoot\vendor\voices"; return }

    $joined = ($Text -join ' ').Trim()
    # PS 5.1's Test-Path throws on " < > | in the string, so prose with quotes must not crash the file check.
    $isFile = $false
    if ($joined -and $joined.Length -lt 260 -and $joined.IndexOfAny([IO.Path]::GetInvalidPathChars()) -lt 0) {
        try { $isFile = Test-Path -LiteralPath $joined -PathType Leaf } catch { $isFile = $false }
    }
    if ($isFile) {
        $raw = Get-Content -LiteralPath $joined -Raw -Encoding UTF8
        $isMarkdown = $joined -match '\.(md|markdown)$'
    } elseif ($joined) {
        $raw = $joined; $isMarkdown = $true
    } elseif ($piped.Count) {
        $raw = $piped -join "`n"; $isMarkdown = $true
    } else {
        Write-Error 'Usage: speak "text" | speak file.md | ... | speak'; return
    }

    if ($isMarkdown) {
        $raw = $raw -replace '(?s)```.*?```', ' (code block omitted). '   # fenced code
        $raw = $raw -replace '(?m)^\s*\|?[-:| ]+\|[-:| ]*$', ''           # table separator rows
        $raw = $raw -replace '!\[([^\]]*)\]\([^)]*\)', '$1'               # images
        $raw = $raw -replace '\[([^\]]+)\]\([^)]*\)', '$1'                # links
        $raw = $raw -replace '\[\[([^\]|]+\|)?([^\]]+)\]\]', '$2'         # wikilinks
        $raw = $raw -replace '`([^`]*)`', '$1'                            # inline code
        $raw = $raw -replace '(?m)^\s{0,3}#{1,6}\s*(.*)$', '$1.'          # headings -> sentence
        $raw = $raw -replace '(?m)^\s*([-*+]|\d+\.)\s+', ''               # list markers
        $raw = $raw -replace '(?m)^\s*>\s?', ''                           # blockquotes
        $raw = $raw -replace '(\*\*|__|\*|_|~~)(?=\S)(.+?)(?<=\S)\1', '$2' # emphasis
        $raw = $raw -replace '\|', ', '                                   # table cells
        $raw = $raw -replace '<[^>]+>', ''                                # html tags
    }
    # Piper reads one utterance per line; collapse blank lines.
    $clean = (($raw -split "`r?`n") | ForEach-Object { $_.Trim() } | Where-Object { $_ }) -join "`n"
    if (-not $clean) { Write-Error 'Nothing to say.'; return }

    $wav = if ($Out) { [IO.Path]::GetFullPath($Out) } else { Join-Path $env:TEMP ("speak-{0}.wav" -f [guid]::NewGuid()) }
    # Precaution: Piper logs [info] lines to stderr; keep PS 5.1 from treating them as errors.
    $ErrorActionPreference = 'Continue'
    $rateArg = $Rate.ToString([Globalization.CultureInfo]::InvariantCulture)
    $clean | & $piper --model $Voice --length_scale $rateArg --output_file $wav 2>$null | Out-Null
    $ErrorActionPreference = 'Stop'
    if (-not (Test-Path $wav)) { Write-Error 'Piper produced no audio.'; return }

    if ($Out) { Write-Host "Saved $wav"; return }
    try {
        $player = New-Object System.Media.SoundPlayer $wav
        $player.PlaySync()
    } finally {
        Remove-Item $wav -ErrorAction SilentlyContinue
    }
}
