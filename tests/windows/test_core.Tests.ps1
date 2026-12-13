# 核心层：通道状态机、按工具差异化、切换不变量

BeforeAll {
    . (Join-Path $PSScriptRoot 'helpers.ps1')
}

Describe '通道校验' {
    It '接受合法通道' {
        Test-NswChannelValid -Channel 'proxy' | Should -BeTrue
        Test-NswChannelValid -Channel 'mirror' | Should -BeTrue
        Test-NswChannelValid -Channel 'auto' | Should -BeTrue
        Test-NswChannelValid -Channel 'off' | Should -BeTrue
        Test-NswChannelValid -Channel 'default' | Should -BeTrue
    }

    It '拒绝非法通道' {
        Test-NswChannelValid -Channel '不存在的通道' | Should -BeFalse
    }
}

Describe 'Resolve-NswChannel' {
    It 'auto 选实测最快的路线' {
        # 代理 1 秒（最快）、直连 5 秒 → auto 选代理
        Set-NswMockProxyUp -Port 51081
        Set-NswMockRouteSpeed -Map @{
            'https://github.com/*' = '200 279132 5.0 0'
            'proxy'               = '200 279132 1.0 0'
        }
        Invoke-NswRouteMeasure -Family @('github') | Out-Null

        Resolve-NswChannel -Channel 'auto' -Tool 'git' | Should -Be 'proxy'
        Clear-NswMockRouteSpeed
    }

    It 'auto 在代理不可用时降级为实测选出的路线（I5）' {
        Set-NswMockProxyDown -Port 51081
        # 重新实测：代理不可用时不在候选里
        Invoke-NswRouteMeasure -Family @('github') | Out-Null

        Resolve-NswChannel -Channel 'auto' -Tool 'git' | Should -Be 'mirror'
    }
    It '非 auto 通道原样返回' {
        Set-NswMockProxyDown -Port 51081
        Resolve-NswChannel -Channel 'mirror' -Tool 'git' | Should -Be 'mirror'
        Resolve-NswChannel -Channel 'off' -Tool 'git' | Should -Be 'off'
    }
}

Describe '工具家族映射' {
    It 'git 映射到 github' {
        Get-NswToolFamily -Tool 'git' | Should -Be 'github'
    }
    It 'npm 映射到 npm' {
        Get-NswToolFamily -Tool 'npm' | Should -Be 'npm'
    }
    It 'pip 映射到 pypi' {
        Get-NswToolFamily -Tool 'pip' | Should -Be 'pypi'
    }
}

Describe 'use default' {
    It '按出厂策略下发：git 实测择优 / npm 直连 / pip 实测择优' {
        Set-NswMockProxyDown -Port 51081
        # 直连慢、镜像快 → 落到镜像上
        Set-NswMockRouteSpeed -Map @{
            'https://github.com/*'             = '200 279132 5.0 0'
            '*ghproxy.imciel.com/*'           = '200 279132 1.0 0'
            'https://pypi.org/simple/*'       = '200 538021 5.0 0'
            '*pypi.tuna.tsinghua.edu.cn/*'    = '200 391865 1.0 0'
        }

        Invoke-NswUse -Rest @('default') | Should -Be 0

        # git 落镜像改写规则，且不含 http.proxy
        # 正则要精确到 .insteadof 结尾：写成 'insteadof' 会连 pushInsteadOf 一起匹配
        $rules = Invoke-NswGit config --global --get-regexp '^url\..*\.insteadof$'
        $rules | Should -Not -BeNullOrEmpty
        ($rules -join ' ') | Should -Match 'ghproxy\.imciel\.com'
        (Invoke-NswGit config --global --get http.proxy) | Should -BeNullOrEmpty

        # npm 回 off
        (Invoke-NswNpm config get proxy) | Should -Be 'null'

        # pip 回镜像
        (Invoke-NswPip config --user get global.index-url) | Should -Be 'https://pypi.tuna.tsinghua.edu.cn/simple'

        Clear-NswMockRouteSpeed
    }

    It 'git 镜像规则用 --add 累积成两条多值（I3）' {
        Set-NswMockProxyUp -Port 51081
        Invoke-NswUse -Rest @('mirror', 'ghproxy.net', 'git') | Should -Be 0

        $rules = Invoke-NswGit config --global --get-regexp '^url\..*\.insteadof$'
        @($rules).Count | Should -Be 2
        ($rules -join ' ') | Should -Match 'https://github\.com/'
        ($rules -join ' ') | Should -Match 'git@github\.com:'
    }

    It '镜像 base 不附加任何后缀（I2）' {
        Set-NswMockProxyUp -Port 51081
        Invoke-NswUse -Rest @('mirror', 'ghproxy.net', 'git') | Should -Be 0

        $rules = Invoke-NswGit config --global --get-regexp '^url\..*\.insteadof$'
        ($rules -join ' ') | Should -Match 'url\.https://ghproxy\.net/https://github\.com/\.insteadof'
    }
}

