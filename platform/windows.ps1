# 平台层（Windows）：系统代理发现。
# 平台差异只允许出现在这一层，核心逻辑不感知具体系统。
#
# 三个平台的平台层都在 platform/ 下，各自对应一个系统：
#   darwin.sh   macOS  scutil --proxy → ProxyAutoConfigEnable / ProxyAutoConfigURLString / HTTPSEnable...
#   linux.sh    Linux  代理环境变量 → GNOME gsettings → KDE kioslaverc
#   windows.ps1 Windows 注册表 HKCU\...\Internet Settings → ProxyEnable / ProxyServer / AutoConfigURL
#
# 归一化输出与 bash 版一致：<mode> <host:port> <pac_url>
#   mode: none | pac | http | https

Set-StrictMode -Version Latest

$script:NSWRegistryProxyPath = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'

# mock 状态：测试用。正常运行时这些变量未被设置，走真实注册表。
if (-not (Test-Path 'variable:script:NSWMockProxyMode')) { $script:NSWMockProxyMode = '' }

function Get-NswPlatformName {
    $ver = [System.Environment]::OSVersion.Version.ToString()
    return "Windows $ver"
}

# 读取注册表中的代理设置
# 返回 hashtable: ProxyEnable(int) / ProxyServer(string) / AutoConfigURL(string)
function Get-NswRegistryProxySettings {
    $result = @{
        ProxyEnable   = 0
        ProxyServer   = ''
        AutoConfigURL = ''
    }
    try {
        $key = Get-ItemProperty -Path $script:NSWRegistryProxyPath -ErrorAction Stop
        if ($null -ne $key.PSObject.Properties['ProxyEnable']) {
            $result.ProxyEnable = [int]$key.ProxyEnable
        }
        if ($null -ne $key.PSObject.Properties['ProxyServer']) {
            $result.ProxyServer = [string]$key.ProxyServer
        }
        if ($null -ne $key.PSObject.Properties['AutoConfigURL']) {
            $result.AutoConfigURL = [string]$key.AutoConfigURL
        }
    } catch {
        # 注册表项不存在或无权限：视为未开启代理
    }
    return $result
}

# 解析 ProxyServer 的多协议格式
# 实际值形如 "http=http://127.0.0.1:31180;https=http://127.0.0.1:31181"
# 也可能只有一项 "127.0.0.1:7890" 或 "http://127.0.0.1:7890"
# 返回 hashtable: 每个协议 => host:port
function ConvertFrom-NswProxyServerString {
    param([string]$Value)

    $map = @{}
    if (-not $Value) { return $map }

    $parts = $Value -split ';'
    foreach ($part in $parts) {
        $p = $part.Trim()
        if (-not $p) { continue }

        if ($p -match '^(?<proto>[a-zA-Z]+)=(?<rest>.+)$') {
            $proto = $Matches['proto'].ToLowerInvariant()
            $rest = $Matches['rest'].Trim()
        } else {
            # 无协议前缀：视为通用代理
            $proto = 'http'
            $rest = $p
        }

        # 剥掉 scheme，只留 host:port
        $hostPort = $rest -replace '^[a-zA-Z]+://', ''
        $hostPort = $hostPort.TrimEnd('/')
        if ($hostPort) { $map[$proto] = $hostPort }
    }
    return $map
}

# 提取 host:port 中的端口部分
function Get-NswHostPort {
    param([string]$HostPort)
    if (-not $HostPort) { return '' }
    if ($HostPort -notmatch '^(?<host>[0-9]{1,3}(\.[0-9]{1,3}){3}):(?<port>[0-9]+)$') { return '' }
    return $Matches['host'] + ':' + $Matches['port']
}

# 当前系统代理端点，归一化为 "<mode> <host:port> <pac_url>"
function Get-NswPlatformProxy {
    # 测试 mock 优先
    if ($script:NSWMockProxyMode) {
        switch ($script:NSWMockProxyMode) {
            'pac' {
                $hp = "$($script:NSWMockProxyHost):$($script:NSWMockProxyPort)"
                return "pac $hp $($script:NSWMockPacUrl)"
            }
            'http' {
                $hp = "$($script:NSWMockProxyHost):$($script:NSWMockProxyPort)"
                return "http $hp -"
            }
            default {
                return 'none - -'
            }
        }
    }

    $settings = Get-NswRegistryProxySettings

    # PAC 模式优先：AutoConfigURL 有值且 ProxyEnable 为 1
    if ($settings.AutoConfigURL -and $settings.ProxyEnable -eq 1) {
        $pacUrl = $settings.AutoConfigURL.Trim()
        $hp = Get-NswHostPortFromUrl -Url $pacUrl
        if ($hp) { return "pac $hp $pacUrl" }
    }

    # 显式代理模式
    if ($settings.ProxyEnable -eq 1 -and $settings.ProxyServer) {
        $map = ConvertFrom-NswProxyServerString -Value $settings.ProxyServer

        # 优先 https，其次 http
        foreach ($proto in @('https', 'http')) {
            if ($map.ContainsKey($proto)) {
                $hp = Get-NswHostPort -HostPort $map[$proto]
                if ($hp) { return "$proto $hp -" }
            }
        }
    }

    return 'none - -'
}

# 从 URL 中取出 host:port
function Get-NswHostPortFromUrl {
    param([string]$Url)
    if (-not $Url) { return '' }
    $hostPort = ($Url -replace '^[a-zA-Z]+://', '') -split '/' | Select-Object -First 1
    return (Get-NswHostPort -HostPort $hostPort)
}

# 端口是否在监听
# 替代 macOS 的 `nc -z -w 1`（Windows 默认无 nc）
function Test-NswHostPort {
    param([string]$HostPort)

    if (-not $HostPort) { return $false }

    # mock 控制：测试里可模拟「端口没人监听」
    if ($script:NSWMockProxyMode) { return [bool]$script:NSWMockPortAlive }

    if ($HostPort -notmatch '^(?<host>[0-9]{1,3}(\.[0-9]{1,3}){3}):(?<port>[0-9]+)$') { return $false }
    $host = $Matches['host']
    $port = [int]$Matches['port']

    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $async = $client.BeginConnect($host, $port, $null, $null)
        # 1 秒超时，与 nc -w 1 对齐
        if (-not $async.AsyncWaitHandle.WaitOne(1000, $false)) { return $false }
        $client.EndConnect($async)
        return $true
    } catch {
        return $false
    } finally {
        $client.Close()
    }
}
