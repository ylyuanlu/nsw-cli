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
# 实现走 awk 的字节级 UTF-8 解码：自己解字节，所以不依赖 locale，
# 也不用 python3 / perl（不是所有机器都有）。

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
#   1. 全部按字节读（LC_ALL=C），自己解 UTF-8 —— awk 的 length() 在 UTF-8
#      locale 下按字符数算，拿不到字节数。
#   2. 不用 & / | 位运算：mawk 不支持，gawk 支持但会破坏可移植性。
#      改用除法 / 取模手算。
#   3. 3 字节序列解出码点后，判断是否落在 East Asian Wide 区间。
nsw_width() {
  NSW_WIDTH=$(printf '%s' "$1" | LC_ALL=C awk '
    BEGIN {
      for (i = 0; i < 256; i++) byte[sprintf("%c", i)] = i
      ESC = 27
    }
    {
      s = $0
      n = length(s)
      w = 0
      i = 1
      while (i <= n) {
        b = byte[substr(s, i, 1)]
        if (b == ESC) {
          # 跳过 ANSI 转义序列（ESC [ ... m）：不计入显示宽度，
          # 否则带颜色的单元格会被算宽好几列，列就错开了
          i++
          while (i <= n && byte[substr(s, i, 1)] != 109) i++
          i++
          continue
        }
        if (b < 128) {
          w += 1; i += 1
        } else if (b < 224) {
          # 2 字节：U+0080..U+07FF，窄
          w += 1; i += 2
        } else if (b < 240) {
          # 3 字节：解出码点后判断是否 Wide
          b1 = b - 224
          b2 = byte[substr(s, i + 1, 1)] - 128
          b3 = byte[substr(s, i + 2, 1)] - 128
          cp = b1 * 4096 + b2 * 64 + b3
          w += wide3(cp) ? 2 : 1
          i += 3
        } else {
          # 4 字节：U+10000..U+10FFFF（emoji 等），按 2 列算
          w += 2; i += 4
        }
      }
      print w
    }
    END { if (NR == 0) print 0 }
    function wide3(cp) {
      if (cp < 0x1100) return 0
      if (cp <= 0x115f) return 1      # Hangul Jamo
      if (cp < 0x2e80) return 0
      if (cp <= 0xa4cf) return 1      # CJK 统一表意文字 + 扩展 + 假名 + 谚文
      if (cp < 0xac00) return 0
      if (cp <= 0xd7a3) return 1      # Hangul 音节
      if (cp < 0xf900) return 0
      if (cp <= 0xfaff) return 1      # CJK 兼容表意文字
      if (cp < 0xfe10) return 0
      if (cp <= 0xfe19) return 1      # 竖排标点
      if (cp < 0xfe30) return 0
      if (cp <= 0xfe6f) return 1      # CJK 兼容形式
      if (cp < 0xff00) return 0
      if (cp <= 0xff60) return 1      # 全角 ASCII
      if (cp < 0xffe0) return 0
      if (cp <= 0xffe6) return 1      # 全角货币符号
      return 0
    }
  ')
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
