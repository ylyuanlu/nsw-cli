#!/usr/bin/env bash
# UI 层：颜色 · 符号 · 显示宽度 · 列对齐
#
# 为什么要自己算宽度：printf 的 %-Ns 按「字节数」补齐，而终端按「显示列数」
# 排版。CJK 一个字占 2 列、3 字节，printf 只当 1 个字节算，于是列会被挤歪：
#   printf '%-24s' 通道   →  6 字节 + 18 空格 = 22 显示列
#   printf '%-24s' proxy  →  5 字节 + 19 空格 = 24 显示列
# 两者差 2 列，表格就歪了。
#
# 宽度按 Unicode East Asian Width 算：Wide / Fullwidth 记 2 列，其余记 1 列。
#
# 用纯 bash 自己解 UTF-8 字节，不用 awk：awk 各实现对 length() / substr() 的
# 字节语义处理不一致（gawk 算 4 列，mawk 与 BSD awk 算 2 列），
# macOS 用的是 BSD awk，列会全错开。详见 docs/pitfalls.md 坑 20。

# 版本号：横幅与 --version 共用同一份，避免两处漂移。
# 放在 UI 层是因为它最先被加载，入口脚本的平台拦截信息也要引用它。
# shellcheck disable=SC2034  # 被 bin/nsw 与 lib/*.sh 引用，单独看本文件是「未使用」
NSW_VERSION='0.3.0'

if [ -z "${NO_COLOR:-}" ] && [ -t 1 ]; then
  NSW_C_RED=$'\033[31m'
  NSW_C_GREEN=$'\033[32m'
  NSW_C_YELLOW=$'\033[33m'
  NSW_C_CYAN=$'\033[36m'
  NSW_C_DIM=$'\033[2m'
  NSW_C_BOLD=$'\033[1m'
  NSW_C_RESET=$'\033[0m'
else
  NSW_C_RED=''
  NSW_C_GREEN=''
  NSW_C_YELLOW=''
  NSW_C_CYAN=''
  NSW_C_DIM=''
  NSW_C_BOLD=''
  NSW_C_RESET=''
fi

