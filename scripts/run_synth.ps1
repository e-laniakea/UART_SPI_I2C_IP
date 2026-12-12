param([switch]$SkipVivado)

$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
Set-Location $root

if (-not $SkipVivado) {
    $vivado = 'C:\Xilinx\Vivado\2022.2\bin\vivado.bat'
    if (!(Test-Path $vivado)) {
        $cmd = Get-Command vivado -ErrorAction SilentlyContinue
        if ($cmd) { $vivado = $cmd.Source } else { throw "Vivado not found" }
    }
    & $vivado -mode batch -nojournal -nolog -source bench/vivado/synth_all.tcl
    if ($LASTEXITCODE -ne 0) { throw "Vivado OOC synthesis failed" }
}

$python = 'C:\Python310\python.exe'
if (!(Test-Path $python)) {
    $cmd = Get-Command python -ErrorAction SilentlyContinue
    if ($cmd) { $python = $cmd.Source } else { throw "Python not found" }
}
& $python scripts/check_fsm.py
if ($LASTEXITCODE -ne 0) { throw "FSM structure or functional netlist fault test failed" }
& $python bench/analyze.py
if ($LASTEXITCODE -ne 0) { throw "bench/analyze.py failed" }

Write-Host "SYNTHESIS AND ANALYSIS COMPLETE"
