# pip 适配器：pip config --user proxy + index-url
# 与 npm 结论相反（坑 14）：pypi 官方源慢，清华镜像快 5 倍，因此默认通道是 mirror。
# 用 `pip config --user` 而不是直接编辑文件：pip 自己决定配置文件位置
# （Windows 上实际落在 %APPDATA%\pip\pip.ini 或 ~\pip\pip.ini）。

Set-StrictMode -Version Latest

# 定位 pip 可执行文件：优先 pip3，回落 pip
function Get-NswPipCmd {
    $p3 = Get-Command pip3 -ErrorAction SilentlyContinue
    if ($p3) { return $p3.Source }
    $p = Get-Command pip -ErrorAction SilentlyContinue
    if ($p) { return $p.Source }
    return $null
}

# pip 的 stdout 必须吞掉：适配器函数只应返回查询结果
function Invoke-NswPip {
    param([Parameter(ValueFromRemainingArguments = $true)][string[]]$PipArgs)
    $cmd = Get-NswPipCmd
    if (-not $cmd) { return }
    $out = & $cmd @PipArgs 2>$null
    return ($out | Where-Object { $_ -ne $null -and $_ -ne '' })
}

function Clear-NswPip {
    Invoke-NswPip config --user unset global.proxy     | Out-Null
    Invoke-NswPip config --user unset global.index-url | Out-Null
}

function Set-NswPipProxy {
    param([Parameter(Mandatory = $true)][string]$Url)
    Invoke-NswPip config --user unset global.index-url | Out-Null
    Invoke-NswPip config --user set global.proxy $Url  | Out-Null
}

function Set-NswPipMirror {
    param([Parameter(Mandatory = $true)][string]$Name)

    $base = Get-NswMirrorBase -Family 'pypi' -Name $Name
    if (-not $base) { return $false }

    Invoke-NswPip config --user unset global.proxy | Out-Null
    Invoke-NswPip config --user set global.index-url $base | Out-Null
    return $true
}

function Get-NswPipChannel {
    $idx = Invoke-NswPip config --user get global.index-url
    $proxy = Invoke-NswPip config --user get global.proxy

    if ($idx) {
        $target = $idx.TrimEnd('/')
        foreach ($line in (Get-NswMirrorLines -Family 'pypi')) {
            $fields = $line.Split('|')
            if ($fields[1].TrimEnd('/') -eq $target) {
                return "mirror:$($fields[0])"
            }
        }
        return "mirror:$idx"
    }

    if ($proxy) { return 'proxy' }
    return 'off'
}

function Test-NswPipVerify {
    $ch = Get-NswPipChannel
    if ($ch -like 'mirror:*') {
        $name = $ch.Substring(7)
        $base = Get-NswMirrorBase -Family 'pypi' -Name $name
        if (-not $base) { return '000 -' }
        $url = "${base}requests/"
    } else {
        $url = 'https://pypi.org/simple/requests/'
    }

    $proxy = ''
    if ($ch -eq 'proxy') { $proxy = Invoke-NswPip config --user get global.proxy }
    return (Invoke-NswProbe -Url $url -Proxy $proxy)
}

# pip 配置文件候选路径（install/uninstall 备份用）
# Windows 实际位置由 pip 决定，这里列出已知候选
function Get-NswPipConfigPaths {
    $paths = @()
    if ($env:APPDATA) { $paths += (Join-Path $env:APPDATA 'pip\pip.ini') }
    $paths += (Join-Path $HOME 'pip\pip.ini')
    $paths += (Join-Path $HOME '.pip\pip.conf')
    if ($env:XDG_CONFIG_HOME) { $paths += (Join-Path $env:XDG_CONFIG_HOME 'pip\pip.conf') }
    return $paths
}
