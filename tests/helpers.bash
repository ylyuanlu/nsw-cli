#!/usr/bin/env bash
# bats 公共夹具：每个用例独立临时 HOME，并 mock scutil / nc。
# 真实 git / npm / pip 仍在临时 HOME 内读写，验证的是真实行为而非 mock 行为。

setup() {
  export NSW_TEST_ROOT="$BATS_TEST_DIRNAME/.."
  export NSW_REAL_HOME="$HOME"

  export HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$HOME"
  export GIT_CONFIG_GLOBAL="$HOME/.gitconfig"
  export GIT_CONFIG_SYSTEM=/dev/null

  export MOCKBIN="$BATS_TEST_TMPDIR/mockbin"
  mkdir -p "$MOCKBIN"

  cat > "$MOCKBIN/scutil" <<'MOCK'
#!/bin/sh
[ "${1:-}" = "--proxy" ] || exit 1
[ -n "${NSW_MOCK_SCUTIL:-}" ] && cat "$NSW_MOCK_SCUTIL"
exit 0
MOCK

  cat > "$MOCKBIN/nc" <<'MOCK'
#!/bin/sh
[ "${NSW_MOCK_NC_ALIVE:-0}" = "1" ]
MOCK

  chmod +x "$MOCKBIN/scutil" "$MOCKBIN/nc"
  export PATH="$MOCKBIN:$PATH"

  unset NSW_MOCK_SCUTIL
  unset NSW_MOCK_NC_ALIVE
}

teardown() {
  export HOME="$NSW_REAL_HOME"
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

# 代理在监听
proxy_up() {
  export NSW_MOCK_SCUTIL
  NSW_MOCK_SCUTIL="$(pac_fixture "$1")"
  export NSW_MOCK_NC_ALIVE=1
}

# PAC 存在但端口没有人监听（典型场景：代理客户端已退出）
proxy_down() {
  export NSW_MOCK_SCUTIL
  NSW_MOCK_SCUTIL="$(pac_fixture "$1")"
  export NSW_MOCK_NC_ALIVE=0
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
