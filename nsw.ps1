#!/usr/bin/env pwsh
<#
    nsw —— GitHub 加速器 · Windows 版入口
    让 git / npm / pip 走对通道：代理端口自动发现，代理不可用时自动降级到镜像。

    与 bash 版 bin/nsw（macOS / Linux）并行存在，行为一致。
#>

# PS 5.1 是 Windows 10/11 唯一保证存在的版本，因此语法基线锁定在 5.1：
#   不用三元运算符、不用 && / ||、不用 ??、不用三元链。
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Continue'

# 仓库根：$PSScriptRoot 指向本文件所在目录，不依赖软链解析
# （Windows 上 ln -s 会静默降级为拷贝，靠 readlink 定位会失败）
$script:NSW_ROOT = $PSScriptRoot
$env:NSW_ROOT = $script:NSW_ROOT

$script:NSW_LIB = Join-Path $script:NSW_ROOT 'lib/windows'

# shellcheck source=/dev/null
. (Join-Path $script:NSW_LIB 'ui.ps1')
Initialize-NswColor

# shellcheck source=/dev/null
. (Join-Path $script:NSW_LIB 'config.ps1')
# 平台层：与 bash 版的 platform/ 对应，三个平台的平台层都在 platform/ 下
# shellcheck source=/dev/null
. (Join-Path $script:NSW_ROOT 'platform/windows.ps1')
# shellcheck source=/dev/null
. (Join-Path $script:NSW_LIB 'detect.ps1')
# shellcheck source=/dev/null
. (Join-Path $script:NSW_LIB 'route.ps1')
# shellcheck source=/dev/null
. (Join-Path $script:NSW_LIB 'core.ps1')
# shellcheck source=/dev/null
. (Join-Path $script:NSW_LIB 'adapters/git.ps1')
# shellcheck source=/dev/null
. (Join-Path $script:NSW_LIB 'adapters/npm.ps1')
# shellcheck source=/dev/null
. (Join-Path $script:NSW_LIB 'adapters/pip.ps1')
# shellcheck source=/dev/null
. (Join-Path $script:NSW_LIB 'bench.ps1')
# shellcheck source=/dev/null
. (Join-Path $script:NSW_LIB 'doctor.ps1')

function Write-NswUsage {
    # 走信息流，避免污染 Invoke-NswMain 的返回值（退出码）
    $usage = @'
nsw —— 让 git / npm / pip 走对通道

用法:
  nsw status                  全景：系统代理 + 各工具当前通道
  nsw use <通道> [镜像] [工具]  切换通道：default | auto | proxy | mirror | off
  nsw clone <url> [参数]       一次性自动选路：实测后取最快的一条（不看配置）
  nsw bench [github|npm|pypi]  实测各候选路线此刻的速度并排序
  nsw doctor                  检查配置冲突与残留
  nsw test <工具>              用真实请求验证 git | npm | pip 是否生效

示例:
  nsw use default             按出厂策略下发（每个工具当场测速择优）
  nsw use auto                全部自动：实测后取当下最快的（直连 / 镜像）
  nsw use mirror              强制镜像（也按实测挑最快的那条）
  nsw use mirror gh-proxy.com 指定镜像
  nsw use off npm             只把 npm 切回直连

通道说明:
  default 每个工具各自的出厂策略（推荐日常使用）
  auto    下发时当场测速：在「直连 / 各镜像」里挑当下最快的一条
  proxy   强制代理；探测不到代理时不设置任何代理（避免 Failed to connect）
  mirror  强制镜像（不指定镜像名时实测挑最快的那个）
  off     直连，清空全部代理与镜像配置
'@
    Write-Host $usage
}

function Invoke-NswMain {
    param([Parameter(ValueFromRemainingArguments = $true)][string[]]$Rest)

    $cmd = if ($Rest) { $Rest[0] } else { '' }

    # 用 if/elseif 而不是 switch：PowerShell 的 switch 不会自动 break，
    # 多个分支会依次执行，导致后面的分支覆盖前面的退出码。
    if ($cmd -eq 'status') {
        return (Invoke-NswStatus)
    }
    if ($cmd -eq 'use') {
        if ($Rest.Count -gt 1) {
            return (Invoke-NswUse -Rest $Rest[1..($Rest.Count - 1)])
        }
        return (Invoke-NswUse)
    }
    if ($cmd -eq 'clone') {
        if ($Rest.Count -gt 1) {
            return (Invoke-NswClone -Rest $Rest[1..($Rest.Count - 1)])
        }
        return (Invoke-NswClone)
    }
    if ($cmd -eq 'bench') {
        if ($Rest.Count -gt 1) {
            return (Invoke-NswBench -Family $Rest[1])
        }
        return (Invoke-NswBench)
    }
    if ($cmd -eq 'doctor') {
        return (Invoke-NswDoctor)
    }
    if ($cmd -eq 'test') {
        if ($Rest.Count -gt 1) {
            return (Invoke-NswTest -Rest $Rest[1..($Rest.Count - 1)])
        }
        return (Invoke-NswTest)
    }
    if ($cmd -in @('version', '--version', '-v')) {
        Write-Host "nsw $($script:NSW_VERSION)"
        return 0
    }
    if ($cmd -in @('help', '--help', '-h', '')) {
        Write-NswUsage
        return 0
    }
    Write-NswErr "未知命令: $cmd"
    Write-NswUsage
    return 2
}

$code = Invoke-NswMain -Rest $args
exit $code
