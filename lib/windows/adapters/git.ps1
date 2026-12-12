# git 适配器：http.proxy + url.<base>.insteadOf
# 与 bash 版 lib/adapters/git.sh 逻辑一致（坑 1/2/3/4/5/6/7/8/9/10）。
#
# 契约: Clean / Apply-Proxy / Apply-Mirror / Detect

Set-StrictMode -Version Latest

# git 的 stdout 必须吞掉：适配器函数只应返回查询结果，
# 否则 git 的输出会混进调用方的返回值（例如 status 的表格）。
function Invoke-NswGit {
    param([Parameter(ValueFromRemainingArguments = $true)][string[]]$GitArgs)
    $out = & git @GitArgs 2>$null
    return ($out | Where-Object { $_ -ne $null -and $_ -ne '' })
}

# 传输调优参数。early EOF 由并发引起，与通道无关，因此代理与镜像两条通道都写。
function Set-NswGitTuning {
    Invoke-NswGit config --global http.maxRequests 1    | Out-Null   # 坑 9
    Invoke-NswGit config --global http.postBuffer 4294967296 | Out-Null
    Invoke-NswGit config --global http.lowSpeedLimit 0  | Out-Null   # 坑 10
    Invoke-NswGit config --global http.lowSpeedTime 999999 | Out-Null
}

# I1：清空本适配器可能写入的一切（含其它通道的规则）
function Clear-NswGit {
    Invoke-NswGit config --global --unset http.proxy  | Out-Null
    Invoke-NswGit config --global --unset https.proxy | Out-Null
    foreach ($k in @('http.maxrequests', 'http.postbuffer', 'http.lowspeedlimit', 'http.lowspeedtime')) {
        Invoke-NswGit config --global --unset $k | Out-Null
    }
    Clear-NswGitUrlRules
}

# I6：清理任意历史格式的 insteadOf 规则。
# 不能用 --unset-regexp：git 2.39 对含 "/" 的 section 名匹配不可靠（坑 8）。
# pushInsteadOf 也要清：它是坑 16 的产物，留着会挡住新规则。
function Clear-NswGitUrlRules {
    $keys = Invoke-NswGit config --global --name-only --get-regexp '^url\..*\.insteadof$'
    if ($keys) {
        foreach ($k in $keys) {
            Invoke-NswGit config --global --unset-all ($k -split ' ')[0] | Out-Null
        }
    }
    $pushKeys = Invoke-NswGit config --global --name-only --get-regexp '^url\..*\.pushinsteadof$'
    if ($pushKeys) {
        foreach ($k in $pushKeys) {
            Invoke-NswGit config --global --unset-all ($k -split ' ')[0] | Out-Null
        }
    }
    $sections = Invoke-NswGit config --global --name-only --get-regexp '^url\..*'
    if ($sections) {
        $uniq = @{}
        foreach ($s in $sections) {
            $name = ($s -split ' ')[0]
            $parent = $name -replace '\.[^.]*$', ''
            $uniq[$parent] = $true
        }
        foreach ($p in $uniq.Keys) {
            Invoke-NswGit config --global --remove-section $p | Out-Null
        }
    }
}

# 代理通道：显式写入 http.proxy（命令行工具不读 PAC，见坑 2）
# I4：传入的 URL 由 core 在运行时探测得到，适配器不假设端口
function Set-NswGitProxy {
    param([Parameter(Mandatory = $true)][string]$Url)
    Invoke-NswGit config --global --unset https.proxy | Out-Null
    Invoke-NswGit config --global http.proxy $Url | Out-Null
    Set-NswGitTuning
}

