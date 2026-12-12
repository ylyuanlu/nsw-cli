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
# 字节语义处理不一致（gawk 给「工具」4 列，mawk 与 BSD awk 给 2 列），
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
  # shellcheck disable=SC2034  # 被 lib/core.sh 引用
  NSW_C_CYAN=''
  NSW_C_DIM=''
  NSW_C_BOLD=''
  NSW_C_RESET=''
fi

# ── 显示宽度 ──────────────────────────────────────────────
# nsw_width <字符串> → 把显示列数写进全局 NSW_WIDTH
#
# 实现要点：
#   1. 字节语义靠「子 shell + 顶层 LC_ALL=C 赋值」拿到：bash 在给
#      LC_ALL 这类变量赋值时会调用 setlocale()，${#s} 与 ${s:i:1} 随即按字节走。
#      放在子 shell 里，locale 变化不污染调用方。
#      （不用 local LC_ALL=C：局部变量形式的 locale 在不同 bash 构建上
#      行为不完全一致，而这里的字节语义是整个对齐逻辑的地基，不能赌。）
#   2. 自己按 UTF-8 的首字节长度切序列（1/2/3/4 字节），
#      再从字节算出码点，判断是否 East Asian Wide / Fullwidth（2 列）。
#   3. 不用 & / | 位运算（bash 3.2 没有）：改用减法与乘加。
#   4. 所有中间变量都先给初值：调用方可能开着 set -u，
#      printf 失败时不留未定义变量。
#   5. 取字节值用 printf -v 而不是 $(...)：命令替换每次都要 fork 一个子 shell，
#      而这里每个字节都要取一次，fork 会把整条命令拖慢几十倍。
nsw_width() {
  NSW_WIDTH=$(
    LC_ALL=C
    export LC_ALL
    nsw__width_body "$1"
  )
}

nsw__width_body() {
  local s=$1 n=0 i=0 c b b1 b2 b3 cp w=0
  n=${#s}
  while [ "$i" -lt "$n" ]; do
    c=${s:i:1}
    nsw__byte_value "$c"
    b=$NSW_BYTE
    if [ "$b" -eq 27 ]; then
      # 跳过 ANSI 转义序列（ESC [ ... m）：不计入显示宽度，
      # 否则带颜色的单元格会被算宽好几列，列就错开了
      i=$((i + 1))
      while [ "$i" -lt "$n" ]; do
        c=${s:i:1}
        nsw__byte_value "$c"
        b=$NSW_BYTE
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
      nsw__byte_value "${s:i+1:1}"; b1=$NSW_BYTE
      nsw__byte_value "${s:i+2:1}"; b2=$NSW_BYTE
      cp=$(( (b - 224) * 4096 + (b1 - 128) * 64 + (b2 - 128) ))
      if nsw__cp_wide "$cp"; then w=$((w + 2)); else w=$((w + 1)); fi
      i=$((i + 3))
    else
      # 4 字节：U+10000..U+10FFFF（emoji 等）
      nsw__byte_value "${s:i+1:1}"; b1=$NSW_BYTE
      nsw__byte_value "${s:i+2:1}"; b2=$NSW_BYTE
      nsw__byte_value "${s:i+3:1}"; b3=$NSW_BYTE
      cp=$(( (b - 240) * 262144 + (b1 - 128) * 4096 + (b2 - 128) * 64 + (b3 - 128) ))
      if nsw__cp_wide "$cp"; then w=$((w + 2)); else w=$((w + 1)); fi
      i=$((i + 4))
    fi
  done
  printf '%s' "$w"
}

# 单个字节的数值（0..255），结果写入全局 NSW_BYTE
#
# 不用 printf '%d' "'$c" 的直接结果：不同 bash 版本对多字节序列的处理不一致
#   bash 3.2 → 给**有符号**字节值（0xE5 → -27）
#   bash 5.x → 给**码点**（0xE5 单独出现时按 locale 解释）
# 两种都要归一化到 0..255：
#   负值 → 加 256
#   >255（是码点）→ 按 UTF-8 编码规则反推首字节
#     U+0800..U+FFFF → 0xE0 | (cp >> 12)
#     U+10000+     → 0xF0 | (cp >> 18)
# printf 失败时（非法序列）v 保持 0，且不往 stderr 吐错误。
#
# 结果写全局而不是 stdout：stdout 要靠 $(...) 捕获，每个字节一次 fork。
# 实测同一 shell 内循环 200 次 nsw_width：命令替换 572ms，printf -v 152ms。
nsw__byte_value() {
  local v=0
  printf -v v '%d' "'$1" 2>/dev/null || v=0
  # 只允许数字与负号：bash 3.2 给的是**有符号**字节值（0xE5 → -27），
  # 用 [0-9] 判定会把负值整条丢掉（进而回退成 0，所有字节都被当成 ASCII）。
  case $v in
    ''|*[!0-9-]*) v=0 ;;
  esac
  if [ "$v" -lt 0 ]; then
    v=$((v + 256))
  elif [ "$v" -ge 256 ]; then
    # printf 给的是码点（某些 bash + locale 组合下如此）：按 UTF-8 规则反推首字节
    if [ "$v" -lt 2048 ]; then
      v=$((192 + (v / 64)))
    elif [ "$v" -lt 65536 ]; then
      v=$((224 + (v / 4096)))
    else
      v=$((240 + (v / 262144)))
    fi
  fi
  NSW_BYTE=$v
}

