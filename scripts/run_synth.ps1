# =============================================================================
# Run Vivado 2022.2 Artix-7 7-Build Synthesis Sign-Off + 306-Vector UNISIM SEU
# =============================================================================
$ErrorActionPreference = "Stop"

$Root   = Split-Path -Parent $PSScriptRoot
$Vivado = "C:\Xilinx\Vivado\2022.2\bin\vivado.bat"
$LogDir = Join-Path $Root "build\vivado"
New-Item -ItemType Directory -Force -Path $LogDir | Out-Null

Set-Location $Root
$LogFile = Join-Path $LogDir "vivado_ooc.log"
$JouFile = Join-Path $LogDir "vivado_ooc.jou"

Write-Host "=== [1/2] Vivado 2022.2 Artix-7 7-Build OOC + Virtual-IO Synthesis ==="
& $Vivado -mode batch -source scripts/synth_ooc.tcl -log $LogFile -journal $JouFile
if ($LASTEXITCODE -ne 0) {
    throw "Vivado synthesis exited with code $LASTEXITCODE"
}

Write-Host ""
Write-Host "=== Hardware Metrics Summary ==="
Get-Content (Join-Path $Root "results\hardware_metrics.csv")

Write-Host ""
Write-Host "=== [2/2] Vivado UNISIM Gate-Level Netlist 306-Vector SEU Verification ==="
python scripts/check_fsm_seu.py
if ($LASTEXITCODE -ne 0) {
    throw "UNISIM gate-level SEU verification failed with code $LASTEXITCODE"
}
