param(
    [string]$Test = "ALL",
    [int]$SpiWidth = 8,
    [double]$ClkPeriodNs = 10.0
)

$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
Set-Location $root

New-Item -ItemType Directory -Force -Path "build\sim" | Out-Null
New-Item -ItemType Directory -Force -Path "results" | Out-Null

# Ensure 64-bit GCC precedes any 32-bit MinGW in PATH for ModelSim 64-bit DPI
foreach ($gccDir in @('C:\Qt\Tools\mingw730_64\bin', 'C:\modeltech64_10.5\gcc-4.5.0-mingw64\bin')) {
    if (Test-Path (Join-Path $gccDir 'gcc.exe')) {
        $env:Path = "$gccDir;$env:Path"
        break
    }
}

# 1. Strict IEEE 1364-2001 Lint with Icarus Verilog (if installed)
$iverilog = Get-Command iverilog -ErrorAction SilentlyContinue
if (-not $iverilog -and (Test-Path 'C:\iverilog\bin\iverilog.exe')) {
    $iverilog = 'C:\iverilog\bin\iverilog.exe'
} elseif ($iverilog) {
    $iverilog = $iverilog.Source
}
$rtl = @(Get-ChildItem -Recurse "rtl" -Filter "*.v" | Sort-Object FullName).FullName

if ($iverilog) {
    Write-Host "=== [1/3] Icarus Verilog Strict Verilog-2001 Lint (-g2001 -Wall, Default & SERIAL_SAFE_FSM) ==="
    foreach ($mode in @(@{Name="default"; Def=@()}, @{Name="SERIAL_SAFE_FSM"; Def=@("-DSERIAL_SAFE_FSM")})) {
        $lintOut = & $iverilog -g2001 -Wall @($mode.Def) -I "rtl\common" -s serial_subsys_apb -o "build\sim\lint.vvp" $rtl 2>&1
        if ($LASTEXITCODE -ne 0 -or ($lintOut | Where-Object { $_ -match 'warning|error' })) {
            $lintOut | ForEach-Object { Write-Host $_ }
            throw "iverilog -g2001 -Wall ($($mode.Name)) failed"
        }
        Remove-Item "build\sim\lint.vvp" -ErrorAction SilentlyContinue
    }
    Write-Host "  PASS: 0 errors, 0 warnings across $($rtl.Count) RTL files (default + SERIAL_SAFE_FSM)."
}

# 2. Compile RTL (strict -vlog01compat + coverage) & UVM 1.2 TB in ModelSim
Write-Host "=== [2/3] ModelSim Compile (RTL -vlog01compat + UVM 1.2 TB) ==="
$vsimPath = (Get-Command vsim).Source
$mtiHome  = Split-Path (Split-Path $vsimPath)
$uvmInc   = Join-Path $mtiHome "verilog_src\uvm-1.2\src"
$uvmPkg   = Join-Path $uvmInc "uvm_pkg.sv"

$libDir = "build/sim/work"
if (Test-Path $libDir) { Remove-Item -Recurse -Force $libDir }
vlib $libDir | Out-Null

vlog -work $libDir -vlog01compat -lint +cover=sbcf "+incdir+rtl/common" $rtl
if ($LASTEXITCODE -ne 0) { throw "RTL compilation failed" }

$tbFiles = @(
    $uvmPkg,
    "tb\interfaces\apb_if.sv",
    "tb\interfaces\uart_if.sv",
    "tb\interfaces\spi_if.sv",
    "tb\interfaces\i2c_if.sv",
    "tb\interfaces\seu_if.sv",
    "tb\ral\serial_ral_pkg.sv",
    "tb\agents\apb_agent_pkg.sv",
    "tb\agents\uart_agent_pkg.sv",
    "tb\agents\spi_agent_pkg.sv",
    "tb\agents\i2c_agent_pkg.sv",
    "tb\env\serial_env_pkg.sv",
    "tb\tests\serial_tests_pkg.sv",
    "tb\tb_top.sv"
)
vlog -work $libDir -sv +define+UVM_NO_DPI "+incdir+$uvmInc" $tbFiles
if ($LASTEXITCODE -ne 0) { throw "UVM TB compilation failed" }

# 3. Run UVM Regression
Write-Host "=== [3/3] Running UVM 1.2 Regression ==="
$tests = if ($Test -eq "ALL") {
    @(
        @{ Name="tc_reg_ral";         Clk=10.0; Sw=8  },
        @{ Name="tc_uart_rand";       Clk=10.0; Sw=8  },
        @{ Name="tc_uart_rand";       Clk=20.0; Sw=8  },
        @{ Name="tc_uart_rand";       Clk=5.0;  Sw=8  },
        @{ Name="tc_spi_rand";        Clk=10.0; Sw=8  },
        @{ Name="tc_spi_rand";        Clk=10.0; Sw=32 },
        @{ Name="tc_i2c_master_rand"; Clk=10.0; Sw=8  },
        @{ Name="tc_i2c_master_rand"; Clk=20.0; Sw=8  },
        @{ Name="tc_i2c_master_rand"; Clk=5.0;  Sw=8  },
        @{ Name="tc_i2c_slave_rand";  Clk=10.0; Sw=8  },
        @{ Name="tc_fifo_irq_race";   Clk=10.0; Sw=8  },
        @{ Name="tc_subsys_stress";   Clk=10.0; Sw=8  },
        @{ Name="tc_fsm_seu";         Clk=10.0; Sw=8  }
    )
} else {
    @(@{ Name=$Test; Clk=$ClkPeriodNs; Sw=$SpiWidth })
}

$ucdbs = @()
$failed = 0
foreach ($t in $tests) {
    $tag = "$($t.Name)_sw$($t.Sw)_clk$([int]$t.Clk)ns"
    $ucdb = "build/sim/cov_$tag.ucdb"
    $log  = "build/sim/sim_$tag.log"
    Write-Host "  Running $tag ..."
    vsim -c -lib $libDir -coverage -voptargs="+acc" `
        "-GSPI_DATA_WIDTH=$($t.Sw)" tb_top `
        "+UVM_TESTNAME=$($t.Name)" "+CLK_PERIOD_NS=$($t.Clk)" "+UVM_VERBOSITY=UVM_LOW" `
        -l $log -do "coverage save -onexit $ucdb; run -all; quit -f" | Out-Null

    $txt = Get-Content $log -Raw
    if ($txt -match 'UVM_ERROR\s*:\s*([1-9]\d*)' -or $txt -match 'UVM_FATAL\s*:\s*([1-9]\d*)' -or ($txt -notmatch 'TEST_PASS')) {
        Write-Host "    FAIL: $tag (see $log)"
        $failed++
    } else {
        Write-Host "    PASS: $tag"
        $ucdbs += $ucdb
    }
}

if ($failed -gt 0) {
    throw "$failed UVM test(s) failed!"
}

if ($Test -eq "ALL" -and $ucdbs.Count -gt 0) {
    vcover merge "build\sim\cov_merged.ucdb" $ucdbs | Out-Null
    vcover report -byfile -code sbcf "build\sim\cov_merged.ucdb" > "results\uvm_coverage_summary.txt"
    vcover report -totals -code sbcf "build\sim\cov_merged.ucdb" > "results\uvm_coverage_totals.txt"
    vcover report -details -cvg "build\sim\cov_merged.ucdb" > "results\uvm_func_coverage.txt"
    Write-Host "=== Merged Coverage Saved to results\uvm_coverage_totals.txt ==="
    Get-Content "results\uvm_coverage_totals.txt"
}
