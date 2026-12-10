#!/usr/bin/env bash
# 探测层：系统代理端点发现 + 端口存活探测 + HTTP 可用性探测。
# I4：代理端口只在运行时探测，永不硬编码。

# 从 URL 中取出 host:port
nsw_hostport_from_url() {
  local hp
  hp=$(printf '%s' "$1" | sed -E 's#^[a-zA-Z]+://##' | cut -d'/' -f1)
  printf '%s' "$hp" | grep -Eq '^[0-9]{1,3}(\.[0-9]{1,3}){3}:[0-9]+$' || return 1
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
nsw_probe_host_port() {
  local hp=$1 host port
  host=${hp%%:*}
  port=${hp##*:}
  [ -n "$host" ] && [ -n "$port" ] || return 1
  nc -z -w 1 "$host" "$port" >/dev/null 2>&1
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
