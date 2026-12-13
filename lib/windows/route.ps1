# 选路层：实测各候选路线的真实速度，按实测结果择优。
#
# 与 bash 版 lib/route.sh 语义一致（逐条对应，输出格式也一致）。
#
# ── 为什么必须有这一层 ──────────────────────────────────────
# 镜像的可用性与速度都**随时间与网络变化**，而 mirrors.conf 里的优先级
# 只是某一天的静态快照。同一台机器上，两次实测的结果可以完全相反：
#
#   2026-12-13 上午（Windows 原生，载荷 = info/refs 端点）
#     直连            282-300 KB/s，首包 0.6s
#     ghproxy.imciel  147-172 KB/s，首包 1.1s
#     ghproxy.net      25-31 KB/s，首包 9.5s   ← 上一版清单的第一顺位
#     gh-proxy.com     19-44 KB/s，首包 10.9s
#
#   2026-12-13 下午（同一台机器，20 分钟后）
#     直连             12 KB/s，10s 都没传完（超时）
#     ghproxy.imciel  206 KB/s，完整传完
#     ghproxy.net     HTTP 500
#
# 「按清单顺序选」= 拿昨天的快照决定今天的路由 =
# 把用户从 300 KB/s 送到 25 KB/s，工具成了负优化。
# 所以选路必须由**当下这一次的实测**决定。
#
# ── 怎么测才算数 ────────────────────────────────────────────
# 1. 固定载荷：每个家族一个固定 URL，字节数与内容都一样才可比。
# 2. 固定窗口：curl --max-time 限死窗口，总耗时 ≈ 窗口（慢的那条）。
# 3. 吞吐 = 下载字节 / 总耗时。窗口内没传完也照样是有效读数。
# 4. 完整性用 **curl 退出码**判定，不用字节数：
#      0  = 完整传完
#      18 = 部分文件（连接被中途掐断）
#      28 = 超时（我们自己掐的，说明它慢）
#
# ── 可用性分级 ──────────────────────────────────────────────
#   0 完全可用：HTTP 200 + 退出码 0（完整传完）+ 载荷体积正常
#   1 部分可用：HTTP 200 + 收到了字节，但没传完（被掐断 / 超时）
#   2 不可用  ：HTTP 非 200，或一个字节都没拿到
#
# 先看级别、再看速度。这个顺序在实测里从不与「纯看速度」冲突：
# 级别 0 意味着吞吐 ≥ 载荷/窗口，级别 1 意味着吞吐 < 载荷/窗口，
# 级别 0 的速度必然不慢于级别 1。

Set-StrictMode -Version Latest

# 实测结果缓存：family|kind|name|速度|字节数|http_code|退出码|级别
$script:NSWRouteRows = @()

# 各家族的直连 origin（探测用；镜像的 base 由 mirrors.conf 给）
function Get-NswRouteDirectOrigin {
    param([string]$Family)
    switch ($Family) {
        'github' { return 'https://github.com/' }
        'pypi'   { return 'https://pypi.org/simple/' }
        'npm'    { return 'https://registry.npmjs.org/' }
        default  { return '' }
    }
}

# 拼 URL：base 补尾部 '/'，path 去首部 '/' —— 两边都要能拼
function Join-NswRouteUrl {
    param([string]$Base, [string]$Path)
    if (-not $Base) { return '' }
    if (-not $Base.EndsWith('/')) { $Base = "$Base/" }
    if ($Path.StartsWith('/')) { $Path = $Path.Substring(1) }
    return $Base + $Path
}

