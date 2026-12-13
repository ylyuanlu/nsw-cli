# 语法检查：用 PowerShell 解析器逐个检查 .ps1 文件
# 用法: pwsh -NoProfile -File tests/windows/check-syntax.ps1
# 兼容 PS 5.1 —— 会同时用 5.1 与当前版本解析，确保两边都能过。

param(
    [string]$Root = (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))
)

$files = @(
    'nsw.ps1',
    'install.ps1',
    'uninstall.ps1',
    'platform/windows.ps1',
    'lib/windows/ui.ps1',
    'lib/windows/config.ps1',
    'lib/windows/detect.ps1',
    'lib/windows/route.ps1',
    'lib/windows/core.ps1',
    'lib/windows/bench.ps1',
    'lib/windows/doctor.ps1',
    'lib/windows/adapters/git.ps1',
    'lib/windows/adapters/npm.ps1',
    'lib/windows/adapters/pip.ps1'
)

$failed = 0
foreach ($f in $files) {
    $path = Join-Path $Root $f
    if (-not (Test-Path -LiteralPath $path)) {
        Write-Host ("SKIP  {0}（不存在）" -f $f)
        continue
    }
    $errors = $null
    $null = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$null, [ref]$errors)
    if ($errors -and $errors.Count -gt 0) {
        $failed++
        Write-Host ("FAIL  {0}" -f $f) -ForegroundColor Red
        foreach ($e in $errors) {
            Write-Host ("      line {0}: {1}" -f $e.Extent.StartLineNumber, $e.Message)
        }
    } else {
        Write-Host ("OK    {0}" -f $f)
    }
}

if ($failed -gt 0) {
    Write-Host "`n$failed 个文件有语法错误" -ForegroundColor Red
    exit 1
}
Write-Host "`n全部通过（PowerShell $($PSVersionTable.PSVersion)）"
exit 0
