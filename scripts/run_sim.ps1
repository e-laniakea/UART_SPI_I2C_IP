$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
Set-Location $root

if (!(Test-Path 'build'))   { New-Item -ItemType Directory -Path 'build'   | Out-Null }
if (!(Test-Path 'results')) { New-Item -ItemType Directory -Path 'results' | Out-Null }

if (!(Get-Command vlog -ErrorAction SilentlyContinue)) {
    if (Test-Path 'C:\modeltech64_10.5\win64\vlog.exe') {
        $env:Path = "C:\modeltech64_10.5\win64;$env:Path"
    } else {
        throw "ModelSim vlog not found"
    }
}
if (Test-Path 'C:\Qt\Tools\mingw730_64\bin\gcc.exe') {
    $env:Path = "C:\Qt\Tools\mingw730_64\bin;$env:Path"
}

$simroot = Split-Path (Split-Path (Get-Command vlog).Source)
$lib = 'build/msim'
if (Test-Path $lib) { Remove-Item -Recurse -Force $lib }
vlib $lib

$rtl = @(Get-ChildItem -Recurse 'rtl' -Filter '*.v').FullName

# Compile RTL with ModelSim lint + statement/branch/condition/FSM coverage enabled
vlog -lint +cover=sbcf -work $lib $rtl
if ($LASTEXITCODE -ne 0) { throw "RTL compile/lint failed" }

# Compile BFM, unit tests, and UVM 1.2 environment
vlog -sv -work $lib +define+UVM_NO_DPI "+incdir+$simroot/verilog_src/uvm-1.2/src" `
    "$simroot/verilog_src/uvm-1.2/src/uvm_pkg.sv" `
    tb/common/apb_bfm.sv `
    tb/unit/tb_uart.sv tb/unit/tb_spi.sv tb/unit/tb_i2c.sv `
    tb/unit/tb_i2c_recovery.sv tb/unit/tb_uart_spi_limits.sv `
    tb/unit/tb_bus_timing.sv tb/unit/tb_serial_edges.sv `
    tb/uvm/subsys_uvm_if.sv tb/uvm/serial_uvm_pkg.sv tb/uvm/serial_uvm_tb.sv
if ($LASTEXITCODE -ne 0) { throw "Testbench compile failed" }

$ucdbs = @()
$suites = @(
    @{ Top = 'tb_uart';       Pass = 'TB_UART PASSED';           Ucdb = 'build/cov_uart.ucdb' },
    @{ Top = 'tb_spi';        Pass = 'TB_SPI PASSED';            Ucdb = 'build/cov_spi.ucdb' },
    @{ Top = 'tb_i2c';        Pass = 'TB_I2C PASSED';            Ucdb = 'build/cov_i2c.ucdb' },
    @{ Top = 'tb_i2c_recovery'; Pass = 'TB_I2C_RECOVERY PASSED'; Ucdb = 'build/cov_recovery.ucdb' },
    @{ Top = 'tb_uart_spi_limits'; Pass = 'TB_UART_SPI_LIMITS PASSED'; Ucdb = 'build/cov_limits.ucdb' },
    @{ Top = 'tb_bus_timing'; Pass = 'PASS bus timing checks'; Ucdb = 'build/cov_timing.ucdb' },
    @{ Top = 'tb_serial_edges'; Pass = 'PASS serial edge checks'; Ucdb = 'build/cov_edges.ucdb' },
    @{ Top = 'serial_uvm_tb'; Pass = 'serial_subsys_test PASSED';Ucdb = 'build/cov_uvm.ucdb' }
)

foreach ($s in $suites) {
    $log  = "build/sim_$($s.Top).log"
    $ucdb = $s.Ucdb
    $do   = "coverage save -onexit $ucdb; run -all; quit -f"
    & vsim -c -coverage -lib $lib $s.Top -l $log -do $do | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "vsim failed on $($s.Top)" }

    if (!(Select-String -Path $log -Pattern $s.Pass)) {
        Get-Content $log | Select-Object -Last 40
        throw "PASS banner missing in $log"
    }
    if (Select-String -Path $log -Pattern 'APB_ASSERT|UVM_(FATAL|ERROR)\s*:\s*[1-9]|\bERROR\b|\bFatal:') {
        Get-Content $log | Select-String -Pattern 'ASSERT|ERROR|FATAL|Fatal'
        throw "Errors reported in $log"
    }
    Write-Host "PASS [$($s.Top)]"
    $ucdbs += $ucdb
}

& vcover merge build/cov_merged.ucdb @ucdbs
if ($LASTEXITCODE -ne 0) { throw "vcover merge failed" }

& vcover report -byfile -code sbcf build/cov_merged.ucdb | Out-File -FilePath 'results/coverage_summary.txt' -Encoding ascii
if ($LASTEXITCODE -ne 0) { throw "vcover report byfile failed" }
& vcover report -totals -code sbcf build/cov_merged.ucdb
if ($LASTEXITCODE -ne 0) { throw "vcover report totals failed" }

$summary = foreach ($s in $suites) {
    "[$($s.Top)]"
    (Select-String -Path "build/sim_$($s.Top).log" -Pattern '^# (TB_|PASS|UART |SPI |I2C |APB |UVM_(ERROR|FATAL) +:|UVM_INFO .*\[(PASS|COV|SB_SUMMARY)\])').Line
}
$summary | Set-Content -Encoding ascii results/regression.txt
Write-Host "ALL $($suites.Count) VERIFICATION SUITES PASSED AND COVERAGE SAVED TO results/coverage_summary.txt"
