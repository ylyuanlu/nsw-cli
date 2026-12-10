# bench：只探测「候选通道此刻是否可用」，不做测速排名。
# 探测目标就是 git 真正请求的 smart-http 端点，而不是站点首页。
#
# 与 bash 版 lib/bench.sh 一致。

Set-StrictMode -Version Latest

$script:NSW_PROBE_PATH = 'octocat/Hello-World.git/info/refs?service=git-upload-pack'

function Write-NswBenchRow {
    param([string]$Label, [string]$Result)
    Write-Host ("  {0,-24} {1}" -f $Label, $Result)
}

function Get-NswBenchVerdict {
    param([string]$Code, [string]$Time)

    switch ($Code) {
        '200' { return "$($script:NSW_C_GREEN)✓ 可用$($script:NSW_C_RESET) ${Time}s" }
        '429' { return "$($script:NSW_C_YELLOW)⚠ 限流 429$($script:NSW_C_RESET)" }
        '000' { return "$($script:NSW_C_RED)✗ 不可达$($script:NSW_C_RESET)" }
        default { return "$($script:NSW_C_RED)✗ HTTP $Code$($script:NSW_C_RESET)" }
    }
}

function Invoke-NswBench {
    Write-NswHead '候选通道'
    Write-NswBenchRow '通道' '探测结果'
    Write-NswRule

    $usable = 0
    $total = 0

    $total++
    $hp = Get-NswProxyEndpoint
    if ($hp -and (Test-NswHostPort -HostPort $hp)) {
        $res = Invoke-NswProbe -Url "https://github.com/$($script:NSW_PROBE_PATH)" -Proxy "http://$hp"
        $code = $res.Split(' ')[0]
        $time = $res.Substring($res.IndexOf(' ') + 1)
        Write-NswBenchRow "proxy $hp" (Get-NswBenchVerdict -Code $code -Time $time)
        if ($code -eq '200') { $usable++ }
    } else {
        Write-NswBenchRow 'proxy' ("$($script:NSW_C_YELLOW)✗ 未运行$($script:NSW_C_RESET)")
    }

    foreach ($line in (Get-NswMirrorLines -Family 'github')) {
        $fields = $line.Split('|')
        $name = $fields[0]
        $base = $fields[1]
        $total++
        $res = Invoke-NswProbe -Url "${base}$($script:NSW_PROBE_PATH)"
        $code = $res.Split(' ')[0]
        $time = $res.Substring($res.IndexOf(' ') + 1)
        Write-NswBenchRow "mirror $name" (Get-NswBenchVerdict -Code $code -Time $time)
        if ($code -eq '200') { $usable++ }
        # 镜像有频率限制（坑 11），探测之间留间隔
        Start-Sleep -Seconds 1
    }

    Write-Host ''
    if ($usable -eq 0) {
        Write-NswErr "$total 个候选通道全部不可用，请检查网络或 mirrors.conf"
        return 1
    }
    if ($usable -lt $total) {
        Write-NswWarn "$usable/$total 个通道可用；nsw use mirror 可切到镜像，nsw clone 会自动选路"
        return 0
    }
    Write-NswOk "全部 $total 个通道可用"
    return 0
}
