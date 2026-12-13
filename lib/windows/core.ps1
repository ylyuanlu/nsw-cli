# 核心层：通道状态机 · 切换不变量 · 输出格式
#
# 与 bash 版 lib/core.sh 一一对应。
# 状态来源：
#   意图（想走什么通道） → ~/.config/nsw/config.ini 的 [tools]
#   实际（真的走什么）   → 各适配器的 detect 读真实配置
# 不维护额外的 state 文件，避免与真实配置漂移。

Set-StrictMode -Version Latest

$script:NSW_TOOLS = @('git', 'npm', 'pip')

# 应用结果：供调用方展示
$script:NSW_APPLIED_CHANNEL = ''
$script:NSW_APPLIED_MIRROR = ''

# 实测选出的镜像名（auto / mirror 通道用；由 Resolve-NswChannel 写入）
$script:NSW_ROUTE_MIRROR = ''

function Test-NswChannelValid {
    param([string]$Channel)
    return ($Channel -in @('auto', 'proxy', 'mirror', 'off', 'default'))
}

function Get-NswToolFamily {
    param([string]$Tool)
    switch ($Tool) {
        'git' { return 'github' }
        'npm' { return 'npm' }
        'pip' { return 'pypi' }
        default { return $Tool }
    }
}

# ── 选路 ────────────────────────────────────────────────────
# auto → 实际通道。第二个参数是工具名（auto 需要按家族实测）。
#
# 实测结果从 $script:NSWRouteRows 里读（由 Invoke-NswRouteMeasure 预先填好）。
# 没测过（没有可用候选）时退回直连：写死的镜像可能很慢，
# 而「什么都不写」至少保证工具保持原生行为。
#
# 候选包含代理（端口在监听时）：代理也是一条真实可走的路，
# 只是它是**本地进程**，退出后写死的 http.proxy 会让 git 直接失败。
# 所以 status 会标注 proxy!、doctor 会检查它 —— 但选路时它和其他候选
# 一样按实测速度参与比较，不因为「它是代理」就自动优先。
function Resolve-NswChannel {
    param(
        [string]$Channel,
        [string]$Tool = ''
    )

    $script:NSW_ROUTE_MIRROR = ''
    if ($Channel -ne 'auto') { return $Channel }

    if ($Tool) {
        $fam = Get-NswToolFamily -Tool $Tool
        $route = Get-NswRoutePick -Family $fam
        if ($route) {
            switch ($route.Kind) {
                'direct' {
                    # 选直连 = 什么都不写 = 工具保持原生行为（最稳）
                    return 'auto-direct'
                }
                'mirror' {
                    $script:NSW_ROUTE_MIRROR = $route.Name
                    return 'mirror'
                }
                'proxy' {
                    return 'proxy'
                }
            }
        }
        # 没有任何候选通过实测
        $fallback = Get-NswConfigGlobal -Name 'fallback'
        if ($fallback -eq 'mirror') { return 'mirror' }
        return 'auto-direct'
    }

    $fallback = Get-NswConfigGlobal -Name 'fallback'
    if ($fallback -eq 'mirror') { return 'mirror' }
    return 'auto-direct'
}

