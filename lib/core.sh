#!/usr/bin/env bash
# 核心层：通道状态机 · 切换不变量 · 输出格式
#
# 状态来源：
#   意图（想走什么通道） → ~/.config/nsw/config.ini 的 [tools]
#   实际（真的走什么）   → 各适配器的 detect 读真实配置
# 不维护额外的 state 文件，避免与真实配置漂移。
#
# ── 选路的基本原则 ──────────────────────────────────────────
# 常驻配置只放**与网络同生共死**的通道：直连与镜像。
# 代理是本地进程，退出后写死的 http.proxy 会让 git 直接失败（不回落），
# 所以它只出现在一次性操作（nsw clone）与显式的 nsw use proxy 里。
#
# 直连与镜像之间选哪个：**实测**，不按清单顺序。
# 清单里的优先级只是某一天的静态快照，同一台机器上两小时前后就能差 20 倍
# （详见 lib/route.sh 开头与 docs/pitfalls.md 坑 21）。

NSW_TOOLS="git npm pip"

# 实测选出的镜像名（auto / mirror 通道用；由 nsw_resolve_channel 写入）
NSW_ROUTE_MIRROR=""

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

# ── 选路 ────────────────────────────────────────────────────
# auto → 实际通道。第二个参数是工具名（auto 需要按家族实测）。
#
# 实测结果从 NSW_ROUTE_ROWS 里读（由 nsw_route_measure 预先填好）。
# 没测过（NSW_ROUTE_ROWS 为空）时退回直连：写死的镜像可能很慢，
# 而「什么都不写」至少保证工具保持原生行为。
#
# 候选包含代理（端口在监听时）：代理也是一条真实可走的路，
# 只是它是**本地进程**，退出后写死的 http.proxy 会让 git 直接失败。
# 所以 status 会标注 proxy!、doctor 会检查它 —— 但选路时它和其他候选
# 一样按实测速度参与比较，不因为「它是代理」就自动优先。
nsw_resolve_channel() {
  local want=$1 tool=${2:-} fam route kind rest name fallback
  NSW_ROUTE_MIRROR=""
    case $want in
    auto)
      if [ -n "$tool" ]; then
        fam=$(nsw_tool_family "$tool")
        route=$(nsw_route_pick "$fam") || route=''
        if [ -n "$route" ]; then
          kind=${route%%|*}; rest=${route#*|}
          name=${rest%%|*}
          case $kind in
            direct)
              # 选直连 = 什么都不写 = 工具保持原生行为（最稳）
              printf 'auto-direct\n'
              return 0 ;;
            mirror)
              NSW_ROUTE_MIRROR=$name
              printf 'mirror\n'
              return 0 ;;
            proxy)
              printf 'proxy\n'
              return 0 ;;
          esac
        fi
        # 没有任何候选通过实测
        fallback=$(nsw_config_global fallback)
        case $fallback in
          mirror) printf 'mirror\n' ;;
          *)      printf 'auto-direct\n' ;;
        esac
        return 0
      fi
      fallback=$(nsw_config_global fallback)
      case $fallback in
        mirror) printf 'mirror\n' ;;
        *)      printf 'auto-direct\n' ;;
      esac
      ;;
    *) printf '%s\n' "$want" ;;
  esac
}

# mirror 通道挑哪个镜像：实测最快的一个。
# 没测过或实测全灭 → 清单首选（并由调用方给出警告）。
nsw_pick_fastest_mirror() {
  local fam=$1 route name
  route=$(nsw_route_pick "$fam" mirror) || return 1
  name=${route#*|}
  printf '%s\n' "${name%%|*}"
}

# 单个工具切换。I1：先全清、再写入。
# 结果写入全局变量 NSW_APPLIED_CHANNEL / NSW_APPLIED_MIRROR，供调用方展示。
nsw_apply_tool() {
  local tool=$1 want=$2 mirror=$3 ch fam url route
  NSW_APPLIED_CHANNEL=""
  NSW_APPLIED_MIRROR=""

  ch=$(nsw_resolve_channel "$want" "$tool")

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
      if [ -z "$mirror" ]; then
        # 没指定镜像 → 实测挑当前最快的那个。
        # 不能按清单顺序选：镜像速度随时间与网络变化，
        # 实测（2026-12-13）清单第一顺位 ghproxy.net 只有 25KB/s，
        # 而 ghproxy.imciel.com 有 172KB/s —— 按顺序选就是选了个慢 7 倍的。
        mirror=$NSW_ROUTE_MIRROR
        if [ -z "$mirror" ]; then
          mirror=$(nsw_pick_fastest_mirror "$fam") || mirror=""
        fi
        if [ -z "$mirror" ]; then
          mirror=$(nsw_mirror_preferred "$fam")
        fi
      fi
      if [ -z "$mirror" ]; then
        NSW_APPLIED_CHANNEL="off"
        nsw_warn "$tool: 镜像清单为空，未做任何设置"
        return 0
      fi
      "nsw_adapter_${tool}_apply_mirror" "$mirror" || return 1
      NSW_APPLIED_CHANNEL="mirror"
      NSW_APPLIED_MIRROR="$mirror"
      ;;
    auto-direct)
      # auto 实测后选了直连：什么都不写，工具保持原生行为。
      # 直连既不依赖代理也不依赖镜像 —— 代理退出、镜像宕机都不影响。
      NSW_APPLIED_CHANNEL="off"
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
    # 意图为 auto 时标出「实测择优」——落点由每次下发时的实测决定，
    # 上面「当前通道」那一列就是上次实测的结果。
    [ "$intent" = "auto" ] && intent="auto（实测择优）"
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
  nsw_note "auto = 每次下发都实测直连与各镜像，取当下最快的；想看实测结果用 nsw bench。"
  printf '\n'
}

