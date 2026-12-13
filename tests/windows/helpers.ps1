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
. (Join-Path $script:NSWTestRoot 'platform/windows.ps1')
. (Join-Path $script:NSWTestRoot 'lib/windows/detect.ps1')
. (Join-Path $script:NSWTestRoot 'lib/windows/route.ps1')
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

# ── 环境隔离 ────────────────────────────────────────────────
#
# 必须在**顶层**做，不能放在 BeforeAll 里：
# Pester 5 只在「发现阶段」扫描**测试文件本身**的 BeforeAll/AfterAll，
# 被 dot-source 进来的文件里的同名块根本不会被执行 ——
# 于是隔离环境从未生效，测试直接写用户的真实 ~/.gitconfig 与 ~/.npmrc
# （实测：跑完 Pester 后用户真实的 .npmrc 被删了）。
#
# 顶层代码在 dot-source 时立即执行，也就是在「发现阶段」——
# 此时改环境变量对随后运行的用例同样有效。
$script:NSWRealHome = $HOME
# 临时 HOME 的路径**按进程固定**（不是每个测试文件一个）：
# 每个测试文件都会 dot-source 本文件一次，按进程固定才能让整轮测试
# 共用一个目录 —— 否则每轮测试留下一堆临时目录。
$script:NSWTestHome = Join-Path ([System.IO.Path]::GetTempPath()) ("nsw-test-$PID")
if (-not (Test-Path -LiteralPath $script:NSWTestHome)) {
    New-Item -ItemType Directory -Path $script:NSWTestHome -Force | Out-Null
}
$env:HOME = $script:NSWTestHome
$env:USERPROFILE = $script:NSWTestHome
$env:XDG_CONFIG_HOME = Join-Path $script:NSWTestHome '.config'
$env:GIT_CONFIG_GLOBAL = Join-Path $script:NSWTestHome '.gitconfig'
$env:GIT_CONFIG_SYSTEM = '/dev/null'
$env:NO_COLOR = '1'

# APPDATA / LOCALAPPDATA 也要重定向：pip 的用户配置目录由它们决定，
# 重定向之前 pip 会退回到**相对路径** .\pip\pip.ini ——
# 也就是把配置文件写进当前工作目录（仓库根），污染工作区。
$env:APPDATA = Join-Path $script:NSWTestHome 'AppData\Roaming'
$env:LOCALAPPDATA = Join-Path $script:NSWTestHome 'AppData\Local'
New-Item -ItemType Directory -Path $env:APPDATA -Force | Out-Null
New-Item -ItemType Directory -Path $env:LOCALAPPDATA -Force | Out-Null

# npm 有三层配置（global / user / project），读取时**合并**、越靠前优先级越高：
#   project = <npm local prefix>/.npmrc
#   user    = %USERPROFILE%/.npmrc
#
# npm 的 local prefix 是从当前目录**往上找** package.json 或 node_modules 得到的，
# 找不到就退回 home 目录。所以在仓库里跑 npm，project 级往往就是
# 用户主目录下的 .npmrc —— 读取会带上用户的真实配置，
# 而 `npm config delete`（不带 --location）会**把键从所有层级里删掉**，
# 于是测试会删掉用户真实的 ~/.npmrc（实测发生过）。
#
# 两道防线：
#   1. npm_config_userconfig 显式指定 user 级文件 → 写/读都不落到用户主目录
#   2. 把工作目录切到临时 HOME → local prefix 落在临时目录里，
#      project 级 .npmrc 也就落在临时目录
$env:npm_config_userconfig = Join-Path $script:NSWTestHome '.npmrc'
Set-Content -LiteralPath (Join-Path $script:NSWTestHome 'package.json') -Value '{"name":"nsw-test","version":"1.0.0"}' -Encoding UTF8
Set-Location -LiteralPath $script:NSWTestHome

# 代理相关状态由 mock 控制：注册表读不到真实值，统一走 mock 函数
$script:NSWMockProxyMode = 'none'      # none | http | pac
$script:NSWMockProxyHost = '127.0.0.1'
$script:NSWMockProxyPort = '51081'
$script:NSWMockPacUrl = ''
$script:NSWMockPortAlive = $true
$script:NSWMockCurlResult = '200 0.120000'

