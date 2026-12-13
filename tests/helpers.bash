#!/usr/bin/env bash
# bats 公共夹具：每个用例独立临时 HOME，并 mock 各平台的代理来源。
# 真实 git / npm / pip 仍在临时 HOME 内读写，验证的是真实行为而非 mock 行为。
#
# 代理来源按平台分流（与 platform/ 目录一一对应）：
#   Darwin → scutil --proxy
#   Linux  → 环境变量 / gsettings / kioslaverc
# 用例通过 proxy_up / proxy_down 声明"代理在不在"，不直接关心平台细节。
#
# 配置目录：XDG_CONFIG_HOME 固定指向测试 HOME 下的 .config，
# 让断言路径 $HOME/.config/nsw 与 nsw 的实际写入位置一致（详见 setup 里的说明）。

setup() {
  export NSW_TEST_ROOT="$BATS_TEST_DIRNAME/.."
  export NSW_REAL_HOME="$HOME"
  # 记下原值，teardown 时还原：XDG_CONFIG_HOME 可能是 runner 预设的
  export NSW_REAL_XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-}"

  export HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$HOME"
  export GIT_CONFIG_GLOBAL="$HOME/.gitconfig"
  export GIT_CONFIG_SYSTEM=/dev/null

  # XDG 配置目录必须指向测试 HOME 下的 .config。
  #
  # 原因：nsw 遵循 XDG 规范，配置写到 ${XDG_CONFIG_HOME:-$HOME/.config}/nsw。
  # GitHub Actions 的 Ubuntu runner 预设了 XDG_CONFIG_HOME（指向 runner 自己的
  # 目录），不覆盖它的话，用例断言的 $HOME/.config/nsw 与安装器的实际写入
  # 位置不是同一个目录——用例会因"文件不存在"而失败，且与被测代码无关。
  # Windows 侧夹具做的是同一件事（见 tests/windows/helpers.ps1）。
  export XDG_CONFIG_HOME="$HOME/.config"
  mkdir -p "$XDG_CONFIG_HOME"

  # npm 的 user 级配置文件显式指向测试 HOME。
  #
  # npm 的 user 配置目录由「用户主目录」决定，不一定等于 $HOME：
  # 在 WSL 里跑时，npm 可能是 Windows 侧的 npm.exe，它认的是 Windows 的
  # USERPROFILE —— 于是 `npm config set` 会写进用户真实的 ~/.npmrc。
  # 显式指定后，写与读都落在测试目录里。
  export npm_config_userconfig="$HOME/.npmrc"

  export MOCKBIN="$BATS_TEST_TMPDIR/mockbin"
  mkdir -p "$MOCKBIN"

  # mock nc：按端口判定存活。真实 nc 是逐端口参数传入的，
  # 这里只比对最后一个参数（端口），host 交给调用方保证。
  cat > "$MOCKBIN/nc" <<'MOCK'
#!/bin/sh
for a in "$@"; do last=$a; done
[ "${NSW_MOCK_NC_ALIVE:-0}" = "1" ] || exit 1
[ -n "${NSW_MOCK_NC_PORT:-}" ] || exit 0
[ "$last" = "$NSW_MOCK_NC_PORT" ]
MOCK
  chmod +x "$MOCKBIN/nc"

  # mock scutil（Darwin）
  cat > "$MOCKBIN/scutil" <<'MOCK'
#!/bin/sh
[ "${1:-}" = "--proxy" ] || exit 1
[ -n "${NSW_MOCK_SCUTIL:-}" ] && cat "$NSW_MOCK_SCUTIL"
exit 0
MOCK
  chmod +x "$MOCKBIN/scutil"

  # mock gsettings（Linux / GNOME）
  # 支持两种 schema 形态：子 schema 的 host/port，与父 schema 的 (host, port) 元组
  cat > "$MOCKBIN/gsettings" <<'MOCK'
