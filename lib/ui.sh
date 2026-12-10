#!/usr/bin/env bash
# UI 层：颜色 · 符号 · 对齐。非 tty 或 NO_COLOR 时自动退化为纯文本。

if [ -z "${NO_COLOR:-}" ] && [ -t 1 ]; then
  NSW_C_RED=$'\033[31m'
  NSW_C_GREEN=$'\033[32m'
  NSW_C_YELLOW=$'\033[33m'
  NSW_C_DIM=$'\033[2m'
  NSW_C_BOLD=$'\033[1m'
  NSW_C_RESET=$'\033[0m'
else
  NSW_C_RED=''
  NSW_C_GREEN=''
  NSW_C_YELLOW=''
  NSW_C_DIM=''
  NSW_C_BOLD=''
  NSW_C_RESET=''
fi

nsw_ok()   { printf '%s✓%s %s\n' "$NSW_C_GREEN" "$NSW_C_RESET" "$*"; }
nsw_warn() { printf '%s⚠%s %s\n' "$NSW_C_YELLOW" "$NSW_C_RESET" "$*" >&2; }
nsw_err()  { printf '%s✗%s %s\n' "$NSW_C_RED" "$NSW_C_RESET" "$*" >&2; }
nsw_info() { printf '  %s\n' "$*"; }
nsw_head() { printf '\n  %s%s%s\n' "$NSW_C_BOLD" "$*" "$NSW_C_RESET"; }
nsw_rule() { printf '  %s──────────────────────────────────────────────%s\n' "$NSW_C_DIM" "$NSW_C_RESET"; }

# 三列表格行：工具名固定 10 列（工具名均为 ASCII，可安全按字符宽度对齐）
nsw_row() { printf '  %-10s%-14s%s\n' "$1" "$2" "$3"; }
