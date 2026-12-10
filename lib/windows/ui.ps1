# UI 层：颜色 · 符号 · 对齐。非 tty 或 NO_COLOR 时自动退化为纯文本。
# 与 bash 版 lib/ui.sh 行为保持一致，输出格式可直接对比。
#
# 输出流约定：全部用 Write-Host 写信息流，不进入成功流。
#
# 原因：PowerShell 函数的返回值就是成功流里的全部输出。若展示文案走 Write-Output，
# `return (Invoke-NswStatus)` 会把整段文案当成返回值，退出码被淹没。
# Write-Host 写信息流（stream 6），与返回值彻底分离。
#
# 测试里用 `6>&1` 把信息流重定向回成功流即可断言：
#   $out = Invoke-NswStatus 6>&1 | Out-String

$script:NSW_C_RED = ''
$script:NSW_C_GREEN = ''
$script:NSW_C_YELLOW = ''
$script:NSW_C_DIM = ''
$script:NSW_C_BOLD = ''
$script:NSW_C_RESET = ''

# 只有输出到 tty 且未设置 NO_COLOR 时才上色
function Test-NswColorEnabled {
    if ($env:NO_COLOR) { return $false }
    try {
        # [Console]::IsOutputRedirected 在 PS 5.1 存在
        return -not [Console]::IsOutputRedirected
    } catch {
        return $false
    }
}

function Initialize-NswColor {
    if (Test-NswColorEnabled) {
        $script:NSW_C_RED = "$([char]27)[31m"
        $script:NSW_C_GREEN = "$([char]27)[32m"
        $script:NSW_C_YELLOW = "$([char]27)[33m"
        $script:NSW_C_DIM = "$([char]27)[2m"
        $script:NSW_C_BOLD = "$([char]27)[1m"
        $script:NSW_C_RESET = "$([char]27)[0m"
    }
}

function Write-NswOk   { Write-Host ("{0}✓{1} {2}" -f $script:NSW_C_GREEN, $script:NSW_C_RESET, $args[0]) }
function Write-NswWarn { Write-Host ("{0}⚠{1} {2}" -f $script:NSW_C_YELLOW, $script:NSW_C_RESET, $args[0]) }
function Write-NswErr  { Write-Host ("{0}✗{1} {2}" -f $script:NSW_C_RED, $script:NSW_C_RESET, $args[0]) }
function Write-NswInfo { Write-Host ("  {0}" -f $args[0]) }
function Write-NswHead { Write-Host ("`n  {0}{1}{2}" -f $script:NSW_C_BOLD, $args[0], $script:NSW_C_RESET) }
function Write-NswRule { Write-Host ("  {0}──────────────────────────────────────────────{1}" -f $script:NSW_C_DIM, $script:NSW_C_RESET) }

# 三列表格行：工具名固定 10 列（工具名均为 ASCII，可安全按字符宽度对齐）
function Write-NswRow {
    param(
        [string]$Name,
        [string]$Channel,
        [string]$Detail
    )
    Write-Host ("  {0,-10}{1,-14}{2}" -f $Name, $Channel, $Detail)
}
