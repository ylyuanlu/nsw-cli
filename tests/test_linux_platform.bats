#!/usr/bin/env bats
# Linux 平台层专有用例：代理发现的多来源与择优、端口探测的 nc 缺失回退。
# 这些行为 macOS 没有（macOS 只有 scutil 一个来源，且系统自带 nc），
# 所以单独成文件，用例内部按平台跳过。

load helpers

# 载入 Linux 平台层与探测层，直接测函数（不经过 bin/nsw 的平台分发）
load_linux_platform() {
  . "$NSW_TEST_ROOT/lib/ui.sh"
  . "$NSW_TEST_ROOT/lib/detect.sh"
  . "$NSW_TEST_ROOT/platform/linux.sh"
}

@test "proxy environment variable is discovered" {
  # 环境变量声明的代理能被发现
  [ "$(nsw_test_platform)" = "linux" ] || skip "仅 Linux 平台"
  load_linux_platform
  export https_proxy="http://127.0.0.1:10809"
  export NSW_MOCK_NC_ALIVE=1
  export NSW_MOCK_NC_PORT=10809

  run nsw_platform_proxy
  [ "$status" -eq 0 ]
  [ "$output" = "http 127.0.0.1:10809 -" ]
}

@test "gnome gsettings system proxy is discovered" {
  # GNOME 系统代理开关（gsettings）能被发现
  [ "$(nsw_test_platform)" = "linux" ] || skip "仅 Linux 平台"
  load_linux_platform
  unset https_proxy
  export NSW_MOCK_GSETTINGS_MODE=manual
  export NSW_MOCK_GSETTINGS_HOST=127.0.0.1
  export NSW_MOCK_GSETTINGS_PORT=7890
  export NSW_MOCK_NC_ALIVE=1
  export NSW_MOCK_NC_PORT=7890

  run nsw_platform_proxy
  [ "$status" -eq 0 ]
  [ "$output" = "https 127.0.0.1:7890 -" ]
}

@test "kde kioslaverc proxy is discovered" {
  # KDE 的 kioslaverc 也能被识别
  [ "$(nsw_test_platform)" = "linux" ] || skip "仅 Linux 平台"
  load_linux_platform
  unset https_proxy
  mkdir -p "$HOME/.config"
  printf '[Proxy Settings]\nhttpsProxy=http://127.0.0.1:7891\n' > "$HOME/.config/kioslaverc"
  export NSW_MOCK_KDE_PROXY="http://127.0.0.1:7891"
  export NSW_MOCK_NC_ALIVE=1
  export NSW_MOCK_NC_PORT=7891

  run nsw_platform_proxy
  [ "$status" -eq 0 ]
  [ "$output" = "http 127.0.0.1:7891 -" ]
}

@test "a dead env proxy does not shadow a live system proxy" {
  # 失效的环境变量不该盖掉活着的系统代理（Linux 才有"多个来源并存"的问题）
  [ "$(nsw_test_platform)" = "linux" ] || skip "仅 Linux 平台"
  load_linux_platform
  export https_proxy="http://127.0.0.1:10809"   # 端口已死
  export NSW_MOCK_GSETTINGS_MODE=manual
  export NSW_MOCK_GSETTINGS_HOST=127.0.0.1
  export NSW_MOCK_GSETTINGS_PORT=7890           # 端口活着
  export NSW_MOCK_NC_ALIVE=1
  export NSW_MOCK_NC_PORT=7890

  run nsw_platform_proxy
  [ "$status" -eq 0 ]
  [ "$output" = "https 127.0.0.1:7890 -" ]
}

@test "no proxy anywhere reports none" {
  # 三个来源都没有时报告未开启
  [ "$(nsw_test_platform)" = "linux" ] || skip "仅 Linux 平台"
  load_linux_platform
  unset https_proxy
  export NSW_MOCK_GSETTINGS_MODE=none
  export NSW_MOCK_NC_ALIVE=0

  run nsw_platform_proxy
  [ "$status" -eq 0 ]
  [ "$output" = "none - -" ]
}

@test "all proxies dead still reports an endpoint so status can flag it" {
  # 所有候选端口都不活时仍要报出端点，status 才能标注 proxy! 而不是谎称未开启
  [ "$(nsw_test_platform)" = "linux" ] || skip "仅 Linux 平台"
  load_linux_platform
  export https_proxy="http://127.0.0.1:10809"
  export NSW_MOCK_NC_ALIVE=0

  run nsw_platform_proxy
  [ "$status" -eq 0 ]
  [ "$output" = "http 127.0.0.1:10809 -" ]
}

@test "port probe falls back to bash tcp when nc is missing" {
  # 没有 nc 时用 bash 内建 /dev/tcp 探测端口（Linux 最小安装常常没有 netcat）
  [ "$(nsw_test_platform)" = "linux" ] || skip "仅 Linux 平台"

  # 造一个最小 PATH 沙箱：只放探测要用的工具，不放 nc / ncat，
  # 这样 nsw_probe_host_port 只能走 /dev/tcp 分支。
  local sandbox="$BATS_TEST_TMPDIR/sandbox"
  mkdir -p "$sandbox"
  local tool src
  for tool in bash timeout sleep kill; do
    src=$(command -v "$tool" 2>/dev/null) || continue
    ln -sf "$src" "$sandbox/$tool"
  done
  [ -x "$sandbox/bash" ] || skip "环境里找不到 bash"

  # 起一个真实的监听端口
  local port=18123
  python3 -c "
import socket, time
s = socket.socket()
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(('127.0.0.1', $port)); s.listen(5)
time.sleep(15)
" &
  local server=$!
  sleep 1

  # 沙箱里没有 nc：端口活着 → 探测成功
  run env PATH="$sandbox" HOME="$HOME" \
      bash -c ". '$NSW_TEST_ROOT/lib/detect.sh'; nsw_probe_host_port 127.0.0.1:$port"
  [ "$status" -eq 0 ]

  # 沙箱里没有 nc：没人监听 → 探测失败
  run env PATH="$sandbox" HOME="$HOME" \
      bash -c ". '$NSW_TEST_ROOT/lib/detect.sh'; nsw_probe_host_port 127.0.0.1:18124"
  [ "$status" -ne 0 ]

  kill $server 2>/dev/null || true
}

@test "hostport parsing accepts hostnames not only ips" {
  # 主机名形式的端点要能解析（Linux 上 proxy.local:7890 很常见）
  [ "$(nsw_test_platform)" = "linux" ] || skip "仅 Linux 平台"
  load_linux_platform

  run nsw_hostport_from_url "http://proxy.local:7890/path"
  [ "$status" -eq 0 ]
  [ "$output" = "proxy.local:7890" ]

  run nsw_hostport_from_url "http://127.0.0.1:7890"
  [ "$status" -eq 0 ]
  [ "$output" = "127.0.0.1:7890" ]
}