#!/bin/sh
[ "${1:-}" = "get" ] || exit 1
key=${3:-}
mode=${NSW_MOCK_GSETTINGS_MODE:-none}
case $key in
  mode)
    echo "'$mode'" ;;
  autoconfig-url)
    echo "'${NSW_MOCK_GSETTINGS_PAC:-}'" ;;
  host)
    [ "$mode" = "manual" ] || { echo "''"; exit 0; }
    echo "'${NSW_MOCK_GSETTINGS_HOST:-127.0.0.1}'" ;;
  port)
    [ "$mode" = "manual" ] || { echo "0"; exit 0; }
    echo "${NSW_MOCK_GSETTINGS_PORT:-0}" ;;
  http|https)
    [ "$mode" = "manual" ] || { echo "''"; exit 0; }
    echo "('${NSW_MOCK_GSETTINGS_HOST:-127.0.0.1}', ${NSW_MOCK_GSETTINGS_PORT:-0})" ;;
  *)
    echo "''" ;;
esac
MOCK
  chmod +x "$MOCKBIN/gsettings"

  # mock kreadconfig5（Linux / KDE）
  cat > "$MOCKBIN/kreadconfig5" <<'MOCK'
#!/bin/sh
for a in "$@"; do last=$a; done
[ "${last:-}" = "httpsProxy" ] || [ "${last:-}" = "httpProxy" ] || exit 1
[ -n "${NSW_MOCK_KDE_PROXY:-}" ] || exit 1
printf '%s' "$NSW_MOCK_KDE_PROXY"
MOCK
  chmod +x "$MOCKBIN/kreadconfig5"

  export PATH="$MOCKBIN:$PATH"

  unset NSW_MOCK_SCUTIL
  unset NSW_MOCK_NC_ALIVE
  unset NSW_MOCK_NC_PORT
  unset NSW_MOCK_GSETTINGS
  unset NSW_MOCK_GSETTINGS_MODE
  unset NSW_MOCK_GSETTINGS_HOST
  unset NSW_MOCK_GSETTINGS_PORT
  unset NSW_MOCK_GSETTINGS_PAC
  unset NSW_MOCK_KDE_PROXY
  # 代理环境变量必须清干净：真实机器上可能本来就设了 http_proxy
  unset http_proxy https_proxy all_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY
}

teardown() {
  export HOME="$NSW_REAL_HOME"
  if [ -n "$NSW_REAL_XDG_CONFIG_HOME" ]; then
    export XDG_CONFIG_HOME="$NSW_REAL_XDG_CONFIG_HOME"
  else
    unset XDG_CONFIG_HOME
  fi
}

# 当前测试跑在哪个平台（Darwin / Linux）
nsw_test_platform() {
  case "$(uname -s)" in
    Darwin) printf 'darwin' ;;
    Linux)  printf 'linux' ;;
    *)      printf 'other' ;;
  esac
}

# 生成一份 scutil --proxy 的输出（PAC 模式，端口可变 —— 对应 I4）
pac_fixture() {
  local file="$BATS_TEST_TMPDIR/pac.$1"
  cat > "$file" <<EOF
<dictionary> {
  ExceptionsList : <array> {
    0 : *.local
    1 : 169.254/16
  }
  FTPPassive : 1
  ProxyAutoConfigEnable : 1
  ProxyAutoConfigURLString : http://127.0.0.1:$1/myss.pac
  ProxyAutoDiscoveryEnable : 0
  SOCKSEnable : 0
}
EOF
  printf '%s\n' "$file"
}

# 代理在监听（端口 $1 活着）
proxy_up() {
  case "$(nsw_test_platform)" in
    darwin)
      export NSW_MOCK_SCUTIL="$(pac_fixture "$1")"
      export NSW_MOCK_NC_ALIVE=1
      export NSW_MOCK_NC_PORT="$1"
      ;;
    linux)
      # Linux 上用环境变量声明系统代理（最常见的形态）
      export https_proxy="http://127.0.0.1:$1"
      export NSW_MOCK_NC_ALIVE=1
      export NSW_MOCK_NC_PORT="$1"
      ;;
  esac
}

# 代理存在但端口没有人监听（典型场景：代理客户端已退出）
proxy_down() {
  case "$(nsw_test_platform)" in
    darwin)
      export NSW_MOCK_SCUTIL="$(pac_fixture "$1")"
      export NSW_MOCK_NC_ALIVE=0
      unset NSW_MOCK_NC_PORT
      ;;
    linux)
      export https_proxy="http://127.0.0.1:$1"
      export NSW_MOCK_NC_ALIVE=0
      unset NSW_MOCK_NC_PORT
      ;;
  esac
}

