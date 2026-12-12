#!/usr/bin/env bash
# 核心层：通道状态机 · 切换不变量 · 输出格式
#
# 状态来源：
#   意图（想走什么通道） → ~/.config/nsw/config.ini 的 [tools]
#   实际（真的走什么）   → 各适配器的 detect 读真实配置
# 不维护额外的 state 文件，避免与真实配置漂移。

NSW_TOOLS="git npm pip"

nsw_channel_valid() {
  case $1 in
    auto|proxy|mirror|off|default) return 0 ;;
    *) return 1 ;;
  esac
}

nsw_tool_family() {
  case $1 in
    git) printf 'github\n' ;;
    npm) printf 'npm\n' ;;
    pip) printf 'pypi\n' ;;
    *)   printf '%s\n' "$1" ;;
  esac
}

# auto → 实际通道。I5：代理探测不到时不设置任何代理。
nsw_resolve_channel() {
  local fallback
  case $1 in
    auto)
      if nsw_proxy_alive; then
        printf 'proxy\n'
      else
        fallback=$(nsw_config_global fallback)
        [ -n "$fallback" ] || fallback=mirror
        printf '%s\n' "$fallback"
      fi
      ;;
    *) printf '%s\n' "$1" ;;
  esac
}

# 单个工具切换。I1：先全清、再写入。
# 结果写入全局变量 NSW_APPLIED_CHANNEL / NSW_APPLIED_MIRROR，供调用方展示。
nsw_apply_tool() {
  local tool=$1 want=$2 mirror=$3 ch fam url
  NSW_APPLIED_CHANNEL=""
  NSW_APPLIED_MIRROR=""

  ch=$(nsw_resolve_channel "$want")

  # I1：无论目标通道是什么，先清掉所有通道的残留
  "nsw_adapter_${tool}_clean" || true

  case $ch in
    proxy)
      if ! url=$(nsw_proxy_http_url) || ! nsw_proxy_alive; then
        # I5：探测不到就不写，保持直连
        NSW_APPLIED_CHANNEL="off"
        nsw_warn "$tool: 探测不到可用代理，未设置任何代理（改为直连）"
        return 0
      fi
      "nsw_adapter_${tool}_apply_proxy" "$url" || return 1
      NSW_APPLIED_CHANNEL="proxy"
      ;;
    mirror)
      fam=$(nsw_tool_family "$tool")
      [ -n "$mirror" ] || mirror=$(nsw_mirror_preferred "$fam")
      if [ -z "$mirror" ]; then
        NSW_APPLIED_CHANNEL="off"
        nsw_warn "$tool: 镜像清单为空，未做任何设置"
        return 0
      fi
      "nsw_adapter_${tool}_apply_mirror" "$mirror" || return 1
      NSW_APPLIED_CHANNEL="mirror"
      NSW_APPLIED_MIRROR="$mirror"
      ;;
    *)
      NSW_APPLIED_CHANNEL="off"
      ;;
  esac
  return 0
}

# 把 detect 的原始值转成展示用的两列：通道 / 生效方式
nsw_describe_channel() {
  local tool=$1 raw=$2
  case $raw in
    proxy)
      case $tool in
        git) printf 'proxy|http.proxy %s\n' "$(nsw_adapter_git_proxy_value)" ;;
        npm) printf 'proxy|npm config proxy\n' ;;
        pip) printf 'proxy|pip config global.proxy\n' ;;
        *)   printf 'proxy|proxy\n' ;;
      esac ;;
    mirror:*)
      printf 'mirror|%s\n' "${raw#mirror:}" ;;
    *)
      printf 'off|直连\n' ;;
  esac
}

