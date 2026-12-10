# Pester 公共夹具：每个用例独立临时 HOME，并 mock 代理设置与端口探测。
#
# 与 bash 版 tests/helpers.bash 的分工一致：真实 git / npm / pip 仍在临时 HOME 内读写，
# 验证的是真实行为而非 mock 行为。
#
# 库文件在顶层加载：Pester 的 BeforeAll 作用域与 It 块不同，
# 在 BeforeAll 里 dot-source 的函数在某些 Pester 版本下不可见。

Set-StrictMode -Version Latest

$script:NSWTestRoot = $null
$script:NSWRealHome = $null
$script:NSWTestHome = $null

# 仓库根
if (-not $script:NSWTestRoot) {
    $script:NSWTestRoot = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
}

# 载入被测库
. (Join-Path $script:NSWTestRoot 'lib/windows/ui.ps1')
. (Join-Path $script:NSWTestRoot 'lib/windows/config.ps1')
. (Join-Path $script:NSWTestRoot 'lib/windows/platform.ps1')
. (Join-Path $script:NSWTestRoot 'lib/windows/detect.ps1')
. (Join-Path $script:NSWTestRoot 'lib/windows/core.ps1')
. (Join-Path $script:NSWTestRoot 'lib/windows/adapters/git.ps1')
. (Join-Path $script:NSWTestRoot 'lib/windows/adapters/npm.ps1')
. (Join-Path $script:NSWTestRoot 'lib/windows/adapters/pip.ps1')
. (Join-Path $script:NSWTestRoot 'lib/windows/bench.ps1')
. (Join-Path $script:NSWTestRoot 'lib/windows/doctor.ps1')

function Get-NswTestRoot { return $script:NSWTestRoot }

function New-NswTestHome {
    $dir = Join-Path ([System.IO.Path]::GetTempPath()) ("nsw-test-" + [System.Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    return $dir
}

function Remove-NswTestHome {
    param([string]$Path)
    if (-not $Path) { return }
    if (-not (Test-Path -LiteralPath $Path)) { return }
    # 只删自己创建的临时目录，避免误删
    $full = [System.IO.Path]::GetFullPath($Path)
    $root = [System.IO.Path]::GetFullPath([System.IO.Path]::GetTempPath())
    if (-not $full.StartsWith($root)) { throw "拒绝删除非临时目录: $full" }
    Remove-Item -LiteralPath $full -Recurse -Force -ErrorAction SilentlyContinue
}

BeforeAll {
    $script:NSWRealHome = $HOME
    $script:NSWTestHome = New-NswTestHome
    $env:HOME = $script:NSWTestHome
    $env:USERPROFILE = $script:NSWTestHome
    $env:XDG_CONFIG_HOME = Join-Path $script:NSWTestHome '.config'
    $env:GIT_CONFIG_GLOBAL = Join-Path $script:NSWTestHome '.gitconfig'
    $env:GIT_CONFIG_SYSTEM = '/dev/null'
    $env:NO_COLOR = '1'

    # 代理相关状态由 mock 控制：注册表读不到真实值，统一走 mock 函数
    $script:NSWMockProxyMode = 'none'      # none | http | pac
    $script:NSWMockProxyHost = '127.0.0.1'
    $script:NSWMockProxyPort = '51081'
    $script:NSWMockPacUrl = ''
    $script:NSWMockPortAlive = $true
    $script:NSWMockCurlResult = '200 0.120000'
}

AfterAll {
    $env:HOME = $script:NSWRealHome
    $env:USERPROFILE = $script:NSWRealHome
    Remove-NswTestHome -Path $script:NSWTestHome
}

# 代理在监听
function Set-NswMockProxyUp {
    param([int]$Port = 51081)
    $script:NSWMockProxyMode = 'http'
    $script:NSWMockProxyHost = '127.0.0.1'
    $script:NSWMockProxyPort = "$Port"
    $script:NSWMockPortAlive = $true
}

# 代理已退出：配置还在，但端口没人监听（典型场景：代理客户端已退出）
function Set-NswMockProxyDown {
    param([int]$Port = 51081)
    $script:NSWMockProxyMode = 'http'
    $script:NSWMockProxyHost = '127.0.0.1'
    $script:NSWMockProxyPort = "$Port"
    $script:NSWMockPortAlive = $false
}

# PAC 模式
function Set-NswMockProxyPac {
    param([int]$Port = 51081)
    $script:NSWMockProxyMode = 'pac'
    $script:NSWMockPacUrl = "http://127.0.0.1:$Port/myss.pac"
    $script:NSWMockPortAlive = $true
}

function Set-NswMockNoProxy {
    $script:NSWMockProxyMode = 'none'
    $script:NSWMockPacUrl = ''
    $script:NSWMockPortAlive = $false
}

# mock curl 探测结果（避免依赖真实网络）
function Set-NswMockCurlResult {
    param([string]$Result = '200 0.120000')
    $script:NSWMockCurlResult = $Result
}
