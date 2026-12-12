$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
Set-Location $root

Write-Host "=== 1. Clean-Room Forbidden Token Scan ==="
$forbidden = 'SAVIC|615|' + [char]0x6B63 + [char]0x70B9 + [char]0x539F + [char]0x5B50 + '|Guobin|zhangxun|CBB|Mon_FPGA|xiao_e|352'
$targets = Get-ChildItem -Recurse -File | Where-Object {
    $_.FullName -notmatch '\\(build|\.git|\.Xil|work)\\' -and
    $_.Extension -match '\.(v|sv|vh|svh|xdc|tcl|py|ps1|md|txt|csv)$' -and
    $_.Name -ne 'check_cleanroom.ps1'
}

$hits = @()
foreach ($f in $targets) {
    $m = Select-String -Path $f.FullName -Pattern $forbidden -CaseSensitive:$false
    if ($m -and $f.Extension -eq '.csv') {
        # Decimal observations, generated UART IDs, 32-bit data and SHA-256
        # can contain numeric substrings of the forbidden identifiers.
        $m = $m | Where-Object {
            $line = $_.Line -replace '(?<![\w-])(?:UART-\d{3}|\d+|[0-9a-f]{8}|[0-9a-f]{64})(?![\w-])', ' '
            $line -match $forbidden
        }
    }
    if ($m) { $hits += $m }
}
if ($hits.Count -gt 0) {
    Write-Host "FAILED: Forbidden token(s) found:"
    $hits | ForEach-Object { Write-Host $_.ToString() }
    exit 1
}
Write-Host "  PASS: Zero forbidden company/author strings across $($targets.Count) source files."

Write-Host "=== 2. Markdown MathJax Dollar-Sign Scan ==="
$mdFiles = Get-ChildItem -Recurse -File -Filter '*.md' | Where-Object { $_.FullName -notmatch '\\(build|\.git)\\' }
$mdHits = @()
foreach ($m in $mdFiles) {
    $found = Select-String -Path $m.FullName -Pattern '\$'
    if ($found) { $mdHits += $found }
}
if ($mdHits.Count -gt 0) {
    Write-Host "FAILED: Found '$' in Markdown file(s):"
    $mdHits | ForEach-Object { Write-Host $_.ToString() }
    exit 1
}
Write-Host "  PASS: Zero '$' characters across $($mdFiles.Count) Markdown files."

Write-Host "=== 3. Icarus Verilog Strict Lint (-g2005 -Wall) ==="
if (!(Test-Path 'build')) { New-Item -ItemType Directory -Path 'build' | Out-Null }
$rtl = @(Get-ChildItem -Recurse 'rtl' -Filter '*.v').FullName
$lintOut = & 'C:\iverilog\bin\iverilog.exe' -g2005 -Wall -s serial_subsys_apb_top -o build\lint_subsys.vvp $rtl 2>&1
if ($LASTEXITCODE -ne 0 -or ($lintOut | Where-Object { $_ -match 'warning|error' })) {
    Write-Host "FAILED: iverilog reported warnings/errors:"
    $lintOut | ForEach-Object { Write-Host $_ }
    exit 1
}
Write-Host "  PASS: iverilog -g2005 -Wall exited 0 with ZERO warnings."
