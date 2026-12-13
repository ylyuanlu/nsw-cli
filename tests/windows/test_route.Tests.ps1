# 选路层：实测择优（而不是按 mirrors.conf 的清单顺序选）
#
# 这组用例锁定的核心不变量：
#   选谁由**当下这一次实测的速度**决定，清单里的优先级不参与决策。
# 背景见 docs/pitfalls.md 坑 21：按清单顺序选 = 把用户从 282KB/s 送到 25KB/s。

BeforeAll {
    . (Join-Path $PSScriptRoot 'helpers.ps1')
}

Describe '候选清单' {
    It '直连与各镜像都在候选里' {
        # 直连也必须是候选，否则「直连比所有镜像都快」会被误判成「必须用镜像」
        $rows = @(Get-NswRouteCandidates -Family @('github'))
        @($rows | Where-Object { $_ -like 'github|direct|直连|*' }).Count | Should -Be 1
        @($rows | Where-Object { $_ -like 'github|mirror|ghproxy.net|*' }).Count | Should -Be 1
    }

    It '探测路径在直连与镜像两边都拼得出来' {
        # 直连与镜像必须指向同一个资源：探测路径相对家族根，两边都要能拼
        $rows = Get-NswRouteCandidates -Family @('pypi')
        ($rows -join "`n") | Should -Match 'https://pypi\.org/simple/setuptools/'
        ($rows -join "`n") | Should -Match 'https://pypi\.tuna\.tsinghua\.edu\.cn/simple/setuptools/'
    }
}

Describe 'Get-NswRoutePick' {
    BeforeEach {
        # imciel 最快（1 秒），直连次之（5 秒），ghproxy.net 最慢（9 秒，清单第一顺位）
        Set-NswMockRouteSpeed -Map @{
            'https://github.com/*'             = '200 279132 5.0 0'
            '*ghproxy.imciel.com/*'           = '200 279132 1.0 0'
            '*ghproxy.net/*'                  = '200 279132 9.0 0'
        }
        Invoke-NswRouteMeasure -Family @('github') | Out-Null
    }

    It '选实测最快的那个，而不是清单里的第一顺位' {
        $p = Get-NswRoutePick -Family 'github' -Kind @('mirror')
        $p | Should -Not -BeNullOrEmpty
        $p.Name | Should -Be 'ghproxy.imciel.com'
        $p.Name | Should -Not -Be 'ghproxy.net'
    }

    It '直连最快时选直连（选直连 = 什么都不写 = 最稳）' {
        Set-NswMockRouteSpeed -Map @{
            'https://github.com/*'   = '200 279132 0.5 0'
            '*ghproxy.imciel.com/*' = '200 279132 3.0 0'
        }
        Invoke-NswRouteMeasure -Family @('github') | Out-Null

        $p = Get-NswRoutePick -Family 'github' -Kind @('direct', 'mirror')
        $p.Kind | Should -Be 'direct'
    }

    It '一个字节都没拿到的路线不可用' {
        Set-NswMockRouteSpeed -Map @{
            'https://github.com/*'   = '000 0 10 28'
            '*ghproxy.imciel.com/*' = '200 279132 3.0 0'
        }
        Invoke-NswRouteMeasure -Family @('github') | Out-Null

        $p = Get-NswRoutePick -Family 'github' -Kind @('direct', 'mirror')
        $p.Name | Should -Be 'ghproxy.imciel.com'
        $p.Kind | Should -Not -Be 'direct'
    }

    It '同速度下完整传完的优先（传不完的克隆大仓库会 early EOF）' {
        Set-NswMockRouteSpeed -Map @{
            'https://github.com/*'   = '200 279132 3.0 18'
            '*ghproxy.imciel.com/*' = '200 279132 3.0 0'
        }
        Invoke-NswRouteMeasure -Family @('github') | Out-Null

        $p = Get-NswRoutePick -Family 'github' -Kind @('direct', 'mirror')
        $p.Name | Should -Be 'ghproxy.imciel.com'
        $p.Kind | Should -Not -Be 'direct'
    }

    It '指定 kind 时不在该 kind 里的候选不参与' {
        $p = Get-NswRoutePick -Family 'github' -Kind @('mirror')
        $p.Kind | Should -Be 'mirror'
    }

    It '全部不可用时返回 null' {
        Set-NswMockRouteSpeed -Map @{ '*' = '000 0 10 28' }
        Invoke-NswRouteMeasure -Family @('github') | Out-Null

        Get-NswRoutePick -Family 'github' | Should -BeNullOrEmpty
    }
}

Describe 'use default' {
    It '落到实测最快的镜像上，而不是清单第一顺位' {
        Set-NswMockRouteSpeed -Map @{
            'https://github.com/*'   = '200 279132 5.0 0'
            '*ghproxy.imciel.com/*' = '200 279132 1.0 0'
            '*ghproxy.net/*'        = '200 279132 9.0 0'
        }

        Invoke-NswUse -Rest @('default', 'git') | Should -Be 0

        $rules = Invoke-NswGit config --global --get-regexp '^url\..*\.insteadof$'
        ($rules -join ' ') | Should -Match 'ghproxy\.imciel\.com'
        ($rules -join ' ') | Should -Not -Match 'ghproxy\.net'
    }

    It '直连最快时什么都不写，git 保持原生行为' {
        Set-NswMockRouteSpeed -Map @{
            'https://github.com/*'   = '200 279132 0.5 0'
            '*ghproxy.imciel.com/*' = '200 279132 3.0 0'
        }

        Invoke-NswUse -Rest @('default', 'git') | Should -Be 0

        (Invoke-NswGit config --global --get-regexp '^url\.') | Should -BeNullOrEmpty
    }
}

Describe 'bench' {
    It '输出实测速度并标出最快的那个' {
        Set-NswMockRouteSpeed -Map @{
            'https://github.com/*'   = '200 279132 5.0 0'
            '*ghproxy.imciel.com/*' = '200 279132 1.0 0'
        }

        $out = (Invoke-NswBench -Family 'github' 6>&1 | Out-String)
        $out | Should -Match '速度 KB/s'
        $out | Should -Match '最快'
        $out | Should -Match 'ghproxy\.imciel\.com'
    }

    It '不可用的路线要标出来，不能算成可用' {
        Set-NswMockRouteSpeed -Map @{
            'https://github.com/*' = '200 279132 1.0 0'
            '*ghfast.top/*'        = '000 0 10 28'
        }

        $out = (Invoke-NswBench -Family 'github' 6>&1 | Out-String)
        $out | Should -Match '超时'
        $out | Should -Match '条路线可用'
    }
}
