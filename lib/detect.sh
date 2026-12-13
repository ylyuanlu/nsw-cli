#!/usr/bin/env bash
# 探测层：系统代理端点发现 + 端口存活探测 + HTTP 可用性探测。
# I4：代理端口只在运行时探测，永不硬编码。

# 从 URL 中取出 host:port
nsw_hostport_from_url() {
  local hp
  hp=$(printf '%s' "$1" | sed -E 's#^[a-zA-Z]+://##' | cut -d'/' -f1)
  # 允许 IP 或主机名（Linux 上 proxy.local:7890 这样的写法很常见）
  printf '%s' "$hp" | grep -Eq '^[A-Za-z0-9]([A-Za-z0-9._-]*[A-Za-z0-9])?:[0-9]+$' || return 1
  printf '%s\n' "$hp"
}

# 当前系统代理端点（host:port），无代理返回 1
nsw_proxy_endpoint() {
  local out mode addr pac
  out=$(nsw_platform_proxy 2>/dev/null) || return 1
  set -f
  # shellcheck disable=SC2086
  set -- $out
  set +f
  mode=${1:-none}
  addr=${2:--}
  pac=${3:--}
  case $mode in
    pac)
      [ "$pac" != "-" ] || return 1
      nsw_hostport_from_url "$pac" ;;
    http|https)
      [ "$addr" != "-" ] || return 1
      printf '%s\n' "$addr" ;;
    *) return 1 ;;
  esac
}

# 端口是否在监听
# nc 优先（macOS 自带、Linux 常装 netcat）；没有 nc 时退回 bash 内建的 /dev/tcp，
# 避免"必须先装 netcat 才能用 nsw"——Linux 最小安装常常不带 nc。
nsw_probe_host_port() {
  local hp=$1 host port
  host=${hp%%:*}
  port=${hp##*:}
  [ -n "$host" ] && [ -n "$port" ] || return 1

  if command -v nc >/dev/null 2>&1; then
    nc -z -w 1 "$host" "$port" >/dev/null 2>&1
    return $?
  fi
  if command -v ncat >/dev/null 2>&1; then
    ncat -z -w 1 "$host" "$port" >/dev/null 2>&1
    return $?
  fi
  nsw__probe_tcp "$host" "$port"
}

# 纯 bash 的 TCP 连接探测（无 nc / ncat 时的兜底）
nsw__probe_tcp() {
  local host=$1 port=$2
  # timeout 给整个连接限时；参数用 "$1" "$2" 传递，不拼进命令串。
  # 单引号是故意的：$1/$2 由内层 bash 展开，外层不展开，避免把 host/port
  # 变成可注入的代码。
  if command -v timeout >/dev/null 2>&1; then
    # shellcheck disable=SC2016
    timeout 2 bash -c 'exec 3<>"/dev/tcp/$1/$2"' _ "$host" "$port" >/dev/null 2>&1
    return $?
  fi
  # 没有 timeout：后台连接，最多等 1 秒（本地代理秒拒，不会真的卡住）
  ( exec 3<>"/dev/tcp/$1/$2" ) >/dev/null 2>&1 &
  local pid=$! i=0
  while kill -0 "$pid" 2>/dev/null; do
    i=$((i + 1))
    if [ "$i" -ge 10 ]; then
      kill "$pid" 2>/dev/null
      return 1
    fi
    sleep 0.1
  done
  wait "$pid" 2>/dev/null
}

# I5 的前置判断：端口活着才算「代理可用」
nsw_proxy_alive() {
  local hp
  hp=$(nsw_proxy_endpoint 2>/dev/null) || return 1
  [ -n "$hp" ] || return 1
  nsw_probe_host_port "$hp"
}

nsw_proxy_http_url() {
  local hp
  hp=$(nsw_proxy_endpoint) || return 1
  [ -n "$hp" ] || return 1
  printf 'http://%s\n' "$hp"
}

# HTTP 探测: nsw_http_probe <url> [proxy_url]
# 输出 "<http_code> <首字节耗时>"。用首字节而非总耗时：镜像 relay 到 GitHub 的
# 长尾可能十几秒，但那不说明通道不可用。
nsw_http_probe() {
  local url=$1 proxy=${2:-} timeout out
  timeout=$(nsw_config_proxy probe_timeout)
  [ -n "$timeout" ] || timeout=10
  if [ -n "$proxy" ]; then
    out=$(curl -s -o /dev/null -x "$proxy" --max-time "$timeout" \
      -w '%{http_code} %{time_starttransfer}' "$url" 2>/dev/null)
  else
    out=$(curl -s -o /dev/null --max-time "$timeout" \
      -w '%{http_code} %{time_starttransfer}' "$url" 2>/dev/null)
  fi
  [ -n "$out" ] || out="000 0.000"
  printf '%s\n' "$out"
}

