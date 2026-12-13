param([string]$Editor = $env:WAVEDROM_EDITOR)
$ErrorActionPreference = 'Stop'
if (-not $Editor) { $Editor = 'wavedrom-editor.exe' }
& python (Join-Path $PSScriptRoot 'render_timing.py') $Editor
if ($LASTEXITCODE) { throw 'WaveDrom render failed' }
