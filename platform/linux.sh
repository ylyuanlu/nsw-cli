#!/usr/bin/env bash
# 平台层（Linux）：系统代理发现。
# 平台差异只允许出现在这一层，核心逻辑不感知具体系统。
#
# 三个平台的平台层都在 platform/ 下，各自对应一个系统：
#   darwin.sh   macOS  scutil --proxy → ProxyAutoConfigEnable / ProxyAutoConfigURLString / HTTPSEnable...
#   linux.sh    Linux  代理环境变量 → GNOME gsettings → KDE kioslaverc
#   windows.ps1 Windows 注册表 HKCU\...\Internet Settings → ProxyEnable / ProxyServer / AutoConfigURL
#
# Linux 没有 macOS 那样唯一的"系统代理"入口——同一台机器上可能同时存在
# 多个来源（桌面环境的系统代理开关、shell 里 export 的环境变量、KDE 配置）。
# 所以这里收集多个候选端点，**优先返回端口正在监听的那个**：
# 残留的失效环境变量不该盖掉一个活着的系统代理（macOS 只有单一来源，
# 没有这个问题）。
#
# 归一化输出与 bash 版一致：<mode> <host:port> <pac_url>
#   mode: none | pac | http | https

# ── 平台名 ─────────────────────────────────────────────────
nsw_platform_name() {
  local pretty=''
  if [ -r /etc/os-release ]; then
    pretty=$(awk -F= '$1 == "PRETTY_NAME" {
                   v = $2; gsub(/^"|"$/, "", v); print v; exit
                 }' /etc/os-release 2>/dev/null)
  fi
  [ -n "$pretty" ] || pretty='Linux'
  printf '%s (%s)\n' "$pretty" "$(uname -m)"
}

# ── 候选端点收集 ───────────────────────────────────────────
# 每个来源产出一行 "<mode> <host:port> <pac_url>"，按可靠性从高到低排列。

# 1) 代理环境变量
#    只认 http/https：SOCKS 端点不能直接当 http.proxy 用
#    （nsw 写进各工具配置的是 HTTP 代理，写 SOCKS 会连不通）。
nsw__linux_env_candidates() {
  local v
  for v in "${https_proxy:-}" "${HTTPS_PROXY:-}" \
           "${http_proxy:-}" "${HTTP_PROXY:-}" \
           "${all_proxy:-}" "${ALL_PROXY:-}"; do
    [ -n "$v" ] || continue
    case "$v" in
      http://*|https://*) ;;
      *) continue ;;
    esac
    v=${v#*://}
    v=${v##*@}          # 去掉 user:pass@
    v=${v%%/*}          # 去掉 path
    case "$v" in
      *:*) printf 'http %s -\n' "$v" ;;
    esac
  done
}

# 2) GNOME gsettings
#    mode: none | manual | auto
#    manual 时 host/port 在子 schema 里（org.gnome.system.proxy.https host）；
#    另有 org.gnome.system.proxy.https 这个 (host, port) 元组形式，两种都试。
nsw__linux_gs_get() {
  local schema=$1 key=$2
  command -v gsettings >/dev/null 2>&1 || return 1
  gsettings get "$schema" "$key" 2>/dev/null | tr -d "'\"" | tr -d '\r'
}

nsw__linux_gs_pair() {
  local proto=$1 host port
  host=$(nsw__linux_gs_get "org.gnome.system.proxy.$proto" host)
  port=$(nsw__linux_gs_get "org.gnome.system.proxy.$proto" port)
  if [ -n "$host" ] && [ -n "$port" ]; then
    printf '%s %s\n' "$host" "$port"
    return 0
  fi
  # 元组形式：('127.0.0.1', 7890)
  local tuple
  tuple=$(nsw__linux_gs_get org.gnome.system.proxy "$proto")
  tuple=${tuple#\(}
  tuple=${tuple%\)}
  tuple=${tuple//\'/}
  host=${tuple%%,*}
  port=${tuple##*,}
  port=${port// /}
  if [ -n "$host" ] && [ -n "$port" ]; then
    printf '%s %s\n' "$host" "$port"
    return 0
  fi
  return 1
}

nsw__linux_gsettings_candidates() {
  local mode pair host port url
  mode=$(nsw__linux_gs_get org.gnome.system.proxy mode)
  case "$mode" in
    manual)
      # https 优先、http 次之（与 darwin.sh 同一优先级）
      for proto in https http; do
        if pair=$(nsw__linux_gs_pair "$proto"); then
          host=${pair%% *}
          port=${pair##* }
          case "$port" in
            ''|*[!0-9]*) continue ;;
          esac
          [ -n "$host" ] || continue
          printf '%s %s:%s -\n' "$proto" "$host" "$port"
        fi
      done
      ;;
    auto)
      # PAC：与 macOS 同构——PAC URL 的 host:port 就是代理监听端口
      url=$(nsw__linux_gs_get org.gnome.system.proxy autoconfig-url)
      case "$url" in
        http://*|https://*) printf 'pac - %s\n' "$url" ;;
      esac
      ;;
  esac
}

# 3) KDE kioslaverc
nsw__linux_kde_candidates() {
  command -v kreadconfig5 >/dev/null 2>&1 || return 1
  local file="$HOME/.config/kioslaverc" v
  [ -f "$file" ] || return 1
  for key in httpsProxy httpProxy; do
    v=$(kreadconfig5 --file "$file" --group 'Proxy Settings' --key "$key" 2>/dev/null)
    case "$v" in
      http://*|https://*) ;;
      *) continue ;;
    esac
    v=${v#*://}
    v=${v##*@}
    v=${v%%/*}
    case "$v" in
      *:*) printf 'http %s -\n' "$v" ;;
    esac
  done
}

# ── 汇总 ───────────────────────────────────────────────────
# 候选按可靠性排序，逐个检查端口是否在监听：
# 活着就用它；全都不活，返回第一个（让 status 能报出"proxy! 端口无响应"，
# 而不是谎称"未开启代理"）。
nsw_platform_proxy() {
  local cand mode addr pac hp
  local fallback=''

  while IFS= read -r cand; do
    [ -n "$cand" ] || continue
    # shellcheck disable=SC2086
    set -- $cand
    mode=${1:-none}
    addr=${2:--}
    pac=${3:--}

    case "$mode" in
      pac)
        [ "$pac" != "-" ] || continue
        hp=$(nsw_hostport_from_url "$pac") || continue
        ;;
      http|https)
        [ "$addr" != "-" ] || continue
        hp=$addr
        ;;
      *) continue ;;
    esac

    if nsw_probe_host_port "$hp"; then
      printf '%s\n' "$cand"
      return 0
    fi
    [ -n "$fallback" ] || fallback="$cand"
  done <<EOF
$(
  nsw__linux_env_candidates 2>/dev/null
  nsw__linux_gsettings_candidates 2>/dev/null
  nsw__linux_kde_candidates 2>/dev/null
)
EOF

  if [ -n "$fallback" ]; then
    printf '%s\n' "$fallback"
    return 0
  fi
  printf 'none - -\n'
}