nsw_bin() { printf '%s/bin/nsw\n' "$NSW_TEST_ROOT"; }
nsw_run() { run "$(nsw_bin)" "$@"; }

# mock curl：让 bench / test 的探测结果可控，避免依赖真实网络
# 参数形如 "200 0.120000"（http_code + 首字节耗时）
curl_mock() {
  local result=$1
  cat > "$MOCKBIN/curl" <<EOF
#!/bin/sh
printf '%s' '$result'
EOF
  chmod +x "$MOCKBIN/curl"
}

# mock curl 的测速接口（nsw_route_measure 用）
#
# 参数：<URL 通配>|<http_code>|<字节数>|<耗时秒>|<退出码> ...
#   第一段是 **完整通配模式**（用 case 的模式匹配，不是子串）：
#   URL 匹配上则返回该条结果；没匹配上返回 000（不可达）。
#   耗时越小 → 速度越快（速度 = 字节 / 耗时）。
#
#   第一段写成 "proxy" 特殊值 → 只匹配「走代理」的请求（带 -x 参数）。
#   代理候选的 URL 与直连相同（只是多一个 -x），靠 URL 分不开。
#
# 例：
#   curl_speed_mock 'https://github.com/*|200|279132|1.0|0' \
#                   '*ghproxy.imciel.com/*|200|279132|3.0|0' \
#                   'proxy|200|279132|0.5|0'
#   → 走代理 0.5 秒最快，直连 1 秒，imciel 3 秒
#
# 为什么用完整通配模式而不是子串：镜像的 URL 里也含 "github.com"
# （形如 https://ghproxy.net/https://github.com/...），
# 子串匹配分不清直连与镜像。
#
# mock 会按请求里的 -w 格式串区分两种输出：
#   含 size_download → "<code> <bytes> <secs>"（测速用）
#   否则              → "<code> <secs>"     （首字节探测用）
curl_speed_mock() {
  local spec rest code bytes secs rc
  {
    printf '#!/bin/sh\n'
    printf 'url=""\n'
    printf 'fmt=""\n'
    printf 'via_proxy=0\n'
    printf 'while [ $# -gt 0 ]; do\n'
    printf '  case "$1" in\n'
    printf '    -w) fmt="$2"; shift 2; continue ;;\n'
    printf '    -x) via_proxy=1; shift 2; continue ;;\n'
    printf '    -o|--max-time) shift 2; continue ;;\n'
    printf '    -s) shift; continue ;;\n'
    printf '    http*) url="$1"; shift; continue ;;\n'
    printf '  esac\n'
    printf '  shift\n'
    printf 'done\n'
    printf 'emit() {\n'
    printf '  case "$fmt" in\n'
    printf '    *size_download*) printf "%%s %%s %%s" "$1" "$2" "$3" ;;\n'
    printf '    *) printf "%%s %%s" "$1" "$3" ;;\n'
    printf '  esac\n'
    printf '}\n'
    printf 'if [ "$via_proxy" = "1" ]; then\n'
    printf '  case "$url" in\n'
    for spec in "$@"; do
      rest=${spec#*|}
      code=${rest%%|*}; rest=${rest#*|}
      bytes=${rest%%|*}; rest=${rest#*|}
      secs=${rest%%|*}; rc=${rest##*|}
      if [ "${spec%%|*}" = "proxy" ]; then
        printf '    *) emit "%s" "%s" "%s"; exit %s ;;\n' "$code" "$bytes" "$secs" "$rc"
      fi
    done
    printf '  esac\n'
    printf 'else\n'
    printf '  case "$url" in\n'
    for spec in "$@"; do
      rest=${spec#*|}
      code=${rest%%|*}; rest=${rest#*|}
      bytes=${rest%%|*}; rest=${rest#*|}
      secs=${rest%%|*}; rc=${rest##*|}
      if [ "${spec%%|*}" != "proxy" ]; then
        printf '    %s) emit "%s" "%s" "%s"; exit %s ;;\n' \
          "${spec%%|*}" "$code" "$bytes" "$secs" "$rc"
      fi
    done
    printf '  esac\n'
    printf 'fi\n'
    printf 'emit "000" "0" "10"\n'
    printf 'exit 28\n'
  } > "$MOCKBIN/curl"
  chmod +x "$MOCKBIN/curl"
}
