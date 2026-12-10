# 平台层：注册表代理发现、ProxyServer 多协议解析、端口探测

BeforeAll {
    . (Join-Path $PSScriptRoot 'helpers.ps1')
}

Describe 'ConvertFrom-NswProxyServerString' {
    It '解析多协议格式 http=...;https=...' {
        $map = ConvertFrom-NswProxyServerString -Value 'http=http://127.0.0.1:31180;https=http://127.0.0.1:31181'
        $map['http'] | Should -Be '127.0.0.1:31180'
        $map['https'] | Should -Be '127.0.0.1:31181'
    }

    It '解析单项格式（无协议前缀）' {
        $map = ConvertFrom-NswProxyServerString -Value '127.0.0.1:7890'
        $map['http'] | Should -Be '127.0.0.1:7890'
    }

    It '解析带 scheme 的单项格式' {
        $map = ConvertFrom-NswProxyServerString -Value 'http://127.0.0.1:7890'
        $map['http'] | Should -Be '127.0.0.1:7890'
    }

    It '空值返回空集合' {
        $map = ConvertFrom-NswProxyServerString -Value ''
        $map.Count | Should -Be 0
    }
}

Describe 'Get-NswHostPort' {
    It '提取 host:port' {
        Get-NswHostPort -HostPort '127.0.0.1:7890' | Should -Be '127.0.0.1:7890'
    }

    It '非 IP 格式返回空' {
        Get-NswHostPort -HostPort 'localhost:7890' | Should -BeNullOrEmpty
    }

    It '空值返回空' {
        Get-NswHostPort -HostPort '' | Should -BeNullOrEmpty
    }
}

Describe 'Get-NswHostPortFromUrl' {
    It '从 PAC URL 提取 host:port' {
        Get-NswHostPortFromUrl -Url 'http://127.0.0.1:51081/myss.pac' | Should -Be '127.0.0.1:51081'
    }
}

Describe 'Get-NswPlatformProxy' {
    It '无代理时返回 none' {
        Set-NswMockNoProxy
        Get-NswPlatformProxy | Should -Be 'none - -'
    }

    It '显式代理模式返回 http 与端点' {
        Set-NswMockProxyUp -Port 7890
        $out = Get-NswPlatformProxy
        $out | Should -Match '^http '
        $out | Should -Match '127\.0\.0\.1:7890'
    }

    It 'PAC 模式返回 pac 与 URL' {
        Set-NswMockProxyPac -Port 51081
        $out = Get-NswPlatformProxy
        $out | Should -Match '^pac '
        $out | Should -Match 'myss\.pac'
    }
}

Describe 'Get-NswProxyEndpoint' {
    It '显式代理模式返回 host:port' {
        Set-NswMockProxyUp -Port 7890
        Get-NswProxyEndpoint | Should -Be '127.0.0.1:7890'
    }

    It '无代理时返回空' {
        Set-NswMockNoProxy
        Get-NswProxyEndpoint | Should -BeNullOrEmpty
    }
}

Describe 'Test-NswProxyAlive' {
    It '端口存活时为真' {
        Set-NswMockProxyUp -Port 51081
        Test-NswProxyAlive | Should -BeTrue
    }

    It '端口无监听时为假（I5 前置）' {
        Set-NswMockProxyDown -Port 51081
        Test-NswProxyAlive | Should -BeFalse
    }

    It '无代理时为假' {
        Set-NswMockNoProxy
        Test-NswProxyAlive | Should -BeFalse
    }
}

Describe 'Test-NswHostPort' {
    It '对不合法端点返回假' {
        Test-NswHostPort -HostPort 'not-a-hostport' | Should -BeFalse
    }

    It '对空端点返回假' {
        Test-NswHostPort -HostPort '' | Should -BeFalse
    }
}