# 候选清单：<family>|<kind>|<name>|<url>|<proxy>
# kind: direct | mirror | proxy
#
# 代理不是「源」，但它是候选路线之一：走代理取直连地址。
# 只在端口真的在监听时才作为候选（配置残留但没人监听的不算）。
function Get-NswRouteCandidates {
    param([string[]]$Family)

    $list = New-Object 'System.Collections.Generic.List[string]'
    foreach ($fam in $Family) {
        $path = Get-NswMirrorProbePath -Family $fam
        if (-not $path) { continue }
        $base = Get-NswRouteDirectOrigin -Family $fam
        if (-not $base) { continue }

        $list.Add("$fam|direct|直连|" + (Join-NswRouteUrl -Base $base -Path $path) + "|")

        foreach ($line in (Get-NswMirrorLines -Family $fam)) {
            $fields = $line.Split('|')
            if ($fields.Count -lt 2) { continue }
            $list.Add("$fam|mirror|" + $fields[0] + "|" + (Join-NswRouteUrl -Base $fields[1] -Path $path) + "|")
        }
    }

    # 代理：走代理取直连地址
    $hp = Get-NswProxyEndpoint
    if ($hp -and (Test-NswHostPort -HostPort $hp)) {
        foreach ($fam in $Family) {
            $path = Get-NswMirrorProbePath -Family $fam
            if (-not $path) { continue }
            $base = Get-NswRouteDirectOrigin -Family $fam
            if (-not $base) { continue }
            $list.Add("$fam|proxy|" + $hp + "|" + (Join-NswRouteUrl -Base $base -Path $path) + "|http://$hp")
        }
    }

    return ,$list
}

# ── 测速一个候选 ────────────────────────────────────────────
# 输出 "<http_code> <下载字节> <总耗时秒> <curl 退出码>"
#
# mock：测试里注册 $script:NSWMockRouteSpeed（ hashtable：模式 → 结果串），
# 避免依赖真实网络。没注册时走真实 curl。
function Invoke-NswRouteSpeed {
    param(
        [Parameter(Mandatory = $true)][string]$Url,
        [string]$Proxy = ''
    )

    if (Test-Path 'variable:script:NSWMockRouteSpeed') {
        if ($null -ne $script:NSWMockRouteSpeed) {
            return (Get-NswRouteMockResult -Url $Url -Proxy $Proxy)
        }
    }

    $timeout = Get-NswConfigRoute -Name 'probe_timeout'
    if (-not $timeout) { $timeout = 10 }

    $curl = Get-NswCurlPath
    if (-not $curl) { return '000 0 0 1' }

    $curlArgs = @('-s', '-o', 'NUL', '--max-time', $timeout)
    if ($Proxy) { $curlArgs += @('-x', $Proxy) }
    $curlArgs += @('-w', '%{http_code} %{size_download} %{time_total}', $Url)

    try {
        $out = & $curl @curlArgs 2>$null
        $rc = $LASTEXITCODE
        if (-not $out) { return "000 0 0 $rc" }
        return (($out | Select-Object -Last 1).Trim() + " $rc")
    } catch {
        return '000 0 0 1'
    }
}

# mock 查表：模式 → 结果串
#
# 键是 **通配模式**（-like 匹配），不是子串 —— 镜像的 URL 里也含
# "github.com"（形如 https://ghproxy.net/https://github.com/...），
# 子串匹配分不清直连与镜像。
# 特殊键 'proxy' 只匹配走代理的请求（代理候选的 URL 与直连相同，
# 只是多一个 -x 参数，靠 URL 分不开）。
function Get-NswRouteMockResult {
    param(
        [Parameter(Mandatory = $true)][string]$Url,
        [string]$Proxy = ''
    )

    $mock = $script:NSWMockRouteSpeed
    if (-not $mock) { return '000 0 0 28' }

    if ($Proxy) {
        if ($mock.ContainsKey('proxy')) { return $mock['proxy'] }
        return '000 0 0 28'
    }

    foreach ($key in $mock.Keys) {
        if ($key -eq 'proxy') { continue }
        if ($Url -like $key) { return $mock[$key] }
    }
    return '000 0 0 28'
}

