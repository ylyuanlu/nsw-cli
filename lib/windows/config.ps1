# 配置层：读取 ~/.config/nsw/config.ini（缺失时回落仓库内 config/nsw.conf）
# 只做解析与写入，不碰任何工具配置。
#
# 与 bash 版 lib/config.sh 语义一致：ini 值为 key = value，行尾 # 之后视为注释。

Set-StrictMode -Version Latest

# 用户配置目录：与 bash 版保持一致（XDG 优先，回落 HOME/.config）
$script:NSW_CONFIG_HOME = if ($env:XDG_CONFIG_HOME) { Join-Path $env:XDG_CONFIG_HOME 'nsw' } else { Join-Path $HOME '.config/nsw' }
$script:NSW_CONFIG_FILE = Join-Path $script:NSW_CONFIG_HOME 'config.ini'

# 仓库根：由入口脚本设置（NSW_ROOT），供回落到仓库内模板
if (-not (Test-Path 'variable:script:NSW_ROOT')) { $script:NSW_ROOT = Split-Path -Parent (Split-Path -Parent $PSScriptRoot) }
$script:NSW_MIRRORS_FILE = Join-Path $script:NSW_ROOT 'config/mirrors.conf'

# 当前生效的配置文件
function Get-NswConfigSource {
    if (Test-Path -LiteralPath $script:NSW_CONFIG_FILE) {
        return $script:NSW_CONFIG_FILE
    }
    return (Join-Path $script:NSW_ROOT 'config/nsw.conf')
}

# ini 读值: Get-NswIniValue <file> <section> <key>
# 语义与 bash 版 nsw_ini_get 对齐：
#   - [section] 切换区段
#   - # 开头的整行跳过
#   - 行尾 # 之后为注释
#   - 值为空则返回空字符串
function Get-NswIniValue {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Section,
        [Parameter(Mandatory = $true)][string]$Key
    )

    if (-not (Test-Path -LiteralPath $Path)) { return '' }

    $inSection = $false
    foreach ($line in [System.IO.File]::ReadAllLines($Path)) {
        $trimmed = $line.Trim()

        # 区段切换
        if ($trimmed.StartsWith('[')) {
            $name = $trimmed.TrimStart('[').TrimEnd(']').Trim()
            $inSection = ($name -eq $Section)
            continue
        }
        if (-not $inSection) { continue }
        if ($trimmed.StartsWith('#')) { continue }
        if (-not $trimmed.Contains('=')) { continue }

        # 拆 key / value
        $idx = $trimmed.IndexOf('=')
        $k = $trimmed.Substring(0, $idx).Trim()
        if ($k -ne $Key) { continue }

        $v = $trimmed.Substring($idx + 1)
        # 剥离行尾注释
        $hash = $v.IndexOf('#')
        if ($hash -ge 0) { $v = $v.Substring(0, $hash) }
        return $v.Trim()
    }
    return ''
}

function Get-NswConfigTool   { param([string]$Name) Get-NswIniValue -Path (Get-NswConfigSource) -Section 'tools' -Key $Name }
function Get-NswConfigGlobal { param([string]$Name) Get-NswIniValue -Path (Get-NswConfigSource) -Section 'global' -Key $Name }
function Get-NswConfigProxy  { param([string]$Name) Get-NswIniValue -Path (Get-NswConfigSource) -Section 'proxy' -Key $Name }
function Get-NswConfigRoute  { param([string]$Name) Get-NswIniValue -Path (Get-NswConfigSource) -Section 'route' -Key $Name }

# 出厂默认：唯一来源是仓库模板 config/nsw.conf，配置文件整个缺失时兜底
function Get-NswToolDefault {
    param([string]$Name)
    $v = Get-NswIniValue -Path (Join-Path $script:NSW_ROOT 'config/nsw.conf') -Section 'tools' -Key $Name
    if (-not $v) { $v = 'off' }
    return $v
}

function Get-NswConfigToolOrDefault {
    param([string]$Name)
    $v = Get-NswConfigTool -Name $Name
    if (-not $v) { $v = Get-NswToolDefault -Name $Name }
    return $v
}

# 确保用户配置存在（不存在则从仓库模板复制）
function Initialize-NswConfigFile {
    if (Test-Path -LiteralPath $script:NSW_CONFIG_FILE) { return $script:NSW_CONFIG_FILE }
    if (-not (Test-Path -LiteralPath $script:NSW_CONFIG_HOME)) {
        New-Item -ItemType Directory -Path $script:NSW_CONFIG_HOME -Force | Out-Null
    }
    Copy-Item -LiteralPath (Join-Path $script:NSW_ROOT 'config/nsw.conf') -Destination $script:NSW_CONFIG_FILE -Force
    return $script:NSW_CONFIG_FILE
}

