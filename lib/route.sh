#!/usr/bin/env bash
# 选路层：实测各候选路线的真实速度，按实测结果择优。
#
# ── 为什么必须有这一层 ──────────────────────────────────────
# 镜像的可用性与速度都**随时间与网络变化**，而 mirrors.conf 里的优先级
# 只是某一天的静态快照。同一台机器上，两次实测的结果可以完全相反：
#
#   2026-12-13 上午（Windows 原生，载荷 = info/refs 端点）
#     直连            282-300 KB/s，首包 0.6s
#     ghproxy.imciel  147-172 KB/s，首包 1.1s
#     ghproxy.net      25-31 KB/s，首包 9.5s   ← 上一版清单的第一顺位
#     gh-proxy.com     19-44 KB/s，首包 10.9s
#
#   2026-12-13 下午（同一台机器，20 分钟后）
#     直连             12 KB/s，10s 都没传完（超时）
#     ghproxy.imciel  206 KB/s，完整传完
#     ghproxy.net     HTTP 500
#
# 「按清单顺序选」= 拿昨天的快照决定今天的路由 =
# 把用户从 300 KB/s 送到 25 KB/s，工具成了负优化。
# 所以选路必须由**当下这一次的实测**决定。
#
# ── 怎么测才算数 ────────────────────────────────────────────
# 1. 固定载荷：每个家族一个固定 URL，字节数与内容都一样才可比。
# 2. 固定窗口：curl --max-time 限死窗口，总耗时 ≈ 窗口（慢的那条）。
# 3. 吞吐 = 下载字节 / 总耗时。窗口内没传完也照样是有效读数：
#    实测直连 GitHub 10s 传回 98KB → 9.8KB/s，这就是它的真实速率。
#    载荷越大，测出来的越接近带宽本身，越不会被首包延迟带偏。
# 4. 完整性用 **curl 退出码**判定，不用字节数：
#      0  = 完整传完
#      18 = 部分文件（连接被中途掐断）
#      28 = 超时（我们自己掐的，说明它慢）
#    pypi 的索引页内容因镜像而异（tuna 391KB vs 直连 538KB），
#    按字节数卡会误杀好镜像；退出码才是直接证据。
#
# ── 可用性分级 ──────────────────────────────────────────────
#   0 完全可用：HTTP 200 + 退出码 0（完整传完）+ 载荷体积正常
#   1 部分可用：HTTP 200 + 收到了字节，但没传完（被掐断 / 超时）
#   2 不可用  ：HTTP 非 200，或一个字节都没拿到
#
# 先看级别、再看速度。这个顺序在本工具的实测里从不与「纯看速度」冲突：
# 级别 0 意味着吞吐 ≥ 载荷/窗口，级别 1 意味着吞吐 < 载荷/窗口，
# 级别 0 的速度必然不慢于级别 1。级别 1 只在「全部都没传完」时才会被选中，
# 那时仍然比没有路线强。

# 各家族的直连 origin（探测用；镜像的 base 由 mirrors.conf 给）
#
# origin 是**家族根的父级**：pypi 的家族根是 simple/（索引页），
# 所以 origin 是 https://pypi.org/simple/，路径 setuptools/ 拼上去得到
# https://pypi.org/simple/setuptools/。镜像的 base（tuna 的 .../simple）
# 已经含家族根，镜像侧直接拼路径即可。
nsw_route_direct_origin() {
  case $1 in
    github) printf 'https://github.com/\n' ;;
    pypi)   printf 'https://pypi.org/simple/\n' ;;
    npm)    printf 'https://registry.npmjs.org/\n' ;;
    *)      return 1 ;;
  esac
}

