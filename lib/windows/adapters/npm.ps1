# npm 适配器：npm config proxy + registry
# 关键事实（坑 12/13）：npm 完全忽略 HTTP_PROXY/https_proxy，必须写它自己的配置；
# 且官方源直连最快，配代理反而慢 7 倍，因此默认通道是 off。

Set-StrictMode -Version Latest

$script:NSW_NPM_DEFAULT_REGISTRY = 'https://registry.npmjs.org/'

# npm 的 stdout 必须吞掉：适配器函数只应返回查询结果
function Invoke-NswNpm {
    param([Parameter(ValueFromRemainingArguments = $true)][string[]]$NpmArgs)
    $out = & npm @NpmArgs 2>$null
    return ($out | Where-Object { $_ -ne $null -and $_ -ne '' })
}

function Clear-NswNpm {
    Invoke-NswNpm config delete proxy       | Out-Null
    Invoke-NswNpm config delete https-proxy | Out-Null
    Invoke-NswNpm config delete registry    | Out-Null
}

function Set-NswNpmProxy {
    param([Parameter(Mandatory = $true)][string]$Url)
    Invoke-NswNpm config delete registry | Out-Null
    Invoke-NswNpm config set proxy $Url       | Out-Null
    Invoke-NswNpm config set https-proxy $Url | Out-Null
}

function Set-NswNpmMirror {
    param([Parameter(Mandatory = $true)][string]$Name)

    $base = Get-NswMirrorBase -Family 'npm' -Name $Name
    if (-not $base) { return $false }

    Invoke-NswNpm config delete proxy       | Out-Null
    Invoke-NswNpm config delete https-proxy | Out-Null
    Invoke-NswNpm config set registry $base | Out-Null
    return $true
}

function Get-NswNpmChannel {
    $reg = Invoke-NswNpm config get registry
    $proxy = Invoke-NswNpm config get proxy

    if ($reg -and $reg -ne 'undefined' -and $reg -ne 'null') {
        $target = $reg.TrimEnd('/')
        $default = $script:NSW_NPM_DEFAULT_REGISTRY.TrimEnd('/')
        if ($target -ne $default) {
            foreach ($line in (Get-NswMirrorLines -Family 'npm')) {
                $fields = $line.Split('|')
                if ($fields[1].TrimEnd('/') -eq $target) {
                    return "mirror:$($fields[0])"
                }
            }
            return "mirror:$reg"
        }
    }

    if (-not $proxy -or $proxy -eq 'null' -or $proxy -eq 'undefined') { return 'off' }
    return 'proxy'
}

function Test-NswNpmVerify {
    $ch = Get-NswNpmChannel
    if ($ch -like 'mirror:*') {
        $name = $ch.Substring(7)
        $base = Get-NswMirrorBase -Family 'npm' -Name $name
        if (-not $base) { return '000 -' }
        $url = "${base}react"
    } else {
        $url = "${script:NSW_NPM_DEFAULT_REGISTRY}react"
    }

    $proxy = ''
    if ($ch -eq 'proxy') { $proxy = Invoke-NswNpm config get proxy }
    return (Invoke-NswProbe -Url $url -Proxy $proxy)
}