nsw_cmd_use() {
  local ch=${1:-} a mirror="" tools="" t want fams="" fam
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

  # ── 第一步：算出每个工具的目标通道 ──
  # wants 形如 "git=auto npm=off pip=auto"，用空格分隔逐项取回。
  local wants="" w
  for t in $tools; do
    if [ "$ch" = "default" ]; then
      want=$(nsw_tool_default "$t")
    else
      want=$ch
    fi
    wants="$wants $t=$want"
    # 需要实测的家族：auto，以及没指定镜像名的 mirror
    case $want in
      auto)   fam=$(nsw_tool_family "$t"); fams="$fams $fam" ;;
      mirror) if [ -z "$mirror" ]; then fam=$(nsw_tool_family "$t"); fams="$fams $fam"; fi ;;
    esac
  done

  # ── 第二步：一次性测速（所有家族并发，总耗时 ≈ 最慢的一个候选）──
  if [ -n "$fams" ]; then
    nsw_note "实测各候选速度…"
    # shellcheck disable=SC2086  # fams 是多个家族名，要按词拆开
    nsw_route_measure $fams || true
  fi

  nsw_banner "nsw $NSW_VERSION" "切换通道"
  for w in $wants; do
    t=${w%%=*}
    want=${w#*=}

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
  local url=${1:-} hp base target kind name route
  if [ -z "$url" ]; then
    nsw_err "用法: nsw clone <仓库地址> [git clone 参数...]"
    return 2
  fi
  shift

  # 一次性自动选路，不受当前通道配置影响：
  # 实测直连 / 各镜像 / 代理，取当下最快的一条。
  # 代理是本地进程，但 clone 是一次性的 —— 退出后不留任何配置。
  nsw_route_measure github || true
  route=$(nsw_route_pick github) || route=''

  if [ -n "$route" ]; then
    kind=${route%%|*}; rest=${route#*|}
    name=${rest%%|*}
  else
    # 实测没结果 → 退回报清单顺序（至少给一条路）
    kind=""
    name=""
  fi

  case $kind in
    proxy)
      hp=$name
      if [ -n "$hp" ] && nsw_probe_host_port "$hp"; then
        # 代理通道下 git@ 形式必须转成 HTTPS，否则会走 SSH 绕过代理（坑 1）
        case $url in
          git@github.com:*) url="https://github.com/${url#git@github.com:}" ;;
        esac
        nsw_note "通道  ${NSW_C_CYAN}代理${NSW_C_RESET}  http://${hp}（实测最快）"
        git -c "http.proxy=http://$hp" \
            -c http.maxRequests=1 -c http.postBuffer=4294967296 \
            -c http.lowSpeedLimit=0 -c http.lowSpeedTime=999999 \
            clone "$url" "$@"
        return $?
      fi
      kind="" ;;
  esac

  if [ -z "$kind" ] || [ "$kind" = "direct" ]; then
    nsw_note "通道  ${NSW_C_CYAN}直连${NSW_C_RESET}  github.com（实测最快）"
    git -c http.proxy= -c https.proxy= \
        -c http.maxRequests=1 -c http.postBuffer=4294967296 \
        -c http.lowSpeedLimit=0 -c http.lowSpeedTime=999999 \
        clone "$url" "$@"
    return $?
  fi

  # 镜像
  base=$(nsw_mirror_base github "$name") || {
    nsw_err "探测不到代理，且镜像清单为空"
    return 1
  }
  case $url in
    https://github.com/*) target="${base}${url#https://github.com/}" ;;
    git@github.com:*)     target="${base}${url#git@github.com:}" ;;
    *)                    target=$url ;;
  esac
  nsw_note "通道  ${NSW_C_CYAN}镜像${NSW_C_RESET}  ${base}（实测最快：${name}）"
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
