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
# East Asian Wide / Fullwidth 区间表（十六进制闭区间）
#
# 真源：Unicode 15.0.0 的 EastAsianWidth.txt，W + F 两类。
# Ambiguous（A，如 ─ ✓ →）按 1 列算：绝大多数终端（非 CJK locale）如此，
# 与 wcwidth() 的默认行为一致。
#
# 这份表必须与 bash 版 lib/ui.sh 里的 NSW_WIDE_RANGES 逐条一致，
# 两端算出的列数不同会让同一份内容在 macOS 与 Windows 上排版不同。
# tests/fixtures/wide_widths.tsv 是两边的共同验收基准。
$script:NSW_WIDE_RANGES = @(
    '1100-115F 231A-231B 2329-232A 23E9-23EC 23F0-23F0 23F3-23F3 25FD-25FE 2614-2615 2648-2653 267F-267F 2693-2693 26A1-26A1'
    '26AA-26AB 26BD-26BE 26C4-26C5 26CE-26CE 26D4-26D4 26EA-26EA 26F2-26F3 26F5-26F5 26FA-26FA 26FD-26FD 2705-2705 270A-270B'
    '2728-2728 274C-274C 274E-274E 2753-2755 2757-2757 2795-2797 27B0-27B0 27BF-27BF 2B1B-2B1C 2B50-2B50 2B55-2B55 2E80-2E99'
    '2E9B-2EF3 2F00-2FD5 2FF0-2FFB 3000-303E 3041-3096 3099-30FF 3105-312F 3131-318E 3190-31E3 31F0-321E 3220-3247 3250-4DBF'
    '4E00-A48C A490-A4C6 A960-A97C AC00-D7A3 F900-FAFF FE10-FE19 FE30-FE52 FE54-FE66 FE68-FE6B FF01-FF60 FFE0-FFE6 16FE0-16FE4'
    '16FF0-16FF1 17000-187F7 18800-18CD5 18D00-18D08 1AFF0-1AFF3 1AFF5-1AFFB 1AFFD-1AFFE 1B000-1B122 1B132-1B132 1B150-1B152 1B155-1B155 1B164-1B167'
    '1B170-1B2FB 1F004-1F004 1F0CF-1F0CF 1F18E-1F18E 1F191-1F19A 1F200-1F202 1F210-1F23B 1F240-1F248 1F250-1F251 1F260-1F265 1F300-1F320 1F32D-1F335'
    '1F337-1F37C 1F37E-1F393 1F3A0-1F3CA 1F3CF-1F3D3 1F3E0-1F3F0 1F3F4-1F3F4 1F3F8-1F43E 1F440-1F440 1F442-1F4FC 1F4FF-1F53D 1F54B-1F54E 1F550-1F567'
    '1F57A-1F57A 1F595-1F596 1F5A4-1F5A4 1F5FB-1F64F 1F680-1F6C5 1F6CC-1F6CC 1F6D0-1F6D2 1F6D5-1F6D7 1F6DC-1F6DF 1F6EB-1F6EC 1F6F4-1F6FC 1F7E0-1F7EB'
    '1F7F0-1F7F0 1F90C-1F93A 1F93C-1F945 1F947-1F9FF 1FA70-1FA7C 1FA80-1FA88 1FA90-1FABD 1FABF-1FAC5 1FACE-1FADB 1FAE0-1FAE8 1FAF0-1FAF8 20000-2FFFD'
    '30000-3FFFD'
)

# 解析成两个十进制数组（加载时一次，查询时二分）
$script:NSW_WIDE_LO = @()
$script:NSW_WIDE_HI = @()
foreach ($__line in $script:NSW_WIDE_RANGES) {
    foreach ($__range in ($__line -split '\s+')) {
        if (-not $__range) { continue }
        $parts = $__range -split '-'
        $script:NSW_WIDE_LO += [int][System.Convert]::ToInt32($parts[0], 16)
        $script:NSW_WIDE_HI += [int][System.Convert]::ToInt32($parts[1], 16)
    }
}
Remove-Variable __line, __range, parts -ErrorAction SilentlyContinue

# 码点是否 East Asian Wide / Fullwidth（占 2 显示列）
# 二分查找：121 个区间，线性扫描每字符要 121 次比较。
function Test-NswWideCodePoint {
    param([int]$CodePoint)

    $lo = 0
    $hi = $script:NSW_WIDE_LO.Count - 1
    while ($lo -le $hi) {
        $mid = [int](($lo + $hi) / 2)
        if ($CodePoint -lt $script:NSW_WIDE_LO[$mid]) {
            $hi = $mid - 1
        } elseif ($CodePoint -gt $script:NSW_WIDE_HI[$mid]) {
            $lo = $mid + 1
        } else {
            return $true
        }
    }
    return $false
}

# Get-NswDisplayWidth <字符串> → 终端显示列数
#
# 两个容易踩的细节（bash 版同）：
#   1. ANSI 转义序列不占显示列，必须跳过。
#      nsw status 在代理失效时会给通道名染色（proxy!），
#      若把 ESC[33m 也算进去，后面整列都会错位。
#   2. UTF-16 的代理对（emoji、CJK 扩展 B）要合成一个码点再判定宽度，
#      否则一个字符被算成两个码元，窄字符会被算宽 2 列。
function Get-NswDisplayWidth {
    param([string]$Text)

    if (-not $Text) { return 0 }

    $w = 0
    $i = 0
    $len = $Text.Length
    while ($i -lt $len) {
        $ch = $Text[$i]

        # ANSI 转义序列：ESC [ ... m，整段跳过
        if ([int]$ch -eq 27) {
            $i += 1
            while ($i -lt $len -and [int]$Text[$i] -ne 109) { $i += 1 }  # 'm'
            $i += 1
            continue
        }

        $cp = [int]$ch
        # 代理对 → 合成完整码点（高代理 + 低代理）
        if ([char]::IsHighSurrogate($ch) -and ($i + 1) -lt $len -and [char]::IsLowSurrogate($Text[$i + 1])) {
            $cp = 0x10000 + (([int]$ch - 0xD800) -shl 10) + ([int]$Text[$i + 1] - 0xDC00)
            $i += 2
        } else {
            $i += 1
        }

        if (Test-NswWideCodePoint -CodePoint $cp) { $w += 2 } else { $w += 1 }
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