nsw_cmd_status() {
  local out mode addr pac hp t intent raw ch desc detail alive broken=0

  nsw_banner "nsw $NSW_VERSION" "全景：系统代理 + 各工具当前通道"

  nsw_head "环境"
  nsw_kv "平台" "$(nsw_platform_name)" 10

  out=$(nsw_platform_proxy)
  # shellcheck disable=SC2086
  set -- $out
  mode=${1:-none}
  addr=${2:--}
  pac=${3:--}
  case $mode in
    pac)        nsw_kv "系统代理" "PAC $pac" 10 ;;
    http|https) nsw_kv "系统代理" "$mode $addr" 10 ;;
    *)          nsw_kv "系统代理" "未开启" 10 ;;
  esac

  if hp=$(nsw_proxy_endpoint) && nsw_probe_host_port "$hp"; then
    nsw_kv "代理状态" "${NSW_C_GREEN}运行中${NSW_C_RESET} $hp" 10
    alive=1
  else
    nsw_kv "代理状态" "${NSW_C_YELLOW}未运行${NSW_C_RESET}$([ -n "${hp:-}" ] && printf ' (%s 无响应)' "$hp")" 10
    alive=0
  fi

  nsw_head "工具"
  nsw_thead "工具" "当前通道" "生效方式" 8 14
  nsw_rule
  for t in $NSW_TOOLS; do
    intent=$(nsw_config_tool_or_default "$t")
    raw=$("nsw_adapter_${t}_detect" 2>/dev/null)
    desc=$(nsw_describe_channel "$t" "$raw")
    ch=${desc%%|*}
    detail=${desc#*|}
    case $ch in
      mirror)
        detail="镜像 $detail" ;;
      proxy)
        detail=${detail:-http.proxy}
        # 配置写着 proxy，但端口已经没有监听：此刻真正会发生的是连接失败，
        # 不能只报「proxy」让人以为还能用（I5 的另一面）
        if [ "$alive" != "1" ]; then
          ch="${NSW_C_YELLOW}proxy!${NSW_C_RESET}"
          detail="$detail 端口无响应，请求会直接失败"
          broken=1
        fi ;;
    esac
    # 意图为 auto 时，标出此刻 auto 会解析成哪个通道
    if [ "$intent" = "auto" ]; then
      intent="auto→$(nsw_resolve_channel auto)"
    fi
    nsw_row "$t" "$ch" "$detail [$intent]" 8 14
  done

  nsw_head "说明"
  nsw_note "系统代理只管浏览器：命令行工具不读 PAC，必须显式配置——这正是 nsw 的作用。"
  if [ "$broken" = "1" ]; then
    nsw_note "${NSW_C_YELLOW}配置仍指向已关闭的代理，git 等工具此刻会直接连不上。${NSW_C_RESET}"
    nsw_note "${NSW_C_YELLOW}执行 nsw use default 回到镜像通道，或 nsw use off 直连。${NSW_C_RESET}"
  elif [ "$alive" != "1" ]; then
    nsw_note "代理未运行；镜像通道不受影响，需要全速时再启动代理并执行 nsw use proxy。"
  fi
  printf '\n'
}

nsw_cmd_use() {
  local ch=${1:-} a mirror="" tools="" t want
  if [ -z "$ch" ]; then
    nsw_err "用法: nsw use <auto|proxy|mirror|off|default> [镜像名] [工具...]"
    return 2
  fi
  nsw_channel_valid "$ch" || {
    nsw_err "未知通道: ${ch}（可选 auto|proxy|mirror|off|default）"
    return 2
  }
  shift

  for a in "$@"; do
    case $a in
      git|npm|pip) tools="$tools $a" ;;
      *)           mirror=$a ;;
    esac
  done
  [ -n "$tools" ] || tools=$NSW_TOOLS

  if [ -n "$mirror" ]; then
    nsw_config_set_global_mirror "$mirror"
  fi

  nsw_banner "nsw $NSW_VERSION" "切换通道"
  for t in $tools; do
    # default：回到每个工具各自的出厂策略（git=auto / npm=off / pip=mirror）
    if [ "$ch" = "default" ]; then
      want=$(nsw_tool_default "$t")
    else
      want=$ch
    fi
    nsw_apply_tool "$t" "$want" "$mirror" || { nsw_err "$t: 切换失败"; return 1; }
    nsw_config_set_tool "$t" "$want"
    case $NSW_APPLIED_CHANNEL in
      proxy)  nsw_ok "$t → ${NSW_C_CYAN}proxy${NSW_C_RESET}（$(nsw_proxy_endpoint)）" ;;
      mirror) nsw_ok "$t → ${NSW_C_CYAN}mirror${NSW_C_RESET} ($NSW_APPLIED_MIRROR)" ;;
      *)      nsw_ok "$t → ${NSW_C_DIM}off${NSW_C_RESET}（直连）" ;;
    esac
    if [ "$t" = "npm" ] && [ "$NSW_APPLIED_CHANNEL" = "proxy" ]; then
      nsw_warn "npm 官方源直连 1.59MB/s，走代理实测仅 225KB/s —— 确认这是你要的"
    fi
  done
  printf '\n'
  return 0
}

