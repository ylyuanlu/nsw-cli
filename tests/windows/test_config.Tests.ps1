# 配置层：ini 解析、镜像清单读取、配置写入

BeforeAll {
    . (Join-Path $PSScriptRoot 'helpers.ps1')
}

Describe 'Get-NswIniValue' {
    It '读取指定区段的键值' {
        $file = Join-Path $TestDrive 'a.ini'
        @'
[global]
fallback = mirror

[tools]
git = mirror
'@ | Set-Content -LiteralPath $file -Encoding UTF8

        Get-NswIniValue -Path $file -Section 'tools' -Key 'git' | Should -Be 'mirror'
    }

    It '剥离行尾注释' {
        $file = Join-Path $TestDrive 'b.ini'
        @'
[tools]
git  = mirror    # 要 1MB/s 时用 nsw clone
'@ | Set-Content -LiteralPath $file -Encoding UTF8

        Get-NswIniValue -Path $file -Section 'tools' -Key 'git' | Should -Be 'mirror'
    }

    It '区段不匹配时返回空' {
        $file = Join-Path $TestDrive 'c.ini'
        @'
[proxy]
probe_timeout = 20
'@ | Set-Content -LiteralPath $file -Encoding UTF8

        Get-NswIniValue -Path $file -Section 'tools' -Key 'probe_timeout' | Should -BeNullOrEmpty
    }

    It '跳过注释行' {
        $file = Join-Path $TestDrive 'd.ini'
        @'
[tools]
# git = off
'@ | Set-Content -LiteralPath $file -Encoding UTF8

        Get-NswIniValue -Path $file -Section 'tools' -Key 'git' | Should -BeNullOrEmpty
    }

    It '文件不存在时返回空而不报错' {
        Get-NswIniValue -Path (Join-Path $TestDrive 'missing.ini') -Section 'tools' -Key 'git' |
            Should -BeNullOrEmpty
    }
}

Describe 'Get-NswMirrorLines' {
    It '按区段返回镜像清单' {
        $lines = Get-NswMirrorLines -Family 'github'
        $lines | Should -Not -BeNullOrEmpty
        ($lines | Where-Object { $_ -like 'ghproxy.net|*' }) | Should -Not -BeNullOrEmpty
    }

    It '清单条目格式为 名称|base|优先级' {
        $first = (Get-NswMirrorLines -Family 'github')[0]
        $first.Split('|').Count | Should -Be 3
    }

    It 'Get-NswMirrorBase 能反查 base' {
        $base = Get-NswMirrorBase -Family 'github' -Name 'ghproxy.net'
        $base | Should -Be 'https://ghproxy.net/https://github.com/'
    }

    It 'Get-NswMirrorBase 对不存在的镜像返回空' {
        Get-NswMirrorBase -Family 'github' -Name 'not-exist' | Should -BeNullOrEmpty
    }
}

Describe '配置写入' {
    It 'Set-NswConfigTool 更新已存在的键' {
        Initialize-NswConfigFile | Out-Null
        Set-NswConfigTool -Name 'git' -Value 'proxy'

        Get-NswConfigTool -Name 'git' | Should -Be 'proxy'
    }

    It 'Set-NswConfigTool 插入不存在的键到 [tools] 段' {
        Initialize-NswConfigFile | Out-Null
        Set-NswConfigTool -Name 'cargo' -Value 'mirror'

        Get-NswConfigTool -Name 'cargo' | Should -Be 'mirror'
        # 不能破坏原有的键
        Get-NswConfigTool -Name 'npm' | Should -Be 'off'
    }

    It 'Set-NswConfigGlobalMirror 写入 mirror 键' {
        Initialize-NswConfigFile | Out-Null
        Set-NswConfigGlobalMirror -Value 'gh-proxy.com'

        Get-NswConfigGlobal -Name 'mirror' | Should -Be 'gh-proxy.com'
    }

    It '写入后文件仍是合法 ini（可被重新读回）' {
        Initialize-NswConfigFile | Out-Null
        Set-NswConfigTool -Name 'git' -Value 'mirror'
        Set-NswConfigGlobalMirror -Value 'ghproxy.net'

        $content = Get-Content -LiteralPath $script:NSW_CONFIG_FILE -Raw
        $content | Should -Match '\[tools\]'
        $content | Should -Match '\[global\]'
    }
}
