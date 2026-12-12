#!/usr/bin/env bash
# bats 公共夹具：每个用例独立临时 HOME，并 mock 各平台的代理来源。
# 真实 git / npm / pip 仍在临时 HOME 内读写，验证的是真实行为而非 mock 行为。
#
# 代理来源按平台分流（与 platform/ 目录一一对应）：
#   Darwin → scutil --proxy
#   Linux  → 环境变量 / gsettings / kioslaverc
# 用例通过 proxy_up / proxy_down 声明"代理在不在"，不直接关心平台细节。

setup() {
  export NSW_TEST_ROOT="$BATS_TEST_DIRNAME/.."
  export NSW_REAL_HOME="$HOME"

  export HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$HOME"
  export GIT_CONFIG_GLOBAL="$HOME/.gitconfig"
  export GIT_CONFIG_SYSTEM=/dev/null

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