nsw_cmd_clone() {
  local url=${1:-} hp base target
  if [ -z "$url" ]; then
    nsw_err "用法: nsw clone <仓库地址> [git clone 参数...]"
    return 2
  fi
  shift

  # 一次性自动选路，不受当前通道配置影响：代理活着就全速跑，否则走镜像
  if hp=$(nsw_proxy_endpoint 2>/dev/null) && [ -n "$hp" ] && nsw_probe_host_port "$hp"; then
    # 代理通道下 git@ 形式必须转成 HTTPS，否则会走 SSH 绕过代理（坑 1）
    case $url in
      git@github.com:*) url="https://github.com/${url#git@github.com:}" ;;
    esac
    nsw_note "通道  ${NSW_C_CYAN}代理${NSW_C_RESET}  http://$hp"
    git -c "http.proxy=http://$hp" \
        -c http.maxRequests=1 -c http.postBuffer=4294967296 \
        -c http.lowSpeedLimit=0 -c http.lowSpeedTime=999999 \
        clone "$url" "$@"
    return $?
  fi

  base=$(nsw_mirror_base github "$(nsw_mirror_preferred github)") || {
    nsw_err "探测不到代理，且镜像清单为空"
    return 1
  }
  case $url in
    https://github.com/*) target="${base}${url#https://github.com/}" ;;
    git@github.com:*)     target="${base}${url#git@github.com:}" ;;
    *)                    target=$url ;;
  esac
  nsw_note "通道  ${NSW_C_CYAN}镜像${NSW_C_RESET}  ${base}（代理未运行）"
  # 显式清空代理：gitconfig 里可能还留着上一轮写入的 http.proxy，
  # 不改就会被一个已关闭的代理带走（实测会报 Failed to connect）
  git -c http.proxy= -c https.proxy= \
      -c http.maxRequests=1 -c http.postBuffer=4294967296 \
      -c http.lowSpeedLimit=0 -c http.lowSpeedTime=999999 \
      clone "$target" "$@"
}

# nsw test <tool>：用真实请求验证「当前配置是否真的生效」
nsw_cmd_test() {
  local tool=${1:-} result code time ch
  case $tool in
    git|npm|pip) ;;
    *) nsw_err "用法: nsw test <git|npm|pip>"; return 2 ;;
  esac

  ch=$("nsw_adapter_${tool}_detect" 2>/dev/null)
  [ -n "$ch" ] || ch=off
  result=$("nsw_adapter_${tool}_verify" 2>/dev/null) || result="000 -"
  code=${result%% *}
  time=${result##* }

  case $code in
    200|301|302|303|307)
      nsw_ok "$tool [$ch] 通道可用（HTTP ${code}，${time}s）"
      return 0 ;;
    000)
      nsw_err "$tool [$ch] 无法连通（超时或 DNS 失败）"
      return 1 ;;
    *)
      nsw_err "$tool [$ch] 响应异常（HTTP ${code}）"
      return 1 ;;
  esac
}
