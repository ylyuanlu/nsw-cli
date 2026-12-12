#!/usr/bin/env pwsh
<#
    nsw 卸载脚本（Windows，幂等）
      .\uninstall.ps1            移除命令入口与 PATH；保留配置与备份
      .\uninstall.ps1 --restore  额外从最近的备份还原被修改过的工具配置
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Continue'

# 与 install.ps1 同一套守卫：dot-source 会污染调用方 shell
if ($MyInvocation.InvocationName -eq '.') {
    Write-Host 'nsw: 请直接执行 .\uninstall.ps1，不要 dot-source 它' -ForegroundColor Red
    exit 1
}

$script:NSW_ROOT = $PSScriptRoot
$script:NSW_BIN_DIR = Join-Path $env:LOCALAPPDATA 'nsw\bin'
$script:NSW_CMD = Join-Path $script:NSW_BIN_DIR 'nsw.cmd'
$script:NSW_CONFIG_DIR = if ($env:XDG_CONFIG_HOME) { Join-Path $env:XDG_CONFIG_HOME 'nsw' } else { Join-Path $HOME '.config/nsw' }
$script:RESTORE = $false
if ($args.Count -gt 0 -and $args[0] -eq '--restore') { $script:RESTORE = $true }

# 输出层与 nsw 命令共用一套视觉规范（颜色 / 缩进 / 对齐）
. (Join-Path $PSScriptRoot 'lib\windows\ui.ps1')
Initialize-NswColor

function Write-Say { Write-NswInfo $args[0] }

Write-NswBanner -Title 'nsw 卸载器' -Subtitle '移除命令入口与 PATH'

# ── 1. 移除命令入口 ────────────────────────────────────────
Write-NswHead '命令'
if (Test-Path -LiteralPath $script:NSW_CMD) {
    $content = Get-Content -LiteralPath $script:NSW_CMD -Raw
    if ($content -match [regex]::Escape($script:NSW_ROOT)) {
        Remove-Item -LiteralPath $script:NSW_CMD -Force
        Write-NswOk "已删除 $script:NSW_CMD"
    } else {
        Write-NswNote "跳过 $script:NSW_CMD 不指向本仓库"
    }
} else {
    Write-NswNote '命令入口不存在，跳过'
}

# ── 2. 从用户 PATH 移除 ────────────────────────────────────
Write-NswHead 'PATH'
$userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
if ($userPath) {
    # 用 -replace 去掉尾部反斜杠后比较：TrimEnd('\') 在 PS 5.1 的解析器里
    # 与管道/比较运算符混用时容易出问题，-replace 更稳。
    $binDir = $script:NSW_BIN_DIR -replace '\\+$', ''
    $parts = @($userPath -split ';')
    $kept = @($parts | Where-Object { $_ -and (($_ -replace '\\+$', '') -ne $binDir) })
    if ($kept.Count -lt $parts.Count) {
        [Environment]::SetEnvironmentVariable('Path', ($kept -join ';'), 'User')
        Write-NswOk "已从用户 PATH 移除 $($script:NSW_BIN_DIR)"
    } else {
        Write-NswNote '用户 PATH 中没有本工具目录，跳过'
    }
} else {
    Write-NswNote '用户 PATH 为空，跳过'
}

# ── 3. 还原备份（可选）─────────────────────────────────────
Write-NswHead '还原备份'
if (-not $script:RESTORE) {
    Write-NswNote '未指定 --restore，保留现有工具配置'
} else {
    $backupRoot = Join-Path $script:NSW_CONFIG_DIR 'backup'
    if (-not (Test-Path -LiteralPath $backupRoot)) {
        Write-NswNote '没有找到备份，跳过'
    } else {
        $latest = Get-ChildItem -LiteralPath $backupRoot -Directory |
            Sort-Object Name | Select-Object -Last 1
        if (-not $latest) {
            Write-NswNote '备份目录为空，跳过'
        } else {
            # 优先读 manifest（install.ps1 写入的「备份文件名 → 原始路径」）。
            # 靠文件名反推不可靠：pip 有多个候选位置，APPDATA 路径还可能被截断。
            $destMap = @{}
            $manifestPath = Join-Path $latest.FullName 'manifest.tsv'
            if (Test-Path -LiteralPath $manifestPath) {
                foreach ($line in [System.IO.File]::ReadAllLines($manifestPath)) {
                    if (-not $line) { continue }
                    $parts = $line -split "`t", 2
                    if ($parts.Count -eq 2) { $destMap[$parts[0]] = $parts[1] }
                }
            }

            $restored = $false
            foreach ($f in (Get-ChildItem -LiteralPath $latest.FullName -File)) {
                # manifest 自身不是备份文件
                if ($f.Name -eq 'manifest.tsv') { continue }

                $dest = ''
                if ($destMap.ContainsKey($f.Name)) {
                    $dest = $destMap[$f.Name]
                } else {
                    # 回退：旧版备份没有 manifest，只能按文件名反推
                    switch -Regex ($f.Name) {
                        'gitconfig$' { $dest = Join-Path $HOME '.gitconfig' }
                        'npmrc$'     { $dest = Join-Path $HOME '.npmrc' }
                        default      { $dest = '' }
                    }
                }

                if (-not $dest) {
                    Write-NswNote "跳过无法定位的备份 $($f.Name)"
                    continue
                }
                $destDir = Split-Path -Parent $dest
                if ($destDir -and -not (Test-Path -LiteralPath $destDir)) {
                    New-Item -ItemType Directory -Path $destDir -Force | Out-Null
                }
                Copy-Item -LiteralPath $f.FullName -Destination $dest -Force
                Write-NswOk "已还原 $dest"
                $restored = $true
            }
            if (-not $restored) { Write-NswNote "备份目录为空 $($latest.FullName)" }
        }
    }
}

Write-Host ''
Write-NswNote '若仍残留 nsw 写入的代理 / 镜像配置，可手动执行：'
Write-NswInfo '  git config --global --unset http.proxy'
Write-NswInfo '  npm config delete proxy'
Write-NswInfo '  pip config --user unset global.index-url'
Write-Host ''