# 把行数组转成可变列表
#
# 注意两个坑：
#   1 不能用 [List[string]]($array) 强转——PowerShell 会把集合展开成标量，转换结果不可靠。
#   2 New-Object List[string] 返回的集合经管道传出后会退化成固定大小数组，
#     Insert/Add 会抛 "Collection was of a fixed size"。因此返回时用 `,$list` 保留集合本身。
function ConvertTo-NswStringList {
    param([string[]]$Lines)
    $list = New-Object 'System.Collections.Generic.List[string]'
    foreach ($l in $Lines) { $list.Add([string]$l) }
    return ,$list
}

# 写入 [tools] <tool> = <channel>
# 行不存在时插入到 [tools] 段之后；已存在则原地替换。
function Set-NswConfigTool {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$Value
    )

    Initialize-NswConfigFile | Out-Null
    $lines = ConvertTo-NswStringList -Lines ([System.IO.File]::ReadAllLines($script:NSW_CONFIG_FILE))

    $inTools = $false
    $found = $false
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $trimmed = $lines[$i].Trim()
        if ($trimmed.StartsWith('[')) {
            $section = $trimmed.TrimStart('[').TrimEnd(']').Trim()
            $inTools = ($section -eq 'tools')
            continue
        }
        if (-not $inTools) { continue }
        if (-not $trimmed.Contains('=')) { continue }
        $k = $trimmed.Substring(0, $trimmed.IndexOf('=')).Trim()
        if ($k -eq $Name) {
            $lines[$i] = '{0,-4}= {1}' -f $Name, $Value
            $found = $true
            break
        }
    }

    if (-not $found) {
        # 插到 [tools] 段之后的第一行
        $insertAt = -1
        for ($i = 0; $i -lt $lines.Count; $i++) {
            $trimmed = $lines[$i].Trim()
            if ($trimmed.StartsWith('[') -and $trimmed.TrimStart('[').TrimEnd(']').Trim() -eq 'tools') {
                $insertAt = $i + 1
                break
            }
        }
        $newLine = '{0,-4}= {1}' -f $Name, $Value
        if ($insertAt -ge 0) {
            $lines.Insert($insertAt, $newLine)
        } else {
            $lines.Add('')
            $lines.Add('[tools]')
            $lines.Add($newLine)
        }
    }

    Set-NswFileContent -Path $script:NSW_CONFIG_FILE -Lines $lines
}

# 写入 [global] mirror = <name>
function Set-NswConfigGlobalMirror {
    param([Parameter(Mandatory = $true)][string]$Value)

    Initialize-NswConfigFile | Out-Null
    $lines = ConvertTo-NswStringList -Lines ([System.IO.File]::ReadAllLines($script:NSW_CONFIG_FILE))

    $inGlobal = $false
    $found = $false
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $trimmed = $lines[$i].Trim()
        if ($trimmed.StartsWith('[')) {
            $section = $trimmed.TrimStart('[').TrimEnd(']').Trim()
            $inGlobal = ($section -eq 'global')
            continue
        }
        if (-not $inGlobal) { continue }
        if (-not $trimmed.Contains('=')) { continue }
        $k = $trimmed.Substring(0, $trimmed.IndexOf('=')).Trim()
        if ($k -eq 'mirror') {
            $lines[$i] = '{0,-9}= {1}' -f 'mirror', $Value
            $found = $true
            break
        }
    }

    if (-not $found) {
        $insertAt = -1
        for ($i = 0; $i -lt $lines.Count; $i++) {
            $trimmed = $lines[$i].Trim()
            if ($trimmed.StartsWith('[') -and $trimmed.TrimStart('[').TrimEnd(']').Trim() -eq 'global') {
                $insertAt = $i + 1
                break
            }
        }
        $newLine = '{0,-9}= {1}' -f 'mirror', $Value
        if ($insertAt -ge 0) {
            $lines.Insert($insertAt, $newLine)
        } else {
            $lines.Add('')
            $lines.Add('[global]')
            $lines.Add($newLine)
        }
    }

    Set-NswFileContent -Path $script:NSW_CONFIG_FILE -Lines $lines
}

# 原子写入：先写临时文件再替换，避免中途失败留下半个配置
#
# Lines 不做类型约束：PowerShell 的参数绑定会把 List[string] / 数组压成标量，
# 无论声明 [string[]] 还是 List[string] 都会报 "empty string"。
# 因此用 [object[]] 接收，再在内部逐项转成 string。
function Set-NswFileContent {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][object[]]$Lines
    )

    $text = foreach ($l in $Lines) { [string]$l }
    $tmp = "$Path.tmp.$PID"
    [System.IO.File]::WriteAllLines($tmp, $text, (New-Object System.Text.UTF8Encoding($false)))
    Move-Item -LiteralPath $tmp -Destination $Path -Force
}