# ── East Asian Wide / Fullwidth 区间表 ────────────────────
# 真源：Unicode 15.0.0 的 EastAsianWidth.txt，W + F 两类（十六进制闭区间）。
# Ambiguous（A，如 ─ ✓ →）按 1 列算：绝大多数终端（非 CJK locale）如此，
# 与 wcwidth() 的默认行为一致。
#
# 这份表必须与 lib/windows/ui.ps1 里的那份逐条一致，
# 两端算出的列数不同会让同一份内容在 macOS 与 Windows 上排版不同。
# tests/fixtures/wide_widths.tsv 是两边的共同验收基准。
NSW_WIDE_RANGES="1100-115F 231A-231B 2329-232A 23E9-23EC 23F0-23F0 23F3-23F3 25FD-25FE 2614-2615 2648-2653 267F-267F 2693-2693 26A1-26A1 \
26AA-26AB 26BD-26BE 26C4-26C5 26CE-26CE 26D4-26D4 26EA-26EA 26F2-26F3 26F5-26F5 26FA-26FA 26FD-26FD 2705-2705 270A-270B \
2728-2728 274C-274C 274E-274E 2753-2755 2757-2757 2795-2797 27B0-27B0 27BF-27BF 2B1B-2B1C 2B50-2B50 2B55-2B55 2E80-2E99 \
2E9B-2EF3 2F00-2FD5 2FF0-2FFB 3000-303E 3041-3096 3099-30FF 3105-312F 3131-318E 3190-31E3 31F0-321E 3220-3247 3250-4DBF \
4E00-A48C A490-A4C6 A960-A97C AC00-D7A3 F900-FAFF FE10-FE19 FE30-FE52 FE54-FE66 FE68-FE6B FF01-FF60 FFE0-FFE6 16FE0-16FE4 \
16FF0-16FF1 17000-187F7 18800-18CD5 18D00-18D08 1AFF0-1AFF3 1AFF5-1AFFB 1AFFD-1AFFE 1B000-1B122 1B132-1B132 1B150-1B152 1B155-1B155 1B164-1B167 \
1B170-1B2FB 1F004-1F004 1F0CF-1F0CF 1F18E-1F18E 1F191-1F19A 1F200-1F202 1F210-1F23B 1F240-1F248 1F250-1F251 1F260-1F265 1F300-1F320 1F32D-1F335 \
1F337-1F37C 1F37E-1F393 1F3A0-1F3CA 1F3CF-1F3D3 1F3E0-1F3F0 1F3F4-1F3F4 1F3F8-1F43E 1F440-1F440 1F442-1F4FC 1F4FF-1F53D 1F54B-1F54E 1F550-1F567 \
1F57A-1F57A 1F595-1F596 1F5A4-1F5A4 1F5FB-1F64F 1F680-1F6C5 1F6CC-1F6CC 1F6D0-1F6D2 1F6D5-1F6D7 1F6DC-1F6DF 1F6EB-1F6EC 1F6F4-1F6FC 1F7E0-1F7EB \
1F7F0-1F7F0 1F90C-1F93A 1F93C-1F945 1F947-1F9FF 1FA70-1FA7C 1FA80-1FA88 1FA90-1FABD 1FABF-1FAC5 1FACE-1FADB 1FAE0-1FAE8 1FAF0-1FAF8 20000-2FFFD \
30000-3FFFD"

# 解析成两个十进制数组（源级一次，查询时二分）
NSW_WIDE_LO=()
NSW_WIDE_HI=()
__nsw_wide_i=0
for __nsw_wide_r in $NSW_WIDE_RANGES; do
  NSW_WIDE_LO[__nsw_wide_i]=$(( 0x${__nsw_wide_r%%-*} ))
  NSW_WIDE_HI[__nsw_wide_i]=$(( 0x${__nsw_wide_r#*-} ))
  __nsw_wide_i=$((__nsw_wide_i + 1))
done
unset __nsw_wide_i __nsw_wide_r


# 码点是否 East Asian Wide / Fullwidth（占 2 显示列）
# 二分查找：121 个区间，线性扫描每字符要 121 次比较，够慢的。
nsw__cp_wide() {
  local cp=$1 lo=0 hi=$(( ${#NSW_WIDE_LO[@]} - 1 )) mid
  while [ "$lo" -le "$hi" ]; do
    mid=$(( (lo + hi) / 2 ))
    if [ "$cp" -lt "${NSW_WIDE_LO[$mid]}" ]; then
      hi=$((mid - 1))
    elif [ "$cp" -gt "${NSW_WIDE_HI[$mid]}" ]; then
      lo=$((mid + 1))
    else
      return 0
    fi
  done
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
#
# 注意 `${line}` 的花括号不能省：
# bash 3.2（macOS 自带）解析 `$line─` 时，会把紧跟的多字节字符并进变量名，
# 变成查一个叫 "line─" 的变量 —— 在 `set -u` 下直接报
# "unbound variable"，整条命令非零退出。
# 这是 macOS 独有的坑：Darwin 的 isalpha() 对高位字节返回真，
# Linux（glibc）不会，所以同一份代码只在 macOS 上炸。
# 花括号明确终止变量名，各平台行为一致。
nsw_rule() {
  local w=${1:-56} line='' i=0
  while [ "$i" -lt "$w" ]; do
    line="${line}─"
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