# 单个工具切换。I1：先全清、再写入。
function Invoke-NswApplyTool {
    param(
        [Parameter(Mandatory = $true)][string]$Tool,
        [Parameter(Mandatory = $true)][string]$Want,
        [string]$Mirror = ''
    )

    $script:NSW_APPLIED_CHANNEL = ''
    $script:NSW_APPLIED_MIRROR = ''

    $ch = Resolve-NswChannel -Channel $Want -Tool $Tool

    # I1：无论目标通道是什么，先清掉所有通道的残留
    switch ($Tool) {
        'git' { Clear-NswGit }
        'npm' { Clear-NswNpm }
        'pip' { Clear-NswPip }
    }

    switch ($ch) {
        'proxy' {
            $url = Get-NswProxyHttpUrl
            if (-not $url -or -not (Test-NswProxyAlive)) {
                # I5：探测不到就不写，保持直连
                $script:NSW_APPLIED_CHANNEL = 'off'
                Write-NswWarn "${Tool}: 探测不到可用代理，未设置任何代理（改为直连）"
                return $true
            }
            $ok = switch ($Tool) {
                'git' { Set-NswGitProxy -Url $url; $true }
                'npm' { Set-NswNpmProxy -Url $url; $true }
                'pip' { Set-NswPipProxy -Url $url; $true }
            }
            if (-not $ok) { return $false }
            $script:NSW_APPLIED_CHANNEL = 'proxy'
        }
        'mirror' {
            $fam = Get-NswToolFamily -Tool $Tool
            if (-not $Mirror) {
                # 没指定镜像 → 实测挑当前最快的那个。
                # 不能按清单顺序选：镜像速度随时间与网络变化，
                # 实测（2026-12-13）清单第一顺位 ghproxy.net 只有 25KB/s，
                # 而 ghproxy.imciel.com 有 172KB/s —— 按顺序选就是选了个慢 7 倍的。
                $Mirror = $script:NSW_ROUTE_MIRROR
                if (-not $Mirror) {
                    $picked = Get-NswRoutePick -Family $fam -Kind @('mirror')
                    if ($picked) { $Mirror = $picked.Name }
                }
                if (-not $Mirror) {
                    $Mirror = Get-NswMirrorPreferred -Family $fam
                }
            }
            if (-not $Mirror) {
                $script:NSW_APPLIED_CHANNEL = 'off'
                Write-NswWarn "${Tool}: 镜像清单为空，未做任何设置"
                return $true
            }
            $ok = switch ($Tool) {
                'git' { Set-NswGitMirror -Name $Mirror }
                'npm' { Set-NswNpmMirror -Name $Mirror }
                'pip' { Set-NswPipMirror -Name $Mirror }
            }
            if (-not $ok) { return $false }
            $script:NSW_APPLIED_CHANNEL = 'mirror'
            $script:NSW_APPLIED_MIRROR = $Mirror
        }
        'auto-direct' {
            # auto 实测后选了直连：什么都不写，工具保持原生行为。
            # 直连既不依赖代理也不依赖镜像 —— 代理退出、镜像宕机都不影响。
            $script:NSW_APPLIED_CHANNEL = 'off'
        }
        default {
            $script:NSW_APPLIED_CHANNEL = 'off'
        }
    }
    return $true
}

# 把 detect 的原始值转成展示用的两列：通道 / 生效方式
function Get-NswChannelDescription {
    param(
        [string]$Tool,
        [string]$Raw
    )

    switch ($Raw) {
        'proxy' {
            switch ($Tool) {
                'git' { return "proxy|http.proxy $(Get-NswGitProxyValue)" }
                'npm' { return 'proxy|npm config proxy' }
                'pip' { return 'proxy|pip config global.proxy' }
                default { return 'proxy|proxy' }
            }
        }
        { $_ -like 'mirror:*' } {
            return "mirror|$($Raw.Substring(7))"
        }
        default {
            return 'off|直连'
        }
    }
}

function Invoke-NswStatus {
    Write-NswBanner -Title "nsw $script:NSW_VERSION" -Subtitle '全景：系统代理 + 各工具当前通道'

    Write-NswHead '环境'
    Write-NswKv -Label '平台' -Value (Get-NswPlatformName) -Width 10

    $out = Get-NswPlatformProxy
    $fields = $out -split ' '
    $mode = $fields[0]
    $addr = if ($fields.Count -gt 1) { $fields[1] } else { '-' }
    $pac = if ($fields.Count -gt 2) { $fields[2] } else { '-' }

    switch ($mode) {
        'pac' { Write-NswKv -Label '系统代理' -Value "PAC $pac" -Width 10 }
        { $_ -in @('http', 'https') } { Write-NswKv -Label '系统代理' -Value "$mode $addr" -Width 10 }
        default { Write-NswKv -Label '系统代理' -Value '未开启' -Width 10 }
    }

    $hp = Get-NswProxyEndpoint
    $alive = $false
    if ($hp -and (Test-NswHostPort -HostPort $hp)) {
        Write-NswKv -Label '代理状态' -Value "$($script:NSW_C_GREEN)运行中$($script:NSW_C_RESET) $hp" -Width 10
        $alive = $true
    } else {
        $suffix = ''
        if ($hp) { $suffix = " ($hp 无响应)" }
        Write-NswKv -Label '代理状态' -Value "$($script:NSW_C_YELLOW)未运行$($script:NSW_C_RESET)$suffix" -Width 10
    }

    Write-NswHead '工具'
    Write-NswTableHead -C1 '工具' -C2 '当前通道' -C3 '生效方式' -W1 8 -W2 14
    Write-NswRule

    $broken = $false
    foreach ($t in $script:NSW_TOOLS) {
        $intent = Get-NswConfigToolOrDefault -Name $t
        $raw = switch ($t) {
            'git' { Get-NswGitChannel }
            'npm' { Get-NswNpmChannel }
            'pip' { Get-NswPipChannel }
        }
        $desc = Get-NswChannelDescription -Tool $t -Raw $raw
        $ch = $desc.Split('|')[0]
        $detail = $desc.Substring($desc.IndexOf('|') + 1)

        if ($ch -eq 'mirror') {
            $detail = "镜像 $detail"
        } elseif ($ch -eq 'proxy') {
            if (-not $detail) { $detail = 'http.proxy' }
            # 配置写着 proxy，但端口已经没有监听：此刻真正会发生的是连接失败
            if (-not $alive) {
                $ch = "$($script:NSW_C_YELLOW)proxy!$($script:NSW_C_RESET)"
                $detail = "$detail 端口无响应，请求会直接失败"
                $broken = $true
            }
        }

        # 意图为 auto 时标出「实测择优」——落点由每次下发时的实测决定，
        # 上面「当前通道」那一列就是上次实测的结果。
        if ($intent -eq 'auto') { $intent = 'auto（实测择优）' }

        Write-NswTableRow -C1 $t -C2 $ch -C3 "$detail [$intent]" -W1 8 -W2 14
    }

    Write-NswHead '说明'
    Write-NswNote '系统代理只管浏览器：命令行工具不读 PAC，必须显式配置——这正是 nsw 的作用。'
    if ($broken) {
        Write-NswNote "$($script:NSW_C_YELLOW)配置仍指向已关闭的代理，git 等工具此刻会直接连不上。$($script:NSW_C_RESET)"
        Write-NswNote "$($script:NSW_C_YELLOW)执行 nsw use default 回到镜像通道，或 nsw use off 直连。$($script:NSW_C_RESET)"
    } elseif (-not $alive) {
        Write-NswNote '代理未运行；镜像通道不受影响，需要全速时再启动代理并执行 nsw use proxy。'
    }
    Write-NswNote 'auto = 每次下发都实测直连与各镜像，取当下最快的；想看实测结果用 nsw bench。'
    Write-Host ''
    return 0
}

