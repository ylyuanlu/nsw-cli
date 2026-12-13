# bench：实测各候选路线此刻的速度，并按快慢排序。
#
# 与 bash 版 lib/bench.sh 语义一致。
#
# ── 与旧版的区别 ────────────────────────────────────────────
# 旧版只探测「能不能通」（HTTP 200 与否），按清单顺序列出，不排序。
# 但用户真正要回答的问题是「哪个最快」——而这两个问题完全不同：
#
#   实测（2026-12-13，Windows）：全部返回 200，在旧版眼里「全都可用」，
#   用户无从判断该选哪个。
#     直连            282-300 KB/s
#     ghproxy.imciel  147-172 KB/s
#     ghproxy.net      25-31 KB/s   ← 清单第一顺位
#     gh-proxy.com     19-44 KB/s
#
# 现在测的是「固定窗口内传了多少字节」，直接可比，并标出最快的那个。
# 探测目标就是各工具真正会请求的端点，而不是站点首页。

Set-StrictMode -Version Latest

$script:NSW_BENCH_LABEL_WIDTH = 24

function Write-NswBenchRow {
    param([string]$Label, [string]$Result, [string]$Note = '')
    # 第三个参数可选：补充说明（如「超时」），跟在结果列后面
    if ($Note) {
        Write-Host ("    {0} {1} {2}" -f (Format-NswPad -Text $Label -Width $script:NSW_BENCH_LABEL_WIDTH), $Result, $Note)
    } else {
        Write-Host ("    {0} {1}" -f (Format-NswPad -Text $Label -Width $script:NSW_BENCH_LABEL_WIDTH), $Result)
    }
}

# 速度的显示：字节/秒 → KB/s（1 位小数）
function Get-NswBenchSpeed {
    param([int64]$BytesPerSec)
    if ($BytesPerSec -le 0) { return '       -' }
    return ('{0,8:F1}' -f ($BytesPerSec / 1024))
}

# 下载大小的显示：字节 → KB
function Get-NswBenchBytes {
    param([int64]$Bytes)
    if ($Bytes -le 0) { return '     -' }
    return ('{0,6:F0}' -f ($Bytes / 1024))
}

# 不可用 / 不完整的原因：按 curl 退出码与 HTTP 码区分
function Get-NswBenchFail {
    param([string]$Code, [int]$Rc)
    switch ($Rc) {
        18 { return "$($script:NSW_C_YELLOW)中途被掐断$($script:NSW_C_RESET)" }
        28 { return "$($script:NSW_C_YELLOW)超时$($script:NSW_C_RESET)" }
        default { return "$($script:NSW_C_YELLOW)HTTP $Code$($script:NSW_C_RESET)" }
    }
}

function Invoke-NswBench {
    param([string]$Family = 'github')

    if ($Family -notin @('github', 'npm', 'pypi')) {
        Write-NswErr "未知家族: $Family（可选 github|npm|pypi）"
        return 2
    }

    Write-NswBanner -Title "nsw $script:NSW_VERSION" -Subtitle "候选路线实测（$Family）"

    # 实测（并发；总耗时 ≈ 最慢的那一个候选）
    Invoke-NswRouteMeasure -Family @($Family) | Out-Null
    $rows = Get-NswRouteRows -Family $Family

    Write-NswHead '源'
    Write-NswTableHead -C1 '源' -C2 '速度 KB/s' -C3 '大小' -W1 $script:NSW_BENCH_LABEL_WIDTH -W2 10
    Write-NswRule

    $usable = 0
    $total = 0
    $hasProxy = $false
    $fastest = ''
    $fastestSpeed = 0

    foreach ($row in $rows) {
        $f = $row.Split('|')
        $kind = $f[1]
        $name = $f[2]
        $speed = [int64]$f[3]
        $bytes = [int64]$f[4]
        $code = $f[5]
        $rc = [int]$f[6]
        $level = [int]$f[7]

        $total++
        $label = $name
        if ($kind -eq 'direct') { $label = '直连' }
        if ($kind -eq 'proxy') { $label = "代理 $name"; $hasProxy = $true }

        if ($level -le 1 -and $speed -gt 0) {
            $usable++
            if ($fastest -eq '' -or $speed -gt $fastestSpeed) {
                $fastest = $label
                $fastestSpeed = $speed
            }
            if ($level -eq 1) {
                # 级别 1 = 窗口内没传完：速度读数是实测值，但克隆大仓库会 early EOF
                Write-NswBenchRow $label ((Get-NswBenchSpeed -BytesPerSec $speed) + ' ' + (Get-NswBenchBytes -Bytes $bytes)) (Get-NswBenchFail -Code $code -Rc $rc)
            } else {
                Write-NswBenchRow $label ((Get-NswBenchSpeed -BytesPerSec $speed) + ' ' + (Get-NswBenchBytes -Bytes $bytes))
            }
        } else {
            Write-NswBenchRow $label (Get-NswBenchFail -Code $code -Rc $rc)
        }
    }

    # 代理没在监听时补一行（它是通道，不是「源」，但用户会想知道）
    if (-not $hasProxy) {
        $total++
        Write-NswBenchRow '代理' "$($script:NSW_C_YELLOW)✗ 未运行$($script:NSW_C_RESET)"
    }

    Write-Host ''
    if ($usable -eq 0) {
        Write-NswErr "$total 条候选路线全部不可用，请检查网络或 mirrors.conf"
        return 1
    }
    if ($fastest -ne '') {
        Write-NswOk "最快：$fastest（$([int]($fastestSpeed / 1024)) KB/s）"
    }
    if ($usable -lt $total) {
        Write-NswWarn "$usable/$total 条路线可用"
    }
    Write-NswNote 'nsw use default 会按这个实测结果选路（而不是按 mirrors.conf 的顺序）'
    return 0
}
