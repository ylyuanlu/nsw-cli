# 运行 Windows 侧全部 Pester 用例并输出统计
# 用法: pwsh -NoProfile -File tests/windows/run-tests.ps1
Import-Module Pester -MinimumVersion 5.0 -Force

$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$result = Invoke-Pester -Path (Join-Path $root 'tests/windows') -Output Detailed -PassThru

Write-Host ''
Write-Host ("Pester: Passed={0} Failed={1} Total={2}" -f $result.PassedCount, $result.FailedCount, $result.TotalCount)

if ($result.FailedCount -gt 0) { exit 1 }
exit 0
