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

# auto → 实际通道。I5：代理探测不到时不设置任何代理。
function Resolve-NswChannel {
    param([string]$Channel)

    if ($Channel -ne 'auto') { return $Channel }

    if (Test-NswProxyAlive) { return 'proxy' }

    $fallback = Get-NswConfigGlobal -Name 'fallback'
    if (-not $fallback) { $fallback = 'mirror' }
    return $fallback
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

    $ch = Resolve-NswChannel -Channel $Want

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
            if (-not $Mirror) { $Mirror = Get-NswMirrorPreferred -Family $fam }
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
    Write-Host ''
    Write-Host ("  平台      {0}" -f (Get-NswPlatformName))

    $out = Get-NswPlatformProxy
    $fields = $out -split ' '
    $mode = $fields[0]
    $addr = if ($fields.Count -gt 1) { $fields[1] } else { '-' }
    $pac = if ($fields.Count -gt 2) { $fields[2] } else { '-' }

    switch ($mode) {
        'pac' { Write-Host ("  系统代理  PAC {0}" -f $pac) }
        { $_ -in @('http', 'https') } { Write-Host ("  系统代理  {0} {1}" -f $mode, $addr) }
        default { Write-Host '  系统代理  未开启' }
    }

    $hp = Get-NswProxyEndpoint
    $alive = $false
    if ($hp -and (Test-NswHostPort -HostPort $hp)) {
        Write-Host ("  代理状态  {0}运行中{1} {2}" -f $script:NSW_C_GREEN, $script:NSW_C_RESET, $hp)
        $alive = $true
    } else {
        $suffix = ''
        if ($hp) { $suffix = " ($hp 无响应)" }
        Write-Host ("  代理状态  {0}未运行{1}{2}" -f $script:NSW_C_YELLOW, $script:NSW_C_RESET, $suffix)
    }

    Write-NswHead '工具'
    Write-Host '  工具      当前通道      生效方式'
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
                $ch = 'proxy!'
                $detail = "$detail 端口无响应，请求会直接失败"
                $broken = $true
            }
        }

        # 意图为 auto 时，标出此刻 auto 会解析成哪个通道
        if ($intent -eq 'auto') {
            $intent = "auto→$(Resolve-NswChannel -Channel 'auto')"
        }

        Write-NswRow -Name $t -Channel $ch -Detail "$detail [$intent]"
    }

    Write-Host ''
    Write-Host '  系统代理只管浏览器：命令行工具不读 PAC，必须显式配置——这正是 nsw 的作用。'
    if ($broken) {
        Write-Host ("  {0}配置仍指向已关闭的代理，git 等工具此刻会直接连不上；{1}" -f $script:NSW_C_YELLOW, $script:NSW_C_RESET)
        Write-Host ("  {0}执行 nsw use default 回到镜像通道，或 nsw use off 直连。{1}" -f $script:NSW_C_YELLOW, $script:NSW_C_RESET)
    } elseif (-not $alive) {
        Write-Host '  代理未运行；镜像通道不受影响，需要全速时再启动代理并执行 nsw use proxy。'
    }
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

    foreach ($t in $tools) {
        # default：回到每个工具各自的出厂策略（git=mirror / npm=off / pip=mirror）
        $want = if ($ch -eq 'default') { Get-NswToolDefault -Name $t } else { $ch }

        if (-not (Invoke-NswApplyTool -Tool $t -Want $want -Mirror $mirror)) {
            Write-NswErr "${t}: 切换失败"
            return 1
        }
        Set-NswConfigTool -Name $t -Value $want

        switch ($script:NSW_APPLIED_CHANNEL) {
            'proxy' {
                Write-NswOk "$t → proxy（$(Get-NswProxyEndpoint)）"
            }
            'mirror' {
                Write-NswOk "$t → mirror ($($script:NSW_APPLIED_MIRROR))"
            }
            default {
                Write-NswOk "$t → off（直连）"
            }
        }

        if ($t -eq 'npm' -and $script:NSW_APPLIED_CHANNEL -eq 'proxy') {
            Write-NswWarn 'npm 官方源直连 1.59MB/s，走代理实测仅 225KB/s —— 确认这是你要的'
        }
    }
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

    # 一次性自动选路，不受当前通道配置影响：代理活着就全速跑，否则走镜像
    $hp = Get-NswProxyEndpoint
    if ($hp -and (Test-NswHostPort -HostPort $hp)) {
        # 代理通道下 git@ 形式必须转成 HTTPS，否则会走 SSH 绕过代理（坑 1）
        if ($url -like 'git@github.com:*') {
            $url = "https://github.com/$($url.Substring(15))"
        }
        Write-NswInfo "通道: 代理 http://$hp"
        & git -c "http.proxy=http://$hp" `
            -c http.maxRequests=1 -c http.postBuffer=4294967296 `
            -c http.lowSpeedLimit=0 -c http.lowSpeedTime=999999 `
            clone $url @gitArgs
        return $LASTEXITCODE
    }

    $base = Get-NswMirrorBase -Family 'github' -Name (Get-NswMirrorPreferred -Family 'github')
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
    Write-NswInfo "通道: 镜像 $base（代理未运行）"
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
