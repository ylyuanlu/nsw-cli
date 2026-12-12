# git 适配器：镜像规则与 push 放行（坑 16）
#
# 背景：镜像不支持 push。insteadOf 对 fetch 与 push 同时生效，
# 缺了 pushInsteadOf 时 git push 会被改写到镜像地址，报 Repository not found。

BeforeAll {
    . (Join-Path $PSScriptRoot 'helpers.ps1')
}

# Pester 的 BeforeAll 对整个文件只跑一次，git 配置在用例间是共享的
# （bash 侧靠每个用例的 setup() 隔离）。因此写规则前先清空，
# 否则 --add 会把同一条规则累积多份。
# 注意：Pester 5 不允许在根层级用 BeforeEach，必须放在 Describe 内部。
Describe '镜像通道的 push 放行' {
    BeforeEach {
        Invoke-NswGit config --global --remove-section 'url.https://ghproxy.net/https://github.com/' | Out-Null
        Invoke-NswGit config --global --remove-section 'url.https://github.com/' | Out-Null
        Invoke-NswGit config --global --remove-section 'url.git@github.com:' | Out-Null
    }

    It '镜像通道写入两条 insteadOf 规则' {
        Set-NswMockProxyUp -Port 51081
        Set-NswGitMirror -Name 'ghproxy.net' | Should -BeTrue

        $values = Invoke-NswGit config --global --get-regexp '^url\..*\.insteadof$'
        ($values | Where-Object { $_ -like '*ghproxy.net*' }).Count | Should -Be 2
    }

    It '镜像通道同时写入两条 pushInsteadOf 恒等规则（坑 16）' {
        Set-NswMockProxyUp -Port 51081
        Set-NswGitMirror -Name 'ghproxy.net' | Should -BeTrue

        $pairs = Invoke-NswGit config --global --get-regexp '^url\..*\.pushinsteadof$'
        $pairs | Should -Contain 'url.https://github.com/.pushinsteadof https://github.com/'
        $pairs | Should -Contain 'url.git@github.com:.pushinsteadof git@github.com:'
    }

    It 'fetch 走镜像而 push 走真实 GitHub' {
        Set-NswMockProxyUp -Port 51081
        Set-NswGitMirror -Name 'ghproxy.net' | Should -BeTrue

        $repo = Join-Path $TestDrive 'repo'
        New-Item -ItemType Directory -Path $repo -Force | Out-Null
        Push-Location $repo
        try {
            & git init -q . | Out-Null
            & git remote add origin 'https://github.com/owner/repo.git'

            (& git remote get-url origin) | Should -Be 'https://ghproxy.net/https://github.com/owner/repo.git'
            (& git remote get-url --push origin) | Should -Be 'https://github.com/owner/repo.git'
        } finally {
            Pop-Location
        }
    }

    It 'ssh 形式的 push 也不被劫持（坑 16）' {
        Set-NswMockProxyUp -Port 51081
        Set-NswGitMirror -Name 'ghproxy.net' | Should -BeTrue

        $repo = Join-Path $TestDrive 'repo-ssh'
        New-Item -ItemType Directory -Path $repo -Force | Out-Null
        Push-Location $repo
        try {
            & git init -q . | Out-Null
            & git remote add origin 'git@github.com:owner/repo.git'

            (& git remote get-url --push origin) | Should -Be 'git@github.com:owner/repo.git'
        } finally {
            Pop-Location
        }
    }

    It '切换通道时 pushInsteadOf 一并清除' {
        Set-NswMockProxyUp -Port 51081
        Set-NswGitMirror -Name 'ghproxy.net' | Should -BeTrue
        Clear-NswGit

        $pairs = Invoke-NswGit config --global --get-regexp '^url\..*\.pushinsteadof$'
        $pairs | Should -BeNullOrEmpty
    }
}

Describe 'push 劫持检测' {
    BeforeEach {
        Invoke-NswGit config --global --remove-section 'url.https://ghproxy.net/https://github.com/' | Out-Null
        Invoke-NswGit config --global --remove-section 'url.https://github.com/' | Out-Null
        Invoke-NswGit config --global --remove-section 'url.git@github.com:' | Out-Null
    }

    It '规则完整时不判定为劫持' {
        Set-NswMockProxyUp -Port 51081
        Set-NswGitMirror -Name 'ghproxy.net' | Should -BeTrue

        Test-NswGitPushHijacked | Should -BeFalse
    }

    It '缺少 pushInsteadOf 时判定为劫持（坑 16）' {
        Set-NswMockProxyUp -Port 51081
        Set-NswGitMirror -Name 'ghproxy.net' | Should -BeTrue

        Invoke-NswGit config --global --unset-all 'url.https://github.com/.pushInsteadOf' | Out-Null
        Invoke-NswGit config --global --unset-all 'url.git@github.com:.pushInsteadOf' | Out-Null

        Test-NswGitPushHijacked | Should -BeTrue
    }

    It '没有镜像规则时不判定为劫持' {
        Set-NswMockProxyUp -Port 51081
        Clear-NswGit

        Test-NswGitPushHijacked | Should -BeFalse
    }
}
