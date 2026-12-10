# doctor：只查「配置冲突与残留」，不做全面体检。
# 每条检查都对应一个真实踩过的坑，命中即说明当前配置会让 nsw 的切换失效。
#
# 与 bash 版 lib/doctor.sh 一致。

Set-StrictMode -Version Latest

function Invoke-NswDoctor {
    $problems = 0

    Write-NswHead '配置检查'
    Write-NswRule

    # 1. insteadOf 与 http.proxy 并存：insteadOf 抢先生效，代理形同虚设（坑 7 / I1）
    $rules = ''
    if (Test-NswGitHasMirrorRules) {
        $rules = (Invoke-NswGit config --global --get-regexp '^url\..*\.insteadof$') -join "`n"
    }
    $proxy = Get-NswGitProxyValue
    if ($rules -and $proxy) {
        Write-NswWarn 'git 同时存在 insteadOf 规则与 http.proxy（规则会抢先匹配，代理失效）'
        foreach ($r in ($rules -split "`n")) { Write-Host "      $r" }
        $problems++
    } else {
        Write-NswOk 'git 未出现 insteadOf 与 http.proxy 叠加'
    }

    # 2. 死代理：端口不再监听却仍写着 http.proxy（坑 4 / I5）
    if ($proxy) {
        $hp = $proxy -replace '^[a-zA-Z]+://', ''
        if (Test-NswHostPort -HostPort $hp) {
            Write-NswOk "git http.proxy $proxy 端口存活"
        } else {
            Write-NswWarn "git http.proxy $proxy 端口无响应（代理已重启或换节点）→ 执行 nsw use default"
            $problems++
        }
    } else {
        Write-NswOk 'git 未设置失效代理'
    }

    # 3. HTTPS 被改写成 SSH：协议静默降级，直接绕过代理（坑 1）
    #    注意只能看 section 名（base 以 git@ 开头），不能看 insteadOf 的值
    $sshRule = Invoke-NswGit config --global --name-only --get-regexp '^url\.git@github\.com:' | Select-Object -First 1
    if ($sshRule) {
        Write-NswWarn '存在把 HTTPS 改写成 SSH 的 insteadOf 规则（会让 git 绕过一切代理）'
        $problems++
    } else {
        Write-NswOk '无 HTTPS→SSH 改写残留'
    }

    # 4. 传输调优参数缺失：代理下并发会导致 early EOF（坑 9 / 坑 10）
    if ((Get-NswGitChannel) -eq 'off') {
        Write-NswOk 'git 走直连，无需传输调优参数'
    } elseif ((Invoke-NswGit config --global --get http.maxRequests) -eq '1' -and
              (Invoke-NswGit config --global --get http.lowSpeedLimit) -eq '0') {
        Write-NswOk 'git 传输调优参数齐全（maxRequests=1 / lowSpeedLimit=0）'
    } else {
        Write-NswWarn 'git 缺少传输调优参数，长连接可能 early EOF → 执行 nsw use default 补齐'
        $problems++
    }

    # 5. 各工具「意图 vs 实际」漂移
    foreach ($tool in $script:NSW_TOOLS) {
        $intent = Get-NswConfigToolOrDefault -Name $tool
        $raw = switch ($tool) {
            'git' { Get-NswGitChannel }
            'npm' { Get-NswNpmChannel }
            'pip' { Get-NswPipChannel }
        }
        $ch = $raw.Split(':')[0]

        if ($tool -eq 'npm' -and $intent -eq 'off' -and $ch -eq 'proxy') {
            Write-NswWarn 'npm 配置为直连但仍残留代理设置（实测会慢 7 倍）→ 执行 nsw use off npm'
            $problems++
        } elseif ($intent -eq 'mirror' -and $ch -ne 'mirror') {
            Write-NswWarn "$tool 配置为 mirror 但实际未走镜像 → 执行 nsw use mirror $tool"
            $problems++
        } else {
            Write-NswOk "$tool 配置（$intent）与实际（$(if ($raw) { $raw } else { 'off' })）一致"
        }
    }

    Write-Host ''
    if ($problems -gt 0) {
        Write-NswErr "发现 $problems 个问题，建议执行 nsw use default 重新下发配置"
        return 1
    }
    Write-NswOk '未发现配置冲突'
    return 0
}