function Invoke-NswUse {
    param([Parameter(ValueFromRemainingArguments = $true)][string[]]$Rest)

    if (-not $Rest -or -not $Rest[0]) {
        Write-NswErr '用法: nsw use <auto|proxy|mirror|off|default> [镜像名] [工具...]'
        return 2
    }

    $ch = $Rest[0]
    if (-not (Test-NswChannelValid -Channel $ch)) {
        Write-NswErr "未知通道: $ch（可选 auto|proxy|mirror|off|default）"
        return 2
    }

    $mirror = ''
    $tools = @()
    if ($Rest.Count -gt 1) {
        foreach ($a in $Rest[1..($Rest.Count - 1)]) {
            if ($a -in @('git', 'npm', 'pip')) {
                $tools += $a
            } else {
                $mirror = $a
            }
        }
    }
    if (-not $tools) { $tools = $script:NSW_TOOLS }

    if ($mirror) {
        Set-NswConfigGlobalMirror -Value $mirror
    }

    # ── 第一步：算出每个工具的目标通道 ──
    $wants = @()
    $families = @()
    foreach ($t in $tools) {
        # default：回到每个工具各自的出厂策略（git=auto / npm=off / pip=auto）
        $want = if ($ch -eq 'default') { Get-NswToolDefault -Name $t } else { $ch }
        $wants += [pscustomobject]@{ Tool = $t; Want = $want }

        # 需要实测的家族：auto，以及没指定镜像名的 mirror
        if ($want -eq 'auto') {
            $families += Get-NswToolFamily -Tool $t
        } elseif ($want -eq 'mirror' -and -not $mirror) {
            $families += Get-NswToolFamily -Tool $t
        }
    }
    $families = @($families | Select-Object -Unique)

    # ── 第二步：一次性测速（所有家族并发，总耗时 ≈ 最慢的一个候选）──
    if ($families.Count -gt 0) {
        Write-NswNote '实测各候选速度…'
        Invoke-NswRouteMeasure -Family $families | Out-Null
    }

    Write-NswBanner -Title "nsw $script:NSW_VERSION" -Subtitle '切换通道'
    foreach ($w in $wants) {
        $t = $w.Tool
        $want = $w.Want

        if (-not (Invoke-NswApplyTool -Tool $t -Want $want -Mirror $mirror)) {
            Write-NswErr "${t}: 切换失败"
            return 1
        }
        Set-NswConfigTool -Name $t -Value $want

        switch ($script:NSW_APPLIED_CHANNEL) {
            'proxy' {
                Write-NswOk "$t → $($script:NSW_C_CYAN)proxy$($script:NSW_C_RESET)（$(Get-NswProxyEndpoint)）"
            }
            'mirror' {
                Write-NswOk "$t → $($script:NSW_C_CYAN)mirror$($script:NSW_C_RESET) ($($script:NSW_APPLIED_MIRROR))"
            }
            default {
                Write-NswOk "$t → $($script:NSW_C_DIM)off$($script:NSW_C_RESET)（直连）"
            }
        }

        if ($t -eq 'npm' -and $script:NSW_APPLIED_CHANNEL -eq 'proxy') {
            Write-NswWarn 'npm 官方源直连 1.59MB/s，走代理实测仅 225KB/s —— 确认这是你要的'
        }
    }

    # 代理实测更快时给一句提示：代理是本地进程，不写进常驻配置
    if ($families.Count -gt 0) {
        Write-NswRouteProxyNote -Family $families
    }
    Write-Host ''
    return 0
}