# ── 测速全部候选 ────────────────────────────────────────────
# 结果写入 $script:NSWRouteRows，每行：
#   "<family>|<kind>|<name>|<速度字节每秒>|<字节数>|<http_code>|<curl 退出码>|<可用级别>"
# 排序：级别升序（0 最先），同级速度降序。
#
# 并发方式：直接拉起多个 curl.exe 进程（.NET Process），统一等待。
# 串行的话总耗时 = 各候选超时之和（10s × 5 = 50s），
# 并发后总耗时 = 最慢的那一个（≈10s）。
# 不用 Start-Job：每个 job 要起一个 PowerShell 进程，几十秒开销。
function Invoke-NswRouteMeasure {
    param([string[]]$Family)

    $fams = @()
    foreach ($f in $Family) {
        if ($fams -notcontains $f) { $fams += $f }
    }
    if ($fams.Count -eq 0) { return $false }

    $candidates = Get-NswRouteCandidates -Family $fams
    if (-not $candidates -or $candidates.Count -eq 0) { return $false }

    $timeout = Get-NswConfigRoute -Name 'probe_timeout'
    if (-not $timeout) { $timeout = 10 }

    $curl = Get-NswCurlPath
    # mock 已注册时一律走 mock（不联网）
    $useMock = (Test-Path 'variable:script:NSWMockRouteSpeed') -and ($null -ne $script:NSWMockRouteSpeed)

    # 逐个候选起进程，全部起完再统一收结果
    $procs = @()
    foreach ($cand in $candidates) {
        $fields = $cand.Split('|')
        $url = $fields[3]
        $proxy = $fields[4]

        if ($useMock -or -not $curl) {
            $procs += [pscustomobject]@{ Cand = $cand; Proc = $null; Result = $null }
            continue
        }
        # ProcessStartInfo.Arguments 是单个字符串（PS 5.1 的 .NET Framework
        # 没有 ArgumentList 集合），含空格的 -w 格式串必须自己加引号。
        $argLine = '-s -o NUL --max-time ' + $timeout +
                   ' -w "%{http_code} %{size_download} %{time_total}"'
        if ($proxy) { $argLine += ' -x "' + $proxy + '"' }
        $argLine += ' "' + $url + '"'

        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $curl
        $psi.Arguments = $argLine
        $psi.UseShellExecute = $false
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.CreateNoWindow = $true

        $p = [System.Diagnostics.Process]::Start($psi)
        $procs += [pscustomobject]@{ Cand = $cand; Proc = $p; Result = $null }
    }

    # 收结果：先读完 stdout 再 WaitForExit（输出很小，不会撑满管道）
    foreach ($item in $procs) {
        if ($null -eq $item.Proc) {
            $fields = $item.Cand.Split('|')
            $item.Result = Invoke-NswRouteSpeed -Url $fields[3] -Proxy $fields[4]
            continue
        }
        $stdout = $item.Proc.StandardOutput.ReadToEnd()
        $item.Proc.StandardError.ReadToEnd() | Out-Null
        $item.Proc.WaitForExit()
        $rc = $item.Proc.ExitCode
        $stdout = ($stdout | Select-Object -Last 1)
        if (-not $stdout) { $item.Result = "000 0 0 $rc" } else { $item.Result = "$stdout $rc" }
        $item.Proc.Dispose()
    }

    # 整理结果
    $rows = @()
    foreach ($item in $procs) {
        $fields = $item.Cand.Split('|')
        $fam = $fields[0]
        $kind = $fields[1]
        $name = $fields[2]

        $res = $item.Result
        if (-not $res) { $res = '000 0 0 1' }
        $parts = ($res.Trim() -split '\s+')
        $code = $parts[0]
        $bytes = 0
        $total = 0.0
        $rc = 1
        if ($parts.Count -ge 4) {
            $bytes = [int64]$parts[1]
            $total = [double]$parts[2]
            $rc = [int]$parts[3]
        }

        $speed = 0
        if ($bytes -gt 0 -and $total -gt 0) { $speed = [int64]($bytes / $total) }

        $level = 2
        if ($code -eq '200' -and $bytes -gt 0) {
            if ($rc -eq 0) {
                # 完整传完。但还要防「小体积错误页冒充完整响应」
                $ref = Get-NswMirrorProbeSize -Family $fam
                if ($ref -and $bytes -lt ([int64]$ref / 4)) { $level = 2 } else { $level = 0 }
            } else {
                # 没传完（超时 / 被掐断）：速度读数有效，但克隆大仓库会 early EOF
                $level = 1
            }
        }

        $rows += "$fam|$kind|$name|$speed|$bytes|$code|$rc|$level"
    }

    # 排序：级别升序（0 最先），同级速度降序
    $script:NSWRouteRows = @($rows | Sort-Object -Property @(
        @{ Expression = { [int]$_.Split('|')[7] }; Ascending = $true },
        @{ Expression = { [int64]$_.Split('|')[3] }; Ascending = $false }
    ))

    return ($script:NSWRouteRows.Count -gt 0)
}