Describe 'use off' {
    It '清空全部工具配置（I1）' {
        Set-NswMockProxyUp -Port 51081
        Invoke-NswUse -Rest @('proxy') | Should -Be 0
        Invoke-NswUse -Rest @('off') | Should -Be 0

        (Invoke-NswGit config --global --get http.proxy) | Should -BeNullOrEmpty
        (Invoke-NswGit config --global --get-regexp '^url\..*') | Should -BeNullOrEmpty
        (Invoke-NswNpm config get proxy) | Should -Be 'null'
        (Invoke-NswPip config --user get global.index-url) | Should -BeNullOrEmpty
    }
}

Describe 'use proxy' {
    It '探测不到代理时不写任何代理配置（I5）' {
        Set-NswMockProxyDown -Port 51081
        Invoke-NswUse -Rest @('proxy') | Should -Be 0

        # 关键：不写 http.proxy，避免必然失败的连接
        (Invoke-NswGit config --global --get http.proxy) | Should -BeNullOrEmpty
    }

    It '代理可用时写入 http.proxy' {
        Set-NswMockProxyUp -Port 51081
        Invoke-NswUse -Rest @('proxy', '', 'git') | Should -Be 0

        (Invoke-NswGit config --global --get http.proxy) | Should -Be 'http://127.0.0.1:51081'
    }
}

Describe 'status' {
    It '同时反映意图与实际通道' {
        Set-NswMockProxyDown -Port 51081
        Set-NswMockRouteSpeed -Map @{
            'https://github.com/*'          = '200 279132 5.0 0'
            '*ghproxy.imciel.com/*'        = '200 279132 1.0 0'
            'https://pypi.org/simple/*'    = '200 538021 5.0 0'
            '*pypi.tuna.tsinghua.edu.cn/*' = '200 391865 1.0 0'
        }
        Invoke-NswUse -Rest @('default') | Should -Be 0

        $out = (Invoke-NswStatus 6>&1 | Out-String)
        $out | Should -Match 'git\s+mirror'
        $out | Should -Match 'npm\s+off'
        $out | Should -Match 'pip\s+mirror'
        # auto 通道标出「实测择优」
        $out | Should -Match 'auto（实测择优）'

        Clear-NswMockRouteSpeed
    }

    It '代理被关掉后不再把 proxy 报成可用（标注 proxy!）' {
        Set-NswMockProxyUp -Port 51081
        Invoke-NswUse -Rest @('proxy') | Should -Be 0

        # 代理客户端退出：端口不再监听，但 gitconfig 里仍写着 proxy
        Set-NswMockProxyDown -Port 51081
        $out = (Invoke-NswStatus 6>&1 | Out-String)
        $out | Should -Match 'proxy!'
        $out | Should -Match '端口无响应'
    }
}

Describe 'doctor' {
    It '在 insteadOf 与 http.proxy 并存时报冲突（I1）' {
        Set-NswMockProxyUp -Port 51081
        Invoke-NswUse -Rest @('mirror', 'ghproxy.net', 'git') | Should -Be 0
        Invoke-NswGit config --global http.proxy 'http://127.0.0.1:51081' | Out-Null

        $out = (Invoke-NswDoctor 6>&1 | Out-String)
        $out | Should -Match 'insteadOf 规则与 http\.proxy'
    }

    It '在配置一致时通过' {
        Set-NswMockProxyUp -Port 51081
        Invoke-NswUse -Rest @('default') | Should -Be 0

        $out = (Invoke-NswDoctor 6>&1 | Out-String)
        $out | Should -Match '未发现配置冲突'
    }
}

Describe 'bench' {
    It '在部分路线不可用时返回 0（代理关闭属正常状态）' {
        Set-NswMockProxyDown -Port 51081
        Set-NswMockRouteSpeed -Map @{ 'https://github.com/*' = '200 279132 1.0 0' }

        $out = (Invoke-NswBench 6>&1 | Out-String)
        $out | Should -Match '条路线可用'
        Clear-NswMockRouteSpeed
    }

    It '在所有路线都不可用时返回 1' {
        Set-NswMockProxyDown -Port 51081
        Set-NswMockRouteSpeed -Map @{ '*' = '000 0 10 28' }

        $out = (Invoke-NswBench 6>&1 | Out-String)
        $out | Should -Match '全部不可用'
        Clear-NswMockRouteSpeed
    }
}

Describe 'test' {
    It '通道可用时返回 0' {
        Set-NswMockProxyUp -Port 51081
        Invoke-NswUse -Rest @('default') | Should -Be 0
        Set-NswMockCurlResult -Result '200 0.120000'

        Invoke-NswTest -Rest @('git') | Should -Be 0
    }

    It '通道不可用时返回 1' {
        Set-NswMockProxyUp -Port 51081
        Invoke-NswUse -Rest @('default') | Should -Be 0
        Set-NswMockCurlResult -Result '000 0.000000'

        Invoke-NswTest -Rest @('git') | Should -Be 1
    }

    It '未知工具返回 2' {
        Invoke-NswTest -Rest @('cargo') | Should -Be 2
    }
}
