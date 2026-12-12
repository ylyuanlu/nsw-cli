#!/usr/bin/env pwsh
<#
    nsw 安装脚本（Windows）
      .\install.ps1           正常安装
      .\install.ps1 --check   只读预检：不修改任何东西，仅报告将要做什么

    与 bash 版 install.sh（macOS / Linux）的设计一致（幂等 / 先备份 / 预检不猜）：
      1 幂等，重复执行不重复写 PATH
      2 修改任何用户配置前先备份
      3 PATH 探测失败就打印手动步骤，不猜
      4 平台预检：非 Windows 直接退出
      5 set 严格模式
      6 拒绝被 dot-source 执行
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Continue'

# ── 0. 执行方式检测 ─────────────────────────────────────────
# dot-source 会污染调用方 shell（改了 $ErrorActionPreference 等），
# 这里直接拒绝。判断依据：dot-source 时 $MyInvocation.InvocationName 是 '.'
$invocationName = $MyInvocation.InvocationName
if ($invocationName -eq '.') {
    Write-Host 'nsw: 请直接执行 .\install.ps1，不要 dot-source 它' -ForegroundColor Red
    exit 1
}

$script:NSW_ROOT = $PSScriptRoot
$script:NSW_BIN_DIR = Join-Path $env:LOCALAPPDATA 'nsw\bin'
$script:NSW_CONFIG_DIR = if ($env:XDG_CONFIG_HOME) { Join-Path $env:XDG_CONFIG_HOME 'nsw' } else { Join-Path $HOME '.config/nsw' }
$script:NSW_CONFIG_FILE = Join-Path $script:NSW_CONFIG_DIR 'config.ini'
$script:NSW_CMD = Join-Path $script:NSW_BIN_DIR 'nsw.cmd'
$script:CHECK = $false
if ($args.Count -gt 0 -and $args[0] -eq '--check') { $script:CHECK = $true }

function Write-Step { Write-Host "`n▸ $($args[0])" }
function Write-Say  { Write-Host "    $($args[0])" }
function Die       { Write-Host "    ✗ $($args[0])" -ForegroundColor Red; exit 1 }

# pip 的配置文件候选路径（与 lib/windows/adapters/pip.ps1 的 Get-NswPipConfigPaths 一致）
function Get-NswPipConfigPaths {
    $paths = @()
    if ($env:APPDATA) { $paths += (Join-Path $env:APPDATA 'pip\pip.ini') }
    $paths += (Join-Path $HOME 'pip\pip.ini')
    $paths += (Join-Path $HOME '.pip\pip.conf')
    if ($env:XDG_CONFIG_HOME) { $paths += (Join-Path $env:XDG_CONFIG_HOME 'pip\pip.conf') }
    return $paths
}

# 生成 .cmd 包装脚本
# 不能用符号链接：Windows 创建符号链接需要管理员或开发者模式。
# .cmd 零依赖，任何用户可用。
#
# 以仓库内的 nsw.cmd 为模板，把 NSW_ROOT 写死为实际安装目录，
# 避免「模板一份、生成一份」两份实现漂移。
function Set-NswCmdWrapper {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Root
    )

    $template = Join-Path $script:NSW_ROOT 'nsw.cmd'
    if (-not (Test-Path -LiteralPath $template)) {
        Die "缺少模板文件: $template"
    }
    $content = [System.IO.File]::ReadAllText($template)
    # 模板里是 `if "%NSW_ROOT%"=="" set "NSW_ROOT=%~dp0"`，
    # 安装后要跳过这段回退，直接写死安装目录。
    $content = $content -replace '(?m)^if "%NSW_ROOT%"=="" set "NSW_ROOT=%~dp0"$', "set `"NSW_ROOT=$Root`""
    $content = $content -replace '(?m)^if "%NSW_ROOT:~-1%"=="\\" set "NSW_ROOT=%NSW_ROOT:~0,-1%"$', ''
    [System.IO.File]::WriteAllText($Path, $content, (New-Object System.Text.ASCIIEncoding))
}

$banner = 'nsw 安装器'
if ($script:CHECK) { $banner = 'nsw 安装器（只读预检，不会修改任何文件）' }
Write-Host "`n$banner"
Write-Host "  源目录: $($script:NSW_ROOT)"

