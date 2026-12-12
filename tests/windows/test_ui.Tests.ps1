# UI 层：显示宽度 · 列对齐 · 视觉结构
#
# 与 bash 版 tests/test_ui.bats 一一对应。

BeforeAll {
    . (Join-Path $PSScriptRoot 'helpers.ps1')
}

Describe '显示宽度' {
    It 'CJK 记 2 列' {
        Get-NswDisplayWidth -Text '工具' | Should -Be 4
        Get-NswDisplayWidth -Text 'git' | Should -Be 3
        Get-NswDisplayWidth -Text '代理状态' | Should -Be 8
        Get-NswDisplayWidth -Text '' | Should -Be 0
    }

    It '补齐到目标显示宽度' {
        foreach ($s in @('工具', 'git', 'git镜像', '代理状态', '')) {
            $out = Format-NswPad -Text $s -Width 12
            Get-NswDisplayWidth -Text $out | Should -Be 12
        }
    }

    It '内容超出目标宽度时不截断' {
        $out = Format-NswPad -Text '一个非常非常长的标签' -Width 4
        Get-NswDisplayWidth -Text $out | Should -BeGreaterThan 4
    }
}

Describe '表格列对齐' {
    It '表头与数据行的第二列起始位置一致' {
        # 表头与数据行必须用同一套列宽算法（Get-NswRowText）
        $head = Get-NswRowText -C1 '工具' -C2 '当前通道' -C3 '生效方式' -W1 8 -W2 14
        $row = Get-NswRowText -C1 'git' -C2 'off' -C3 '直连 [mirror]' -W1 8 -W2 14

        $headCol = Get-NswDisplayWidth -Text $head.Substring(0, $head.IndexOf('当前通道'))
        $rowCol = Get-NswDisplayWidth -Text $row.Substring(0, $row.IndexOf('off'))
        $rowCol | Should -Be $headCol
    }

    It 'CJK 标签与 ASCII 标签补齐后总宽相同' {
        # 这正是 -f 格式化会出错的地方：'{0,-8}' -f '工具' 是 10 列而非 8 列
        $a = Format-NswPad -Text '工具' -Width 8
        $b = Format-NswPad -Text 'git' -Width 8
        Get-NswDisplayWidth -Text $a | Should -Be (Get-NswDisplayWidth -Text $b)
    }
}

Describe '输出结构' {
    It 'nsw status 的缩进层级只有 2 与 4 两级' {
        $out = Invoke-NswStatus 6>&1 | Out-String
        $bad = @()
        foreach ($line in ($out -split "`r?`n")) {
            # 只看输出行：以空格开头。函数返回值（0）走成功流，不是输出。
            if (-not $line.StartsWith(' ')) { continue }
            if (-not $line.Trim()) { continue }
            $indent = $line.Length - $line.TrimStart(' ').Length
            if ($indent -notin @(2, 4)) { $bad += $line }
        }
        $bad.Count | Should -Be 0
    }

    It 'nsw status 的工具表头与数据行第二列对齐' {
        $out = Invoke-NswStatus 6>&1 | Out-String
        $lines = $out -split "`r?`n"

        $head = @($lines | Where-Object { $_ -like '*生效方式*' })
        $head.Count | Should -Be 1

        $headCol = Get-NswDisplayWidth -Text $head[0].Substring(0, $head[0].IndexOf('当前通道'))
        foreach ($row in @($lines | Where-Object { $_ -match '^\s+(git|npm|pip)\s' })) {
            $cell = ($row.Trim() -split '\s+')[1]
            $rowCol = Get-NswDisplayWidth -Text $row.Substring(0, $row.IndexOf($cell))
            $rowCol | Should -Be $headCol
        }
    }
}
