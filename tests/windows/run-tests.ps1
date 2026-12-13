# 运行 Windows 侧全部 Pester 用例并输出统计
# 用法: pwsh -NoProfile -File tests/windows/run-tests.ps1
Import-Module Pester -MinimumVersion 5.0 -Force

$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$result = Invoke-Pester -Path (Join-Path $root 'tests/windows') -Output Detailed -PassThru

Write-Host ''
Write-Host ("Pester: Passed={0} Failed={1} Total={2}" -f $result.PassedCount, $result.FailedCount, $result.TotalCount)

# 清理测试用的临时 HOME。
# 它按进程固定（见 tests/windows/helpers.ps1），整轮测试共用一个目录，
# 所以在这里删一次就够 —— 放在测试进程内部删不掉：
# Pester 在同一个进程里跑，PowerShell.Exiting 事件在 Invoke-Pester 期间不触发。
$testHome = Join-Path ([System.IO.Path]::GetTempPath()) ("nsw-test-$PID")
if (Test-Path -LiteralPath $testHome) {
    Remove-Item -LiteralPath $testHome -Recurse -Force -ErrorAction SilentlyContinue
}

if ($result.FailedCount -gt 0) { exit 1 }
exit 0