# ── 1. 平台预检 ────────────────────────────────────────────
Write-Step '平台检查'
# 不能用 $IsWindows：它是 PowerShell 6+ 才有的自动变量，
# 在 5.1（Windows 10/11 系统自带）下未定义，StrictMode 会直接抛错。
if ($env:OS -ne 'Windows_NT') {
    Die "Windows 版仅支持 Windows（当前: $($env:OS)）"
}
# 报告操作系统版本而非 PowerShell 版本（与 platform/windows.ps1 的 Get-NswPlatformName 一致）
Write-Say "Windows $([System.Environment]::OSVersion.Version) (PowerShell $($PSVersionTable.PSVersion))"

# ── 2. 依赖检查 ────────────────────────────────────────────
Write-Step '依赖检查'
# git 必须存在：nsw 的核心就是写 git config。
# npm / pip 缺失只提示不阻断 —— 不是所有用户都装了 Node / Python，
# 缺了只是对应的适配器不生效，不影响其余功能。
$hardMissing = @()
foreach ($dep in @('git', 'npm', 'pip3', 'pip')) {
    if (Get-Command $dep -ErrorAction SilentlyContinue) {
        Write-Say "✓ $dep"
    } else {
        Write-Say "✗ $dep 缺失"
        if ($dep -eq 'git') { $hardMissing += $dep }
    }
}
if ($hardMissing.Count -gt 0) {
    Die "缺少依赖: $($hardMissing -join ' ')"
}
# pip3 / pip 都没有时提示（不阻断）
if (-not (Get-Command pip3 -ErrorAction SilentlyContinue) -and
    -not (Get-Command pip -ErrorAction SilentlyContinue)) {
    Write-Say '⚠ 未找到 pip，pip 相关通道将不生效'
}

# ── 3. 备份将被改动的配置 ──────────────────────────────────
Write-Step '备份现有配置'
$backupDir = Join-Path $script:NSW_CONFIG_DIR ("backup/" + (Get-Date -Format 'yyyyMMdd-HHmmss'))
$targets = @(
    (Join-Path $HOME '.gitconfig'),
    (Join-Path $HOME '.npmrc')
)
# pip 的配置位置由 pip 自己决定，这里列出已知候选
$targets += Get-NswPipConfigPaths