# 镜像通道
function Set-NswGitMirror {
    param([Parameter(Mandatory = $true)][string]$Name)

    $base = Get-NswMirrorBase -Family 'github' -Name $Name
    if (-not $base) { return $false }

    # I2：base 就是 URL 前缀，只允许以 "/" 结尾，不得附加任何数字/字符
    if (-not $base.EndsWith('/')) { $base = "$base/" }

    # I3：同一 base 的两条规则用 --add 累积为多值（拆成两个 section 会互相覆盖）
    Invoke-NswGit config --global --add "url.${base}.insteadOf" 'https://github.com/' | Out-Null
    Invoke-NswGit config --global --add "url.${base}.insteadOf" 'git@github.com:' | Out-Null
    # 坑 16：镜像不支持 push，必须让 push 走真实 GitHub。
    # pushInsteadOf 的优先级高于 insteadOf（git 选最长匹配，push 类规则先于 fetch 类），
    # 所以这里用"恒等"映射把 GitHub 地址映射回自己：
    #   fetch → insteadOf 命中 → 镜像
    #   push  → pushInsteadOf 命中 → 原地址（真实 GitHub）
    # 两条都要写：只写 https 那条，git@github.com: 形式的 push 仍会被劫持到镜像。
    Invoke-NswGit config --global --add 'url.https://github.com/.pushInsteadOf' 'https://github.com/' | Out-Null
    Invoke-NswGit config --global --add 'url.git@github.com:.pushInsteadOf' 'git@github.com:' | Out-Null
    Set-NswGitTuning
    return $true
}

# 当前生效通道: proxy | mirror:<name> | off
# insteadOf 优先于 http.proxy，因此先看规则（坑 7）
function Get-NswGitChannel {
    $key = Invoke-NswGit config --global --name-only --get-regexp '^url\..*\.insteadof$' | Select-Object -First 1
    if ($key) {
        $base = $key -replace '^url\.', ''
        $base = $base -replace '\.insteadof$', ''
        $name = Get-NswGitMirrorNameOf -Base $base
        if ($name) { return "mirror:$name" }
        return "mirror:$base"
    }
    $proxy = Invoke-NswGit config --global --get http.proxy
    if ($proxy) { return 'proxy' }
    return 'off'
}

# 由 base 反查镜像名
function Get-NswGitMirrorNameOf {
    param([string]$Base)

    $target = $Base.TrimEnd('/')
    foreach ($line in (Get-NswMirrorLines -Family 'github')) {
        $fields = $line.Split('|')
        $name = $fields[0]
        $b = $fields[1].TrimEnd('/')
        if ($b -eq $target) { return $name }
    }
    return ''
}

# 是否已有镜像改写规则（doctor 的冲突检查用）
function Test-NswGitHasMirrorRules {
    $key = Invoke-NswGit config --global --name-only --get-regexp '^url\..*\.insteadof$' | Select-Object -First 1
    return [bool]$key
}

# push 路径是否被镜像劫持（坑 16 的检测入口，doctor 用）
# 判据：镜像规则存在，但没有匹配的 pushInsteadOf 恒等规则。
# 缺了它，git push 会被改写到镜像地址，镜像不接受 push。
#
# 用 --get-regexp 取值再比对：git config --get-all <key> 返回的是**值**，
# 不是 key=value，直接拿它跟 key 比会永远不匹配。
# git 输出里的 key 名是小写（pushinsteadof），比对时也要用小写。
function Test-NswGitPushHijacked {
    if (-not (Test-NswGitHasMirrorRules)) { return $false }

    $pairs = Invoke-NswGit config --global --get-regexp '^url\..*\.pushinsteadof$'
    $wanted = @(
        'url.https://github.com/.pushinsteadof https://github.com/',
        'url.git@github.com:.pushinsteadof git@github.com:'
    )
    foreach ($w in $wanted) {
        if (-not ($pairs -contains $w)) { return $true }
    }
    return $false
}

# 实际连通性验证（nsw test git）：按当前通道探测 git 的 smart-http 端点
function Test-NswGitVerify {
    $ch = Get-NswGitChannel
    switch -Regex ($ch) {
        '^mirror:(.+)$' {
            $n = Get-NswMirrorBase -Family 'github' -Name $Matches[1]
            if (-not $n) { return '000 -' }
            $probeUrl = "${n}octocat/Hello-World.git/info/refs?service=git-upload-pack"
            return (Invoke-NswProbe -Url $probeUrl)
        }
        '^proxy$' {
            $proxy = Get-NswProxyHttpUrl
            if (-not $proxy) { return '000 -' }
            return (Invoke-NswProbe -Url 'https://github.com/octocat/Hello-World.git/info/refs?service=git-upload-pack' -Proxy $proxy)
        }
        default {
            return (Invoke-NswProbe -Url 'https://github.com/octocat/Hello-World.git/info/refs?service=git-upload-pack')
        }
    }
}

# 当前 http.proxy 的值（doctor / status 展示用）
function Get-NswGitProxyValue {
    return (Invoke-NswGit config --global --get http.proxy)
}
