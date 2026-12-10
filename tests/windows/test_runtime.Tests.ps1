# 真实运行路径：不注入任何 mock 变量。
#
# 这组用例专门覆盖「测试全绿但真实运行炸掉」的情况：
# StrictMode 下读取未初始化的 $script:NSWMock* 变量会直接抛错，
# 而 mock 夹具恰好把这些变量都设好了，于是问题被掩盖。
# 因此这里在独立子进程里跑，模拟用户真实的 nsw.ps1 调用。

BeforeAll {
    $script:RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
    $script:NswPs1 = Join-Path $script:RepoRoot 'nsw.ps1'

    # 必须在 BeforeAll 里定义：Pester 的 It 块看不到 Describe 外的函数
    function Invoke-NswReal {
        param([string[]]$Arguments)

        $out = & pwsh -NoProfile -File $script:NswPs1 @Arguments 2>&1 | Out-String
        return [pscustomobject]@{
            Output   = $out
            ExitCode = $LASTEXITCODE
        }
    }
}

Describe '真实运行不依赖 mock 变量' {
    It 'status 在无 mock 环境下正常输出' {
        $r = Invoke-NswReal -Arguments @('status')
        $r.ExitCode | Should -Be 0
        $r.Output | Should -Match '平台'
        $r.Output | Should -Not -Match 'cannot be retrieved because it has not been set'
    }

    It 'bench 在无 mock 环境下不抛 StrictMode 错误' {
        # 这条专门盯 detect.ps1 的 $script:NSWMockCurlResult：
        # 未初始化时 StrictMode 会抛 "cannot be retrieved because it has not been set"
        $r = Invoke-NswReal -Arguments @('bench')
        $r.Output | Should -Not -Match 'cannot be retrieved because it has not been set'
        $r.Output | Should -Not -Match 'NSWMockCurlResult'
        $r.Output | Should -Match '候选通道'
    }

    It 'doctor 在无 mock 环境下正常输出' {
        $r = Invoke-NswReal -Arguments @('doctor')
        $r.Output | Should -Match '配置检查'
        $r.Output | Should -Not -Match 'cannot be retrieved because it has not been set'
    }

    It 'version 返回版本号' {
        $r = Invoke-NswReal -Arguments @('version')
        $r.ExitCode | Should -Be 0
        $r.Output | Should -Match 'nsw \d+\.\d+\.\d+'
    }

    It '未知命令返回退出码 2' {
        $r = Invoke-NswReal -Arguments @('不存在的命令')
        $r.ExitCode | Should -Be 2
        $r.Output | Should -Match '未知命令'
    }
}

Describe 'install.ps1 平台检查兼容 PS 5.1' {
    It '不引用 $IsWindows（PS 6+ 才有）' {
        # $IsWindows 在 PowerShell 5.1 下未定义，StrictMode 会直接抛错。
        # 用 5.1 解析器检查源码里没有这个变量引用。
        $installPath = Join-Path $script:RepoRoot 'install.ps1'
        $tokens = $null
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($installPath, [ref]$tokens, [ref]$errors)
        $errors | Should -BeNullOrEmpty

        $refs = $ast.FindAll({
            param($node)
            $node -is [System.Management.Automation.Language.VariableExpressionAst] -and
            $node.VariablePath.UserPath -eq 'IsWindows'
        }, $true)
        $refs.Count | Should -Be 0
    }

    It 'uninstall.ps1 语法正确且能解析 manifest' {
        $uninstallPath = Join-Path $script:RepoRoot 'uninstall.ps1'
        $errors = $null
        $null = [System.Management.Automation.Language.Parser]::ParseFile($uninstallPath, [ref]$null, [ref]$errors)
        $errors | Should -BeNullOrEmpty

        $content = Get-Content -LiteralPath $uninstallPath -Raw
        $content | Should -Match 'manifest\.tsv'
    }
}

Describe 'nsw.cmd 保持纯 ASCII' {
    It '不含非 ASCII 字符（cmd.exe 按 ANSI 解析会乱码）' {
        $cmdPath = Join-Path $script:RepoRoot 'nsw.cmd'
        $bytes = [System.IO.File]::ReadAllBytes($cmdPath)
        $nonAscii = @($bytes | Where-Object { $_ -gt 127 })
        $nonAscii.Count | Should -Be 0
    }

    It '包含 NSW_ROOT 回退逻辑' {
        $cmdPath = Join-Path $script:RepoRoot 'nsw.cmd'
        $content = Get-Content -LiteralPath $cmdPath -Raw
        $content | Should -Match 'NSW_ROOT'
        $content | Should -Match 'nsw\.ps1'
    }
}