function Invoke-NswClone {
    param([Parameter(ValueFromRemainingArguments = $true)][string[]]$Rest)

    if (-not $Rest -or -not $Rest[0]) {
        Write-NswErr '用法: nsw clone <仓库地址> [git clone 参数...]'
        return 2
    }

    $url = $Rest[0]
    $gitArgs = @()
    if ($Rest.Count -gt 1) { $gitArgs = $Rest[1..($Rest.Count - 1)] }

    # 一次性自动选路，不受当前通道配置影响：
    # 实测直连 / 各镜像 / 代理，取当下最快的一条。
    # 代理是本地进程，但 clone 是一次性的 —— 退出后不留任何配置。
    Invoke-NswRouteMeasure -Family @('github') | Out-Null
    $route = Get-NswRoutePick -Family 'github'

    if ($route -and $route.Kind -eq 'proxy') {
        $hp = $route.Name
        if ($hp -and (Test-NswHostPort -HostPort $hp)) {
            # 代理通道下 git@ 形式必须转成 HTTPS，否则会走 SSH 绕过代理（坑 1）
            if ($url -like 'git@github.com:*') {
                $url = "https://github.com/$($url.Substring(15))"
            }
            Write-NswNote "通道  $($script:NSW_C_CYAN)代理$($script:NSW_C_RESET)  http://$hp（实测最快）"
            & git -c "http.proxy=http://$hp" `
                -c http.maxRequests=1 -c http.postBuffer=4294967296 `
                -c http.lowSpeedLimit=0 -c http.lowSpeedTime=999999 `
                clone $url @gitArgs
            return $LASTEXITCODE
        }
    }

    if (-not $route -or $route.Kind -eq 'direct') {
        Write-NswNote "通道  $($script:NSW_C_CYAN)直连$($script:NSW_C_RESET)  github.com（实测最快）"
        & git -c http.proxy= -c https.proxy= `
            -c http.maxRequests=1 -c http.postBuffer=4294967296 `
            -c http.lowSpeedLimit=0 -c http.lowSpeedTime=999999 `
            clone $url @gitArgs
        return $LASTEXITCODE
    }

    # 镜像
    $base = Get-NswMirrorBase -Family 'github' -Name $route.Name
    if (-not $base) {
        Write-NswErr '探测不到代理，且镜像清单为空'
        return 1
    }

    if ($url -like 'https://github.com/*') {
        $target = "$base$($url.Substring(19))"
    } elseif ($url -like 'git@github.com:*') {
        $target = "$base$($url.Substring(15))"
    } else {
        $target = $url
    }
    Write-NswNote "通道  $($script:NSW_C_CYAN)镜像$($script:NSW_C_RESET)  $base（实测最快：$($route.Name)）"
    # 显式清空代理：gitconfig 里可能还留着上一轮写入的 http.proxy
    & git -c http.proxy= -c https.proxy= `
        -c http.maxRequests=1 -c http.postBuffer=4294967296 `
        -c http.lowSpeedLimit=0 -c http.lowSpeedTime=999999 `
        clone $target @gitArgs
    return $LASTEXITCODE
}

function Invoke-NswTest {
    param([Parameter(ValueFromRemainingArguments = $true)][string[]]$Rest)

    $tool = if ($Rest) { $Rest[0] } else { '' }
    if ($tool -notin @('git', 'npm', 'pip')) {
        Write-NswErr '用法: nsw test <git|npm|pip>'
        return 2
    }

    $ch = switch ($tool) {
        'git' { Get-NswGitChannel }
        'npm' { Get-NswNpmChannel }
        'pip' { Get-NswPipChannel }
    }
    if (-not $ch) { $ch = 'off' }

    $result = switch ($tool) {
        'git' { Test-NswGitVerify }
        'npm' { Test-NswNpmVerify }
        'pip' { Test-NswPipVerify }
    }
    if (-not $result) { $result = '000 -' }
    $code = $result.Split(' ')[0]
    $time = $result.Substring($result.IndexOf(' ') + 1)

    switch ($code) {
        { $_ -in @('200', '301', '302', '303', '307') } {
            Write-NswOk "$tool [$ch] 通道可用（HTTP $code，${time}s）"
            return 0
        }
        '000' {
            Write-NswErr "$tool [$ch] 无法连通（超时或 DNS 失败）"
            return 1
        }
        default {
            Write-NswErr "$tool [$ch] 响应异常（HTTP $code）"
            return 1
        }
    }
}
