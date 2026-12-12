# UI 层：颜色 · 符号 · 显示宽度 · 列对齐
#
# 与 bash 版 lib/ui.sh 一一对应，输出格式可直接对比。
#
# 为什么要自己算宽度：PowerShell 的 -f 格式化按「字符数」补齐，而终端按
# 「显示列数」排版。CJK 一个字占 2 列，于是：
#   "{0,-8}" -f '工具'  → 工具 + 6 空格 = 10 显示列（期望 8 列）
#   "{0,-8}" -f 'git'   → git  + 5 空格 =  8 显示列
# 两者差 2 列，表格就歪了。
#
# 宽度按 Unicode East Asian Width 算：Wide / Fullwidth 记 2 列，其余记 1 列。
#
# 输出流约定：全部用 Write-Host 写信息流，不进入成功流。
#
# 原因：PowerShell 函数的返回值就是成功流里的全部输出。若展示文案走 Write-Output，
# `return (Invoke-NswStatus)` 会把整段文案当成返回值，退出码被淹没。
# Write-Host 写信息流（stream 6），与返回值彻底分离。
#
# 测试里用 `6>&1` 把信息流重定向回成功流即可断言：
#   $out = Invoke-NswStatus 6>&1 | Out-String

# 版本号：横幅与 --version 共用同一份，避免两处漂移。
# 放在 UI 层是因为它最先被加载，入口脚本的平台拦截信息也要引用它。
$script:NSW_VERSION = '0.3.0'

$script:NSW_C_RED = ''
$script:NSW_C_GREEN = ''
$script:NSW_C_YELLOW = ''
$script:NSW_C_CYAN = ''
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
        $script:NSW_C_CYAN = "$([char]27)[36m"
        $script:NSW_C_DIM = "$([char]27)[2m"
        $script:NSW_C_BOLD = "$([char]27)[1m"
        $script:NSW_C_RESET = "$([char]27)[0m"
    }
}

# ── 显示宽度 ──────────────────────────────────────────────
# Get-NswDisplayWidth <字符串> → 终端显示列数
function Get-NswDisplayWidth {
    param([string]$Text)

    if (-not $Text) { return 0 }
    $w = 0
    foreach ($c in $Text.ToCharArray()) {
        $cp = [int]$c
        if ($cp -lt 0x1100) {
            $w += 1
        } elseif (($cp -ge 0x1100 -and $cp -le 0x115F) -or   # Hangul Jamo
                  ($cp -ge 0x2E80 -and $cp -le 0x303E) -or   # CJK 部首 / 康熙 / 中日韩符号
                  ($cp -ge 0x3041 -and $cp -le 0x33FF) -or   # 假名 / 谚文 / CJK 兼容
                  ($cp -ge 0x3400 -and $cp -le 0x4DBF) -or   # CJK 扩展 A
                  ($cp -ge 0x4E00 -and $cp -le 0x9FFF) -or   # CJK 统一表意文字
                  ($cp -ge 0xA000 -and $cp -le 0xA4CF) -or   # 彝文
                  ($cp -ge 0xA960 -and $cp -le 0xA97F) -or
                  ($cp -ge 0xAC00 -and $cp -le 0xD7A3) -or   # 谚文音节
                  ($cp -ge 0xF900 -and $cp -le 0xFAFF) -or   # CJK 兼容表意文字
                  ($cp -ge 0xFE10 -and $cp -le 0xFE19) -or   # 竖排标点
                  ($cp -ge 0xFE30 -and $cp -le 0xFE6F) -or   # CJK 兼容形式
                  ($cp -ge 0xFF00 -and $cp -le 0xFF60) -or   # 全角 ASCII
                  ($cp -ge 0xFFE0 -and $cp -le 0xFFE6)) {   # 全角货币符号
            $w += 2
        } else {
            $w += 1
        }
    }
    return $w
}

# 按显示宽度补齐（目标列数小于实际宽度时不截断）
function Format-NswPad {
    param(
        [string]$Text,
        [int]$Width
    )
    if (-not $Text) { $Text = '' }
    $pad = $Width - (Get-NswDisplayWidth -Text $Text)
    if ($pad -le 0) { return $Text }
    return $Text + (' ' * $pad)
}