$backed = $false
# manifest：记录「备份文件名 → 原始绝对路径」。
# 靠文件名反推原始路径不可靠（pip 有多个候选位置，APPDATA 路径还可能被截断），
# 还原时优先读 manifest，缺失才回退到文件名反推。
$manifest = @()
foreach ($f in $targets) {
    if (-not (Test-Path -LiteralPath $f)) { continue }
    if ($script:CHECK) {
        Write-Say "[预检] 将备份 $f"
    } else {
        if (-not (Test-Path -LiteralPath $backupDir)) {
            New-Item -ItemType Directory -Path $backupDir -Force | Out-Null
        }
        $name = ($f -replace [regex]::Escape($HOME + '\'), '') -replace '\\', '_'
        Copy-Item -LiteralPath $f -Destination (Join-Path $backupDir $name) -Force
        $manifest += "$name`t$f"
        Write-Say "✓ $f"
    }
    $backed = $true
}
if (-not $backed) { Write-Say '（没有需要备份的配置）' }
if (-not $script:CHECK -and $backed) {
    # manifest 必须与备份文件同目录，uninstall.ps1 靠它还原原始路径
    $manifestPath = Join-Path $backupDir 'manifest.tsv'
    [System.IO.File]::WriteAllLines($manifestPath, $manifest, (New-Object System.Text.UTF8Encoding($false)))
    Write-Say "备份目录: $backupDir"
}

# ── 4. 初始化用户配置 ──────────────────────────────────────
Write-Step '初始化配置'
if (Test-Path -LiteralPath $script:NSW_CONFIG_FILE) {
    Write-Say "已存在，保持不变: $($script:NSW_CONFIG_FILE)"
} elseif ($script:CHECK) {
    Write-Say "[预检] 将创建 $($script:NSW_CONFIG_FILE)（git=mirror / npm=off / pip=mirror）"
} else {
    if (-not (Test-Path -LiteralPath $script:NSW_CONFIG_DIR)) {
        New-Item -ItemType Directory -Path $script:NSW_CONFIG_DIR -Force | Out-Null
    }
    Copy-Item -LiteralPath (Join-Path $script:NSW_ROOT 'config\nsw.conf') -Destination $script:NSW_CONFIG_FILE -Force
    Write-Say "✓ $($script:NSW_CONFIG_FILE)"
}

# ── 5. 安装命令入口 ────────────────────────────────────────
Write-Step '安装命令'
if (Test-Path -LiteralPath $script:NSW_CMD) {
    $existing = Get-Content -LiteralPath $script:NSW_CMD -Raw
    if ($existing -match [regex]::Escape($script:NSW_ROOT)) {
        Write-Say '命令入口已存在且指向正确，跳过'
    } elseif ($script:CHECK) {
        Write-Say "[预检] 将更新 $script:NSW_CMD → $($script:NSW_ROOT)"
    } else {
        Set-NswCmdWrapper -Path $script:NSW_CMD -Root $script:NSW_ROOT
        Write-Say "✓ $script:NSW_CMD → $($script:NSW_ROOT)"
    }
} elseif ($script:CHECK) {
    Write-Say "[预检] 将创建 $script:NSW_CMD → $($script:NSW_ROOT)"
} else {
    if (-not (Test-Path -LiteralPath $script:NSW_BIN_DIR)) {
        New-Item -ItemType Directory -Path $script:NSW_BIN_DIR -Force | Out-Null
    }
    Set-NswCmdWrapper -Path $script:NSW_CMD -Root $script:NSW_ROOT
    Write-Say "✓ $script:NSW_CMD → $($script:NSW_ROOT)"
}

# ── 6. PATH 集成（幂等）────────────────────────────────────
Write-Step 'PATH 集成'
$userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
$inPath = $false
if ($userPath) {
    # 用 -replace 去尾部反斜杠后比较：TrimEnd('\') 在 PS 5.1 解析器里容易出问题
    $binDir = $script:NSW_BIN_DIR -replace '\\+$', ''
    $parts = @($userPath -split ';')
    $inPath = @($parts | Where-Object { $_ -and (($_ -replace '\\+$', '') -eq $binDir) }).Count -gt 0
}
if ($inPath) {
    Write-Say "已在用户 PATH 中，跳过: $($script:NSW_BIN_DIR)"
} elseif ($script:CHECK) {
    Write-Say "[预检] 将把 $($script:NSW_BIN_DIR) 加入用户 PATH"
} else {
    $newPath = if ($userPath) { "$userPath;$($script:NSW_BIN_DIR)" } else { $script:NSW_BIN_DIR }
    [Environment]::SetEnvironmentVariable('Path', $newPath, 'User')
    Write-Say "✓ 已加入用户 PATH: $($script:NSW_BIN_DIR)"
}

# ── 7. 完成 ────────────────────────────────────────────────
Write-Step '完成'
if ($script:CHECK) {
    Write-Say '预检结束，未修改任何文件。去掉 --check 即可正式安装。'
} else {
    Write-Say '重新打开终端（让新的 PATH 生效）后即可使用：'
    Write-Say '  nsw status'
    Write-Say '  nsw use default'
    Write-Say '  nsw bench'
}
Write-Host ''