# 某家族的结果行
function Get-NswRouteRows {
    param([string]$Family)
    if (-not $script:NSWRouteRows) { return @() }
    return @($script:NSWRouteRows | Where-Object { $_.Split('|')[0] -eq $Family })
}

# ── 选最快的可用路线 ────────────────────────────────────────
# Get-NswRoutePick <family> [允许的 kind ...]
#   不给 kind → 允许全部（direct / mirror / proxy）
#   给了 kind → 只在这些 kind 里挑
#
# 返回一个对象：Kind / Name / Speed / Bytes / Rc / Level；无可用路线时返回 $null。
function Get-NswRoutePick {
    param(
        [Parameter(Mandatory = $true)][string]$Family,
        [string[]]$Kind = @()
    )

    $rows = Get-NswRouteRows -Family $Family
    if (-not $rows) { return $null }

    $best = $null
    foreach ($row in $rows) {
        $f = $row.Split('|')
        $k = $f[1]
        if ($Kind.Count -gt 0 -and ($Kind -notcontains $k)) { continue }
        $lv = [int]$f[7]
        if ($lv -gt 1) { continue }
        $sp = [int64]$f[3]
        if ($sp -le 0) { continue }

        $cand = [pscustomobject]@{ Kind = $k; Name = $f[2]; Speed = $sp; Bytes = [int64]$f[4]; Rc = [int]$f[6]; Level = $lv }
        if ($null -eq $best) { $best = $cand; continue }
        if ($lv -lt $best.Level) { $best = $cand; continue }
        if ($lv -eq $best.Level -and $sp -gt $best.Speed) { $best = $cand; continue }
        # 同级同速时优先 direct —— 选直连等于什么都不写，最稳
        if ($lv -eq $best.Level -and $sp -eq $best.Speed -and $k -eq 'direct') { $best = $cand }
    }
    return $best
}

# 某类路线的最快速度（字节/秒）；没有则输出 0
function Get-NswRouteKindSpeed {
    param(
        [string]$Family,
        [string]$Kind
    )

    $rows = Get-NswRouteRows -Family $Family
    $max = 0
    foreach ($row in $rows) {
        $f = $row.Split('|')
        if ($f[1] -ne $Kind) { continue }
        if ([int]$f[7] -gt 1) { continue }
        $sp = [int64]$f[3]
        if ($sp -gt $max) { $max = $sp }
    }
    return $max
}

# ── 提示：代理实测更快，但不该写进常驻配置 ──────────────────
# 代理是本地进程：写进 git 配置后它一退出，git 直接失败且不会回落。
# 所以实测时把代理算作候选，但常驻配置只落「直连 / 镜像」。
function Write-NswRouteProxyNote {
    param([string[]]$Family)

    foreach ($fam in $Family) {
        $proxySpeed = Get-NswRouteKindSpeed -Family $fam -Kind 'proxy'
        if ($proxySpeed -le 0) { continue }
        $best = Get-NswRouteKindSpeed -Family $fam -Kind 'direct'
        $m = Get-NswRouteKindSpeed -Family $fam -Kind 'mirror'
        if ($m -gt $best) { $best = $m }
        if ($proxySpeed -le $best) { continue }
        Write-NswNote "代理实测更快（$([int]($proxySpeed / 1024)) KB/s），但它是本地进程，未写入常驻配置"
        Write-NswNote "要全速请用 nsw clone（一次性）或 nsw use proxy"
        return
    }
}