# 测速默认也走 mock：否则 use default 会真的去连网（每次 10s 超时 × N 个候选）。
# 默认值：直连 5 秒、imciel 1 秒（最快）。
$script:NSWMockRouteSpeed = @{
    'https://github.com/*'           = '200 279132 5.0 0'
    '*ghproxy.imciel.com/*'         = '200 279132 1.0 0'
    '*ghproxy.net/*'                = '200 279132 9.0 0'
    '*gh-proxy.com/*'               = '200 279132 8.0 0'
    '*ghfast.top/*'                 = '000 0 10 28'
    'https://pypi.org/simple/*'     = '200 538021 5.0 0'
    '*pypi.tuna.tsinghua.edu.cn/*'  = '200 391865 1.0 0'
    '*mirrors.aliyun.com/*'         = '200 391867 4.0 0'
    'https://registry.npmjs.org/*'   = '200 247678 5.0 0'
    '*registry.npmmirror.com/*'     = '200 209137 1.0 0'
}

# ── 清理 ────────────────────────────────────────────────────
#
# 同样不能放 AfterAll（理由同环境隔离那段）：被 dot-source 的文件里的
# AfterAll 不会被 Pester 执行。
# 用 Register-EngineEvent 在进程退出时清理 —— 无论 Pester 怎么跑，
# 临时 HOME 都会被删掉。
# 清理上一轮遗留的临时目录（按进程固定目录，上一轮进程已退出）。
# 当前这个目录留给 tests/windows/run-tests.ps1 在整轮结束后删。
$stale = Get-ChildItem -LiteralPath ([System.IO.Path]::GetTempPath()) -Directory -Filter 'nsw-test-*' -ErrorAction SilentlyContinue
foreach ($d in $stale) {
    if ($d.FullName -eq $script:NSWTestHome) { continue }
    Remove-Item -LiteralPath $d.FullName -Recurse -Force -ErrorAction SilentlyContinue
}

# 代理在监听
function Set-NswMockProxyUp {
    param([int]$Port = 51081)
    $script:NSWMockProxyMode = 'http'
    $script:NSWMockProxyHost = '127.0.0.1'
    $script:NSWMockProxyPort = "$Port"
    $script:NSWMockPortAlive = $true
    # 代理在不在会改变候选集合（代理是候选之一），旧实测结果作废
    $script:NSWRouteRows = @()
}

# 代理已退出：配置还在，但端口没人监听（典型场景：代理客户端已退出）
function Set-NswMockProxyDown {
    param([int]$Port = 51081)
    $script:NSWMockProxyMode = 'http'
    $script:NSWMockProxyHost = '127.0.0.1'
    $script:NSWMockProxyPort = "$Port"
    $script:NSWMockPortAlive = $false
    $script:NSWRouteRows = @()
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

# mock 测速结果：模式 → "<http_code> <字节数> <耗时> <退出码>"
# 用 '*' 之类的通配模式匹配 URL（不是子串 —— 镜像的 URL 里也含 github.com）。
# 特殊键 'proxy' 只匹配走代理的请求。
# 速度 = 字节 / 耗时，所以耗时越小越快。
function Set-NswMockRouteSpeed {
    param([hashtable]$Map)
    $script:NSWMockRouteSpeed = $Map
}

# 恢复测速 mock 的默认值（默认直连 5 秒、imciel 1 秒）
function Clear-NswMockRouteSpeed {
    $script:NSWMockRouteSpeed = @{
        'https://github.com/*'           = '200 279132 5.0 0'
        '*ghproxy.imciel.com/*'         = '200 279132 1.0 0'
        '*ghproxy.net/*'                = '200 279132 9.0 0'
        '*gh-proxy.com/*'               = '200 279132 8.0 0'
        '*ghfast.top/*'                 = '000 0 10 28'
        'https://pypi.org/simple/*'     = '200 538021 5.0 0'
        '*pypi.tuna.tsinghua.edu.cn/*'  = '200 391865 1.0 0'
        '*mirrors.aliyun.com/*'         = '200 391867 4.0 0'
        'https://registry.npmjs.org/*'   = '200 247678 5.0 0'
        '*registry.npmmirror.com/*'     = '200 209137 1.0 0'
    }
}

# 清掉上次实测的结果（用例之间不串味）
function Reset-NswRouteRows {
    $script:NSWRouteRows = @()
}
