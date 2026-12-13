#!/usr/bin/env bash
# bench：实测各候选路线此刻的速度，并按快慢排序。
#
# ── 与旧版的区别 ────────────────────────────────────────────
# 旧版只探测「能不能通」（HTTP 200 与否），按清单顺序列出，不排序。
# 但用户真正要回答的问题是「哪个最快」——而这两个问题完全不同：
#
#   实测（2026-12-13，Windows）：全部返回 200，在旧版眼里「全都可用」，
#   用户无从判断该选哪个。
#     直连            282-300 KB/s
#     ghproxy.imciel  147-172 KB/s
#     ghproxy.net      25-31 KB/s   ← 清单第一顺位
#     gh-proxy.com     19-44 KB/s
#
# 现在测的是「固定窗口内传了多少字节」，直接可比，并标出最快的那个。
# 探测目标就是各工具真正会请求的端点，而不是站点首页。

NSW_BENCH_LABEL_WIDTH=24

nsw__bench_row() {
  # 第三个参数可选：补充说明（如「未传完」），跟在结果列后面
  if [ -n "${3:-}" ]; then
    printf '    %s %s %s\n' "$(nsw_pad "$1" "$NSW_BENCH_LABEL_WIDTH")" "$2" "$3"
  else
    printf '    %s %s\n' "$(nsw_pad "$1" "$NSW_BENCH_LABEL_WIDTH")" "$2"
  fi
}

# 速度的显示：字节/秒 → KB/s（1 位小数）
nsw__bench_speed() {
  local bytes_per_sec=$1
  awk -v b="$bytes_per_sec" 'BEGIN {
    if (b <= 0) { printf "%8s", "-"; exit }
    printf "%8.1f", b / 1024
  }'
}

# 下载大小的显示：字节 → KB
nsw__bench_bytes() {
  local bytes=$1
  awk -v b="$bytes" 'BEGIN {
    if (b <= 0) { printf "%6s", "-"; exit }
    printf "%6.0f", b / 1024
  }'
}

# 不可用 / 不完整的原因：按 curl 退出码与 HTTP 码区分
nsw__bench_fail() {  # <http_code> <curl 退出码>
  local code=$1 rc=$2
  case $rc in
    18) printf '%s中途被掐断%s' "$NSW_C_YELLOW" "$NSW_C_RESET" ;;
    28) printf '%s超时%s' "$NSW_C_YELLOW" "$NSW_C_RESET" ;;
    0)  printf '%sHTTP %s%s' "$NSW_C_YELLOW" "$code" "$NSW_C_RESET" ;;
    *)  printf '%sHTTP %s%s' "$NSW_C_YELLOW" "$code" "$NSW_C_RESET" ;;
  esac
}

nsw_cmd_bench() {
  local fam=${1:-github}
  local speed kind name bytes code rc level label
  local rows fastest='' fastest_speed=0 usable=0 total=0 has_proxy=0

  case $fam in
    github|npm|pypi) ;;
    *) nsw_err "未知家族: ${fam}（可选 github|npm|pypi）"; return 2 ;;
  esac

  nsw_banner "nsw $NSW_VERSION" "候选路线实测（${fam}）"

  # 实测（并发；总耗时 ≈ 最慢的那一个候选）
  nsw_route_measure "$fam" || true
  rows=$(nsw_route_rows "$fam") || rows=''

  nsw_head "源"
  nsw_thead "源" "速度 KB/s" "大小" "$NSW_BENCH_LABEL_WIDTH" 10
  nsw_rule

  # 结果行的字段顺序：family|kind|name|速度|字节数|http_code|退出码|级别
  # 第一列是家族名（已按家族过滤掉），这里用 fam2 吃掉它。
  while IFS='|' read -r _fam kind name speed bytes code rc level; do
    [ -n "$name" ] || continue
    total=$((total + 1))
    label=$name
    [ "$kind" = "direct" ] && label="直连"
    [ "$kind" = "proxy" ] && { label="代理 $name"; has_proxy=1; }
    if [ "${level:-2}" -le 1 ] 2>/dev/null && [ "${speed%%.*}" -gt 0 ] 2>/dev/null; then
      usable=$((usable + 1))
      if [ -z "$fastest" ] || [ "$speed" -gt "$fastest_speed" ]; then
        fastest=$label
        fastest_speed=$speed
      fi
      if [ "${level:-0}" = "1" ]; then
        # 级别 1 = 窗口内没传完：速度读数是实测值，但克隆大仓库会 early EOF
        nsw__bench_row "$label" "$(nsw__bench_speed "$speed") $(nsw__bench_bytes "$bytes")" "$(nsw__bench_fail "$code" "$rc")"
      else
        nsw__bench_row "$label" "$(nsw__bench_speed "$speed") $(nsw__bench_bytes "$bytes")"
      fi
    else
      nsw__bench_row "$label" "$(nsw__bench_fail "$code" "$rc")"
    fi
  done <<EOF
$rows
EOF

  # 代理没在监听时补一行（它是通道，不是「源」，但用户会想知道）
  if [ "$has_proxy" = "0" ]; then
    total=$((total + 1))
    nsw__bench_row "代理" "${NSW_C_YELLOW}✗ 未运行${NSW_C_RESET}"
  fi

  printf '\n'
  if [ "$usable" -eq 0 ]; then
    nsw_err "$total 条候选路线全部不可用，请检查网络或 mirrors.conf"
    return 1
  fi
  if [ -n "$fastest" ]; then
    nsw_ok "最快：${fastest}（$((fastest_speed / 1024)) KB/s）"
  fi
  if [ "$usable" -lt "$total" ]; then
    nsw_warn "$usable/$total 条路线可用"
  fi
  nsw_note "nsw use default 会按这个实测结果选路（而不是按 mirrors.conf 的顺序）"
  return 0
}