# ── 视觉体系 ──────────────────────────────────────────────
# 缩进层级：
#   0    标题 / 分隔线
#   2    小节标题
#   4    条目内容
# 符号：✓ 通过 ✗ 失败 ⚠ 警告 · 说明 ○ 计划中
# 颜色只用来表达状态；结构（标签、规则线）一律 dim，正文用终端默认色。

# 顶部横幅：<标题> [副标题]
function Write-NswBanner {
    param(
        [string]$Title,
        [string]$Subtitle = ''
    )
    $sub = ''
    if ($Subtitle) { $sub = "  $($script:NSW_C_DIM)$Subtitle$($script:NSW_C_RESET)" }
    Write-Host ("`n  {0}{1}{2}{3}" -f $script:NSW_C_BOLD, $Title, $script:NSW_C_RESET, $sub)
}

# 小节标题
function Write-NswHead {
    param([string]$Title)
    Write-Host ("`n  {0}{1}{2}" -f $script:NSW_C_BOLD, $Title, $script:NSW_C_RESET)
}

# 分隔线（默认 56 列），缩进 4 列与表格内容对齐
function Write-NswRule {
    param([int]$Width = 56)
    Write-Host ("    {0}{1}{2}" -f $script:NSW_C_DIM, ('─' * $Width), $script:NSW_C_RESET)
}

# 条目：符号占 2 列，正文从第 4 列起
function Write-NswOk   { Write-Host ("    {0}✓{1} {2}" -f $script:NSW_C_GREEN, $script:NSW_C_RESET, $args[0]) }
function Write-NswWarn { Write-Host ("    {0}⚠{1} {2}" -f $script:NSW_C_YELLOW, $script:NSW_C_RESET, $args[0]) }
function Write-NswErr  { Write-Host ("    {0}✗{1} {2}" -f $script:NSW_C_RED, $script:NSW_C_RESET, $args[0]) }
function Write-NswInfo { Write-Host ("    {0}" -f $args[0]) }
function Write-NswNote { Write-Host ("    {0}·{1} {2}" -f $script:NSW_C_DIM, $script:NSW_C_RESET, $args[0]) }
# 计划中的动作（预检模式）：用 ○ 区别于已完成的 ✓
function Write-NswPlan { Write-Host ("    {0}○{1} {2}" -f $script:NSW_C_DIM, $script:NSW_C_RESET, $args[0]) }

# 键值对：标签 dim，按显示宽度对齐到同一列
function Write-NswKv {
    param(
        [string]$Label,
        [string]$Value,
        [int]$Width = 10
    )
    Write-Host ("    {0}{1}{2} {3}" -f $script:NSW_C_DIM, (Format-NswPad -Text $Label -Width $Width), $script:NSW_C_RESET, $Value)
}

# ── 表格 ──────────────────────────────────────────────────
# 表头与数据行必须用同一套列宽算法，否则两行的内容起始列会错开。
# 所以两者都走 Get-NswRowText，只是颜色不同。

function Get-NswRowText {
    param(
        [string]$C1,
        [string]$C2,
        [string]$C3,
        [int]$W1,
        [int]$W2
    )
    $text = '    ' + (Format-NswPad -Text $C1 -Width $W1) + ' ' + (Format-NswPad -Text $C2 -Width $W2)
    if ($C3) { $text += ' ' + $C3 }
    return $text
}

# 表头（dim）
function Write-NswTableHead {
    param(
        [string]$C1,
        [string]$C2,
        [string]$C3 = '',
        [int]$W1 = 10,
        [int]$W2 = 14
    )
    Write-Host ("{0}{1}{2}" -f $script:NSW_C_DIM, (Get-NswRowText -C1 $C1 -C2 $C2 -C3 $C3 -W1 $W1 -W2 $W2), $script:NSW_C_RESET)
}

# 数据行
function Write-NswTableRow {
    param(
        [string]$C1,
        [string]$C2,
        [string]$C3 = '',
        [int]$W1 = 10,
        [int]$W2 = 14
    )
    Write-Host (Get-NswRowText -C1 $C1 -C2 $C2 -C3 $C3 -W1 $W1 -W2 $W2)
}