# 拼 URL：base 补尾部 '/', path 去首部 '/' —— 两边都要能拼
# （pypi/npm 的镜像 base 来自 mirrors.conf，没有尾部斜杠；github 的有）
nsw_route_join() {
  local base=$1 path=$2
  case $base in */) ;; *) base="$base/" ;; esac
  case $path in /*) path=${path#/} ;; esac
  printf '%s%s' "$base" "$path"
}

# 候选清单（可一次给多个家族）：<family>|<kind>|<name>|<url>|<proxy>
# kind: direct | mirror | proxy
#
# 代理不是「源」，但它是候选路线之一：走代理取直连地址。
# 只在端口真的在监听时才作为候选（配置残留但没人监听的不算）。
#
# 注意：探测路径是相对**家族根**的（如 pypi 的 "setuptools/"），
# 而 mirrors.conf 里镜像的 base 已经含家族根（如 tuna 的 .../simple）。
# 直连用 origin + 路径，镜像用 base + 路径 —— 两边指向同一个资源。
nsw_route_candidates() {
  local fams=$1 fam path base name mbase hp
  for fam in $fams; do
    path=$(nsw_mirror_probe_path "$fam") || continue
    base=$(nsw_route_direct_origin "$fam") || continue

    printf '%s|direct|直连|%s|\n' "$fam" "$(nsw_route_join "$base" "$path")"

    while IFS='|' read -r name mbase _; do
      [ -n "$name" ] || continue
      printf '%s|mirror|%s|%s|\n' "$fam" "$name" "$(nsw_route_join "$mbase" "$path")"
    done <<EOF
$(nsw_mirror_lines "$fam")
EOF
  done

  if hp=$(nsw_proxy_endpoint 2>/dev/null) && [ -n "$hp" ] && nsw_probe_host_port "$hp"; then
    for fam in $fams; do
      path=$(nsw_mirror_probe_path "$fam") || continue
      base=$(nsw_route_direct_origin "$fam") || continue
      printf '%s|proxy|%s|%s|http://%s\n' "$fam" "$hp" "$(nsw_route_join "$base" "$path")" "$hp"
    done
  fi
}

# ── 测速一个候选 ────────────────────────────────────────────
# nsw__route_speed <完整 URL> [代理]
# 输出 "<http_code> <下载字节> <总耗时秒> <curl 退出码>"
nsw__route_speed() {
  local url=$1 proxy=${2:-} timeout out code bytes total rc
  timeout=$(nsw_config_route probe_timeout)
  [ -n "$timeout" ] || timeout=10

  if [ -n "$proxy" ]; then
    out=$(curl -s -o /dev/null -x "$proxy" --max-time "$timeout" \
      -w '%{http_code} %{size_download} %{time_total}' "$url" 2>/dev/null)
  else
    out=$(curl -s -o /dev/null --max-time "$timeout" \
      -w '%{http_code} %{size_download} %{time_total}' "$url" 2>/dev/null)
  fi
  rc=$?
  [ -n "$out" ] || out='000 0 0'
  code=${out%% *}; out=${out#* }
  bytes=${out%% *}; total=${out##* }
  printf '%s %s %s %s\n' "$code" "$bytes" "$total" "$rc"
}

# ── 测速全部候选 ────────────────────────────────────────────
# nsw_route_measure <family> [family...]
# 结果写入全局 NSW_ROUTE_ROWS，每行：
#   "<family>|<kind>|<name>|<速度字节每秒>|<字节数>|<http_code>|<curl 退出码>|<可用级别>"
# 可用级别：0 = 完全可用，1 = 部分可用，2 = 不可用
# 排序：级别升序（0 最先），同级速度降序。
nsw_route_measure() {
  local fams=$1 fam tmp idx=0 f
  # 家族去重
  local uniq=''
  for fam in $fams; do
    case " $uniq " in *" $fam "*) ;; *) uniq="$uniq $fam" ;; esac
  done
  [ -n "$uniq" ] || return 1

  tmp=$(mktemp -d 2>/dev/null) || tmp="${TMPDIR:-/tmp}/nsw-route.$$"
  mkdir -p "$tmp" || return 1

  local kind name url proxy res code bytes total rc speed level ref
  while IFS='|' read -r fam kind name url proxy; do
    [ -n "$url" ] || continue
    (
      res=$(nsw__route_speed "$url" "$proxy")
      code=${res%% *}; rest=${res#* }
      bytes=${rest%% *}; rest=${rest#* }
      total=${rest%% *}; rc=${rest##* }

      # 速度 = 下载字节 / 总耗时（字节/秒）
      speed=$(awk -v b="$bytes" -v t="$total" 'BEGIN {
        if ((b + 0) > 0 && (t + 0) > 0) printf "%d", (b + 0) / (t + 0); else print 0
      }')

      level=2
      if [ "$code" = "200" ] && [ "$bytes" -gt 0 ] 2>/dev/null; then
        if [ "$rc" = "0" ]; then
          # 完整传完。但还要防「小体积错误页冒充完整响应」：
          # 有些镜像对未知路径回一个几十字节的 200 页面。
          ref=$(nsw_mirror_probe_size "$fam")
          if [ -n "$ref" ] && [ "$bytes" -lt $((ref / 4)) ] 2>/dev/null; then
            level=2
          else
            level=0
          fi
        else
          # 没传完（超时 rc=28 / 被掐断 rc=18）：速度读数仍然有效，
          # 但克隆大仓库会 early EOF，所以排在「完全可用」之后。
          level=1
        fi
      fi

      printf '%s|%s|%s|%s|%s|%s|%s|%s\n' \
        "$fam" "$kind" "$name" "$speed" "$bytes" "$code" "$rc" "$level" > "$tmp/$idx"
    ) &
    idx=$((idx + 1))
  done <<EOF
$(nsw_route_candidates "$uniq")
EOF
  wait

  NSW_ROUTE_ROWS=''
  for f in "$tmp"/*; do
    [ -f "$f" ] || continue
    NSW_ROUTE_ROWS="$NSW_ROUTE_ROWS$(cat "$f")"$'\n'
  done
  rm -rf "$tmp"

  # 排序：级别升序（0 最先），同级速度降序
  NSW_ROUTE_ROWS=$(printf '%s' "$NSW_ROUTE_ROWS" | grep -v '^$' | sort -t'|' -k8,8n -k4,4nr)
  [ -n "$NSW_ROUTE_ROWS" ]
}

# 某家族的结果行
nsw_route_rows() {
  local fam=$1
  [ -n "${NSW_ROUTE_ROWS:-}" ] || return 1
  printf '%s\n' "$NSW_ROUTE_ROWS" | awk -F'|' -v f="$fam" '$1 == f'
}

# ── 选最快的可用路线 ────────────────────────────────────────
# nsw_route_pick <family> [允许的 kind ...]
#   不给 kind → 允许全部（direct / mirror / proxy）
#   给了 kind → 只在这些 kind 里挑（如 mirror / proxy / direct mirror）
#
# 输出 "<kind>|<name>|<速度>|<字节数>|<退出码>|<级别>"；无可用路线时返回非 0。
#
# 注意：这里不能用 `while ...; done | head -1` 的写法 ——
# 管道右侧是子 shell，里面的 break 与 printf 都会丢在子 shell 里。
# 所以用 awk 一次算完。
nsw_route_pick() {
  local fam=$1; shift
  local allow="$*"
  local rows
  rows=$(nsw_route_rows "$fam") || return 1
  [ -n "$rows" ] || return 1

  # allow 前面补一个空格，变成 " direct mirror" 这样的查找串。
  # 注意不能写成 " $allow "（前后都补）：allow 为空时会得到两个空格，
  # 与下面的 " " 判断对不上，结果所有候选都被过滤掉、函数返回非 0。
  printf '%s\n' "$rows" | awk -F'|' -v allow=" $allow" '
    BEGIN { have = 0 }
    {
      k = $2
      if (allow != " ") { if (index(allow, " " k) == 0) next }
      lv = $8 + 0
      if (lv > 1) next
      sp = $4 + 0
      if (sp <= 0) next
      if (!have) { best = $0; bestlv = lv; bestsp = sp; have = 1; next }
      if (lv < bestlv) { best = $0; bestlv = lv; bestsp = sp; next }
      if (lv == bestlv && sp > bestsp) { best = $0; bestsp = sp; next }
      if (lv == bestlv && sp == bestsp && k == "direct") { best = $0 }
    }
    END {
      if (!have) exit 1
      n = split(best, a, "|")
      print a[2] "|" a[3] "|" a[4] "|" a[5] "|" a[7] "|" a[8]
    }'
}

# 某类路线的最快速度（字节/秒）；没有则输出 0
nsw_route_kind_speed() {
  local fam=$1 kind=$2 rows
  rows=$(nsw_route_rows "$fam") || { printf '0\n'; return 1; }
  printf '%s\n' "$rows" | awk -F'|' -v k="$kind" '
    $2 == k && $8 + 0 <= 1 && ($4 + 0) > 0 {
      if ($4 + 0 > m) m = $4 + 0
    }
    END { print m + 0 }'
}
