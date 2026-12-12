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

    It '每个宽字符区间都与权威表一致' {
        # 区间表必须与 Unicode 15.0.0 的 EastAsianWidth W+F 完全一致，
        # 且与 bash 版 lib/ui.sh 内嵌的那份逐条相同。
        # 旧的手写区间表漏判 8505 个码点、多判 385 个码点。
        $fixture = Join-Path (Split-Path -Parent $PSScriptRoot) 'fixtures/wide_widths.tsv'
        $checked = 0
        $bad = @()

        foreach ($line in Get-Content $fixture) {
            if ($line -match '^\s*#' -or -not $line.Trim()) { continue }
            $parts = $line -split "`t"
            if ($parts.Count -lt 2) { continue }
            $cp = [int][System.Convert]::ToInt32($parts[0].Substring(2), 16)
            $expect = [int]$parts[1]
            if (Test-NswWideCodePoint -CodePoint $cp) { $got = 2 } else { $got = 1 }
            if ($got -ne $expect) {
                $bad += ("U+{0:X4} 期望 {1} 列，实得 {2} 列" -f $cp, $expect, $got)
            }
            $checked++
        }

        $checked | Should -BeGreaterThan 500
        # 用 Count 而不是 BeNullOrEmpty：空数组在管道里会被展开成「无输入」，
        # 各版本 Pester 对此处理不一致。
        $bad.Count | Should -Be 0
    }

    It '代理对算一个码点，不算两列' {
        # UTF-16 的代理对（emoji、CJK 扩展 B）是 2 个 char，
        # 但终端只占 2 列（当作 1 个宽字符），不是 4 列。
        Get-NswDisplayWidth -Text ([char]::ConvertFromUtf32(0x1F389)) | Should -Be 2
        Get-NswDisplayWidth -Text ([char]::ConvertFromUtf32(0x20000)) | Should -Be 2
        # U+1D400 数学字母：非宽，1 列
        Get-NswDisplayWidth -Text ([char]::ConvertFromUtf32(0x1D400)) | Should -Be 1
    }

    It 'ANSI 转义序列不占显示列' {
        # nsw status 在代理失效时会给通道名染色（proxy!）。
        # 若把 ESC[33m 也算进宽度，后面整列都会错位。
        $colored = "$([char]27)[33mproxy!$([char]27)[0m"
        Get-NswDisplayWidth -Text $colored | Should -Be 6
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

    It '带颜色的单元格不会把后面的列挤歪' {
        # nsw status 在代理失效时把通道名染成黄色（proxy!）。
        # 旧实现把 ESC[33m 也算进显示宽度，这一列就会比表头宽 5 列，
        # 后面的「生效方式」整列错开——正是「输出文本不对齐」的来源之一。
        $colored = "$([char]27)[33mproxy!$([char]27)[0m"
        $head = Get-NswRowText -C1 '工具' -C2 '当前通道' -C3 '生效方式' -W1 8 -W2 14
        $row = Get-NswRowText -C1 'git' -C2 $colored -C3 'http.proxy [proxy]' -W1 8 -W2 14

        $headCol = Get-NswDisplayWidth -Text $head.Substring(0, $head.IndexOf('当前通道'))
        $rowCol = Get-NswDisplayWidth -Text $row.Substring(0, $row.IndexOf('proxy!'))
        $rowCol | Should -Be $headCol

        # 第三列的起始位置也必须一致
        $headCol3 = Get-NswDisplayWidth -Text $head.Substring(0, $head.IndexOf('生效方式'))
        $rowCol3 = Get-NswDisplayWidth -Text $row.Substring(0, $row.IndexOf('http.proxy'))
        $rowCol3 | Should -Be $headCol3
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