# 镜像清单: 输出 "名称|base|优先级" 行
function Get-NswMirrorLines {
    param([string]$Family)

    if (-not (Test-Path -LiteralPath $script:NSW_MIRRORS_FILE)) { return }

    $inSection = $false
    foreach ($line in [System.IO.File]::ReadAllLines($script:NSW_MIRRORS_FILE)) {
        $trimmed = $line.Trim()
        if ($trimmed.StartsWith('[')) {
            $section = $trimmed.TrimStart('[').TrimEnd(']').Trim()
            $inSection = ($section -eq $Family)
            continue
        }
        if (-not $inSection) { continue }
        if ($trimmed.StartsWith('#')) { continue }
        if (-not $trimmed.Contains('|')) { continue }

        $fields = $trimmed.Split('|') | ForEach-Object { $_.Trim() }
        if ($fields.Count -lt 2) { continue }
        if (-not $fields[0]) { continue }

        $priority = if ($fields.Count -ge 3) { $fields[2] } else { '' }
        Write-Output ('{0}|{1}|{2}' -f $fields[0], $fields[1], $priority)
    }
}

function Get-NswMirrorNames {
    param([string]$Family)
    Get-NswMirrorLines -Family $Family | ForEach-Object { $_.Split('|')[0] }
}

# 探测载荷路径：Get-NswMirrorProbePath <family>
# 来自 mirrors.conf 的 [probe] 段，用于测速（见 lib/windows/route.ps1）
function Get-NswMirrorProbePath {
    param([string]$Family)

    if (-not (Test-Path -LiteralPath $script:NSW_MIRRORS_FILE)) { return '' }

    $inSection = $false
    foreach ($line in [System.IO.File]::ReadAllLines($script:NSW_MIRRORS_FILE)) {
        $trimmed = $line.Trim()
        if ($trimmed.StartsWith('[')) {
            $section = $trimmed.TrimStart('[').TrimEnd(']').Trim()
            $inSection = ($section -eq 'probe')
            continue
        }
        if (-not $inSection) { continue }
        if ($trimmed.StartsWith('#')) { continue }
        if (-not $trimmed.Contains('|')) { continue }

        $fields = $trimmed.Split('|') | ForEach-Object { $_.Trim() }
        if ($fields.Count -lt 2) { continue }
        if ($fields[0] -ne $Family) { continue }
        return $fields[1]
    }
    return ''
}

# 探测载荷的参考字节数：Get-NswMirrorProbeSize <family>
# 直连下载该路径应有的字节数。用作「小体积错误页」的判据：
# 完整传完但体积远小于它 → 多半是错误页，判为不可用。
function Get-NswMirrorProbeSize {
    param([string]$Family)

    if (-not (Test-Path -LiteralPath $script:NSW_MIRRORS_FILE)) { return '' }

    $inSection = $false
    foreach ($line in [System.IO.File]::ReadAllLines($script:NSW_MIRRORS_FILE)) {
        $trimmed = $line.Trim()
        if ($trimmed.StartsWith('[')) {
            $section = $trimmed.TrimStart('[').TrimEnd(']').Trim()
            $inSection = ($section -eq 'probe')
            continue
        }
        if (-not $inSection) { continue }
        if ($trimmed.StartsWith('#')) { continue }
        if (-not $trimmed.Contains('|')) { continue }

        $fields = $trimmed.Split('|') | ForEach-Object { $_.Trim() }
        if ($fields.Count -lt 3) { continue }
        if ($fields[0] -ne $Family) { continue }
        return $fields[2]
    }
    return ''
}

function Get-NswMirrorBase {
    param(
        [string]$Family,
        [string]$Name
    )
    if (-not $Name) { return '' }
    $hit = Get-NswMirrorLines -Family $Family | Where-Object { $_.Split('|')[0] -eq $Name } | Select-Object -First 1
    if (-not $hit) { return '' }
    return $hit.Split('|')[1]
}

# 首选镜像：优先用户配置的 mirror，其次清单第一条
function Get-NswMirrorPreferred {
    param([string]$Family)

    $want = Get-NswConfigGlobal -Name 'mirror'
    if ($want) {
        $base = Get-NswMirrorBase -Family $Family -Name $want
        if ($base) { return $want }
    }
    return (Get-NswMirrorNames -Family $Family | Select-Object -First 1)
}
