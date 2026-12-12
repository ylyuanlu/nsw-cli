# 探测层：系统代理端点发现 + 端口存活探测 + HTTP 可用性探测。
# I4：代理端口只在运行时探测，永不硬编码。
#
# 与 bash 版 lib/detect.sh 一一对应。

Set-StrictMode -Version Latest

# 当前系统代理端点（host:port），无代理返回 $null
function Get-NswProxyEndpoint {
    $out = Get-NswPlatformProxy
    $fields = $out -split ' '
    $mode = $fields[0]
    $addr = if ($fields.Count -gt 1) { $fields[1] } else { '-' }
    $pac = if ($fields.Count -gt 2) { $fields[2] } else { '-' }

    switch ($mode) {
        'pac' {
            if ($pac -eq '-') { return $null }
            return $pac
        }
        { $_ -in @('http', 'https') } {
            if ($addr -eq '-') { return $null }
            return $addr
        }
        default { return $null }
    }
}

# I5 的前置判断：端口活着才算「代理可用」
function Test-NswProxyAlive {
    $hp = Get-NswProxyEndpoint
    if (-not $hp) { return $false }
    return (Test-NswHostPort -HostPort $hp)
}

function Get-NswProxyHttpUrl {
    $hp = Get-NswProxyEndpoint
    if (-not $hp) { return $null }
    return "http://$hp"
}

# HTTP 探测: Invoke-NswProbe <url> [proxy_url]
# 输出 "<http_code> <首字节耗时>"。用首字节而非总耗时：镜像 relay 到 GitHub 的
# 长尾可能十几秒，但那不说明通道不可用。
function Invoke-NswProbe {
    param(
        [Parameter(Mandatory = $true)][string]$Url,
        [string]$Proxy = ''
    )

    # mock：测试里固定返回，避免依赖真实网络。
    # 正常运行时该变量未设置，StrictMode 下直接读取会抛错，
    # 所以必须先判断存在性（platform/windows.ps1 对 NSWMockProxyMode 用的是同一套写法）。
    if ((Test-Path 'variable:script:NSWMockCurlResult') -and $script:NSWMockCurlResult) {
        return $script:NSWMockCurlResult
    }

    $timeout = Get-NswConfigProxy -Name 'probe_timeout'
    if (-not $timeout) { $timeout = 10 }

    # 用 curl.exe 而不是 Invoke-WebRequest：
    #   - IWR 会读系统代理设置，行为不可控
    #   - IWR 在 PS 5.1 上无法拿到首字节耗时
    #   - curl 的 -w 输出格式与 bash 版完全一致
    $curl = Get-NswCurlPath
    if (-not $curl) { return '000 0.000' }

    $args = @('-s', '-o', 'NUL', '--max-time', $timeout)
    if ($Proxy) { $args += @('-x', $Proxy) }
    $args += @('-w', '%{http_code} %{time_starttransfer}', $Url)

    try {
        $out = & $curl @args 2>$null
        if ($LASTEXITCODE -ne 0 -or -not $out) { return '000 0.000' }
        return ($out | Select-Object -Last 1).Trim()
    } catch {
        return '000 0.000'
    }
}

# 定位 curl.exe：优先 Git Bash / MSYS 的，再退回 Windows 自带的
function Get-NswCurlPath {
    $candidates = @(
        'C:\Program Files\Git\mingw64\bin\curl.exe',
        'C:\Program Files\Git\usr\bin\curl.exe',
        "$env:SystemRoot\System32\curl.exe"
    )
    foreach ($c in $candidates) {
        if (Test-Path -LiteralPath $c) { return $c }
    }
    $cmd = Get-Command curl.exe -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    return $null
}
