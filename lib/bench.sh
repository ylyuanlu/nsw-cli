#!/usr/bin/env bash
# bench：只探测「候选通道此刻是否可用」，不做测速排名。
# 探测目标就是 git 真正请求的 smart-http 端点，而不是站点首页。

NSW_PROBE_PATH='octocat/Hello-World.git/info/refs?service=git-upload-pack'

# 通道名最长 24 列（"mirror gh-proxy.com" = 19），用显示宽度对齐
NSW_BENCH_LABEL_WIDTH=22

nsw__bench_row() {
  printf '    %s %s\n' "$(nsw_pad "$1" "$NSW_BENCH_LABEL_WIDTH")" "$2"
}

nsw__bench_verdict() {  # <code> <time>
  local code=$1 time=$2
  case $code in
    200) printf '%s✓ 可用%s %ss\n' "$NSW_C_GREEN" "$NSW_C_RESET" "$time" ;;
    429) printf '%s⚠ 限流 429%s\n' "$NSW_C_YELLOW" "$NSW_C_RESET" ;;
    000) printf '%s✗ 不可达%s\n' "$NSW_C_RED" "$NSW_C_RESET" ;;
    *)   printf '%s✗ HTTP %s%s\n' "$NSW_C_RED" "$code" "$NSW_C_RESET" ;;
  esac
}

nsw_cmd_bench() {
  local hp name base res code time usable=0 total=0

  nsw_banner "nsw $NSW_VERSION" "候选通道"
  nsw_thead "通道" "探测结果" "" "$NSW_BENCH_LABEL_WIDTH" 0
  nsw_rule

  total=$((total + 1))
  if hp=$(nsw_proxy_endpoint) && nsw_probe_host_port "$hp"; then
    res=$(nsw_http_probe "https://github.com/$NSW_PROBE_PATH" "http://$hp")
    code=${res%% *}; time=${res##* }
    nsw__bench_row "proxy $hp" "$(nsw__bench_verdict "$code" "$time")"
    [ "$code" = "200" ] && usable=$((usable + 1))
  else
    # ${NSW_C_YELLOW} 的花括号不能省：bash 3.2 会把紧跟的多字节字符
    # 并进变量名（见 lib/ui.sh 的 nsw_rule 注释）。
    nsw__bench_row "proxy" "${NSW_C_YELLOW}✗ 未运行$NSW_C_RESET"
  fi

  while IFS='|' read -r name base _; do
    [ -n "$name" ] || continue
    total=$((total + 1))
    res=$(nsw_http_probe "${base}${NSW_PROBE_PATH}")
    code=${res%% *}; time=${res##* }
    nsw__bench_row "mirror $name" "$(nsw__bench_verdict "$code" "$time")"
    [ "$code" = "200" ] && usable=$((usable + 1))
    # 镜像有频率限制（坑 11），探测之间留间隔
    sleep 1
  done <<EOF
$(nsw_mirror_lines github)
EOF

  printf '\n'
  if [ "$usable" -eq 0 ]; then
    nsw_err "$total 个候选通道全部不可用，请检查网络或 mirrors.conf"
    return 1
  fi
  if [ "$usable" -lt "$total" ]; then
    nsw_warn "$usable/$total 个通道可用；nsw use mirror 可切到镜像，nsw clone 会自动选路"
    return 0
  fi
  nsw_ok "全部 $total 个通道可用"
  return 0
}