# ── 显示宽度 ──────────────────────────────────────────────
# nsw_width <字符串> → 把显示列数写进全局 NSW_WIDTH
#
# 实现要点：
#   1. 局部 LC_ALL=C：bash 的 ${#s} 与 ${s:i:1} 在 C locale 下按字节走。
#      局部设置只影响本函数，不污染调用方。
#   2. 自己按 UTF-8 的首字节长度切序列（1/2/3/4 字节），
#      再从字节算出码点，判断是否 East Asian Wide / Fullwidth（2 列）。
#   3. 不用 & / | 位运算（bash 3.2 没有）：改用减法与乘加。
#   4. 字节值必须归一化到 0..255：bash 3.2 对高位字节返回有符号值（0xE5 → -27）。
nsw_width() {
  local s=$1 n i c b b1 b2 b3 cp w=0
  local LC_ALL=C
  n=${#s}
  i=0
  while [ "$i" -lt "$n" ]; do
    c=${s:i:1}
    b=$(nsw__byte_value "$c")
    if [ "$b" -eq 27 ]; then
      # 跳过 ANSI 转义序列（ESC [ ... m）：不计入显示宽度，
      # 否则带颜色的单元格会被算宽好几列，列就错开了
      i=$((i + 1))
      while [ "$i" -lt "$n" ]; do
        c=${s:i:1}
        b=$(nsw__byte_value "$c")
        i=$((i + 1))
        # 'm' 结尾
        [ "$b" -eq 109 ] && break
      done
      continue
    fi
    if [ "$b" -lt 128 ]; then
      # 1 字节：ASCII
      w=$((w + 1)); i=$((i + 1))
    elif [ "$b" -lt 224 ]; then
      # 2 字节：U+0080..U+07FF，窄
      w=$((w + 1)); i=$((i + 2))
    elif [ "$b" -lt 240 ]; then
      # 3 字节：U+0800..U+FFFF，解出码点判断是否 Wide
      b1=$(nsw__byte_value "${s:i+1:1}")
      b2=$(nsw__byte_value "${s:i+2:1}")
      cp=$(( (b - 224) * 4096 + (b1 - 128) * 64 + (b2 - 128) ))
      if nsw__cp_wide "$cp"; then w=$((w + 2)); else w=$((w + 1)); fi
      i=$((i + 3))
    else
      # 4 字节：U+10000..U+10FFFF（emoji 等）
      b1=$(nsw__byte_value "${s:i+1:1}")
      b2=$(nsw__byte_value "${s:i+2:1}")
      b3=$(nsw__byte_value "${s:i+3:1}")
      cp=$(( (b - 240) * 262144 + (b1 - 128) * 4096 + (b2 - 128) * 64 + (b3 - 128) ))
      if nsw__cp_wide "$cp"; then w=$((w + 2)); else w=$((w + 1)); fi
      i=$((i + 4))
    fi
  done
  NSW_WIDTH=$w
}

# 单个字节的数值（0..255）
#
# 不用 printf '%d' "'$c"：bash 3.2（macOS 自带）对高位字节返回**有符号**值
# （0xE5 → -27），而 bash 5 返回 229。直接比较大小会把 CJK 的首字节
# 误判成 ASCII，宽度就整个算错。
#
# 归一化：bash 的 % 保留符号（-27 % 256 仍是 -27），所以负值要加 256。
nsw__byte_value() {
  local v
  printf -v v '%d' "'$1"
  [ "$v" -lt 0 ] && v=$((v + 256))
  printf '%s' "$v"
}

# 码点是否 East Asian Wide / Fullwidth（占 2 显示列）
# 区间来自 Unicode EastAsianWidth.txt 的 W + F 类别。
# Ambiguous（A，如 ─ ✓ →）按 1 列算：绝大多数终端（非 CJK locale）如此，
# 与 wcwidth() 的默认行为一致。
nsw__cp_wide() {
  local cp=$1
  if [ "$cp" -ge 4352 ] && [ "$cp" -le 4447 ]; then return 0; fi      # 0x1100 Hangul Jamo
  if [ "$cp" -ge 11904 ] && [ "$cp" -le 12350 ]; then return 0; fi    # 0x2E80 CJK 部首 / 康熙 / 中日韩符号
  if [ "$cp" -ge 12353 ] && [ "$cp" -le 13311 ]; then return 0; fi    # 0x3041 假名 / 谚文兼容 / 中日韩兼容
  if [ "$cp" -ge 13312 ] && [ "$cp" -le 19903 ]; then return 0; fi    # 0x3400 CJK 扩展 A
  if [ "$cp" -ge 19968 ] && [ "$cp" -le 40959 ]; then return 0; fi    # 0x4E00 CJK 统一表意文字
  if [ "$cp" -ge 40960 ] && [ "$cp" -le 42191 ]; then return 0; fi    # 0xA000 彝文
  if [ "$cp" -ge 43391 ] && [ "$cp" -le 43424 ]; then return 0; fi    # 0xA960 谚文 Jamo 扩展-A
  if [ "$cp" -ge 44032 ] && [ "$cp" -le 55203 ]; then return 0; fi    # 0xAC00 谚文音节
  if [ "$cp" -ge 63744 ] && [ "$cp" -le 64255 ]; then return 0; fi    # 0xF900 中日韩兼容表意文字
  if [ "$cp" -ge 65024 ] && [ "$cp" -le 65039 ]; then return 0; fi    # 0xFE10 竖排标点
  if [ "$cp" -ge 65040 ] && [ "$cp" -le 65103 ]; then return 0; fi    # 0xFE30 中日韩兼容形式
  if [ "$cp" -ge 65280 ] && [ "$cp" -le 65376 ]; then return 0; fi    # 0xFF00 全角 ASCII
  if [ "$cp" -ge 65504 ] && [ "$cp" -le 65510 ]; then return 0; fi    # 0xFFE0 全角货币符号
  if [ "$cp" -ge 127744 ] && [ "$cp" -le 128591 ]; then return 0; fi  # 0x1F300 emoji
  if [ "$cp" -ge 129280 ] && [ "$cp" -le 129535 ]; then return 0; fi  # 0x1F900 emoji
  if [ "$cp" -ge 131072 ] && [ "$cp" -le 262143 ]; then return 0; fi  # 0x20000 CJK 扩展 B+
  return 1
}

# ── 按显示宽度补齐 ────────────────────────────────────────
# nsw_pad <字符串> <目标列数> → 右侧补空格到目标列数
# 目标列数小于实际宽度时不截断，原样输出。
nsw_pad() {
  local s=$1 target=$2 i
  nsw_width "$s"
  i=$NSW_WIDTH
  printf '%s' "$s"
  while [ "$i" -lt "$target" ]; do
    printf ' '
    i=$((i + 1))
  done
}

# ── 视觉体系 ──────────────────────────────────────────────
# 缩进层级：
#   0    标题 / 分隔线
#   2    小节标题
#   4    条目内容
# 符号：✓ 通过 ✗ 失败 ⚠ 警告 · 说明
# 颜色只用来表达状态；结构（标签、规则线）一律 dim，正文用终端默认色。

# 顶部横幅：<标题> [副标题]
nsw_banner() {
  printf '\n  %s%s%s%s\n' \
    "$NSW_C_BOLD" "$1" "$NSW_C_RESET" \
    "${2:+  $NSW_C_DIM$2$NSW_C_RESET}"
}

# 小节标题
nsw_head() {
  printf '\n  %s%s%s\n' "$NSW_C_BOLD" "$1" "$NSW_C_RESET"
}

# 分隔线（默认 56 列）。缩进 4 列，与表格内容对齐。
nsw_rule() {
  local w=${1:-56} line='' i=0
  while [ "$i" -lt "$w" ]; do
    line="$line─"
    i=$((i + 1))
  done
  printf '    %s%s%s\n' "$NSW_C_DIM" "$line" "$NSW_C_RESET"
}

# 条目：符号占 2 列，正文从第 4 列起
nsw_ok()   { printf '    %s✓%s %s\n' "$NSW_C_GREEN" "$NSW_C_RESET" "$*"; }
nsw_warn() { printf '    %s⚠%s %s\n' "$NSW_C_YELLOW" "$NSW_C_RESET" "$*"; }
nsw_err()  { printf '    %s✗%s %s\n' "$NSW_C_RED" "$NSW_C_RESET" "$*"; }
nsw_info() { printf '    %s\n' "$*"; }
nsw_note() { printf '    %s·%s %s\n' "$NSW_C_DIM" "$NSW_C_RESET" "$*"; }
# 计划中的动作（预检模式）：用 ○ 区别于已完成的 ✓
nsw_plan() { printf '    %s○%s %s\n' "$NSW_C_DIM" "$NSW_C_RESET" "$*"; }

# 键值对：标签 dim，按显示宽度对齐到同一列
# nsw_kv <标签> <值> [标签列宽]
nsw_kv() {
  local label=$1 value=$2 width=${3:-10}
  printf '    %s%s%s %s\n' \
    "$NSW_C_DIM" "$(nsw_pad "$label" "$width")" "$NSW_C_RESET" "$value"
}

# ── 表格 ──────────────────────────────────────────────────
# 表头与数据行必须用同一套列宽算法，否则两行的内容起始列会错开。
# 所以两者都走 nsw__row_core，只是颜色不同。

# nsw__row_core <列1> <列2> <列3> <列1宽> <列2宽>
# 列3 为空时整列省略（不留尾随空格）。
nsw__row_core() {
  local c1=$1 c2=$2 c3=$3 w1=$4 w2=$5
  printf '    %s %s' \
    "$(nsw_pad "$c1" "$w1")" \
    "$(nsw_pad "$c2" "$w2")"
  [ -n "$c3" ] && printf ' %s' "$c3"
  printf '\n'
}

# 表头（dim）
# nsw_thead <列1> <列2> <列3> [列1宽] [列2宽]
nsw_thead() {
  local c1=$1 c2=$2 c3=$3 w1=${4:-10} w2=${5:-14}
  printf '%s' "$NSW_C_DIM"
  nsw__row_core "$c1" "$c2" "$c3" "$w1" "$w2"
  printf '%s' "$NSW_C_RESET"
}

# 数据行
# nsw_row <列1> <列2> <列3> [列1宽] [列2宽]
nsw_row() {
  local c1=$1 c2=$2 c3=$3 w1=${4:-10} w2=${5:-14}
  nsw__row_core "$c1" "$c2" "$c3" "$w1" "$w2"
}
