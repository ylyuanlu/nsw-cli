#!/usr/bin/env bash
# nsw 安装脚本（macOS / Linux）
#   ./install.sh           正常安装
#   ./install.sh --check   只读预检：不修改任何东西，仅报告将要做什么
#
# 7 项设计（参考 nvm / openclaw）：
#   1 幂等，重复执行不重复写 profile
#   2 写 profile 用 [ -s ... ] && . ... 形式，文件缺失不报错
#   3 修改任何用户配置前先备份
#   4 profile 探测失败就打印手动步骤，不猜
#   5 平台预检：非 macOS/Linux 直接退出
#   6 set -euo pipefail
#   7 拒绝被 source 执行；拒绝管道执行（stdin 下拿不到仓库内文件）

set -euo pipefail

# ── 0. 执行方式检测 ─────────────────────────────────────────
# 三种方式：
#   1. ./install.sh           正常执行
#   2. source install.sh      拒绝：会污染调用方 shell
#   3. curl ... | bash        拒绝：stdin 下只有脚本本身，缺 config/ 与 bin/
#
# BASH_SOURCE 在 stdin 场景下是空数组：直接取 [0] 在 bash 4.4+ 会因 set -u 报
# "unbound variable"，在 bash 3.2 上则会与 $0 不等而被误判成 source。
# 所以先判长度，再谈其它。
if [ "${#BASH_SOURCE[@]}" -eq 0 ]; then
  printf 'nsw: 不支持管道安装（curl ... | bash）\n' >&2
  printf '     install.sh 需要仓库内的 config/nsw.conf 与 bin/nsw，管道下载只有脚本本身。\n' >&2
  printf '     请改用 README 的一键安装命令（tarball 下载后本地执行）。\n' >&2
  exit 1
fi

if [ "${BASH_SOURCE[0]}" != "$0" ]; then
  printf 'nsw: 请直接执行 ./install.sh，不要 source 它\n' >&2
  # 被 source 时用 return，直接执行时用 exit（下面这行是给 source 分支用的）
  # shellcheck disable=SC2317
  return 1 2>/dev/null || exit 1
fi

# 用 BASH_SOURCE[0] 定位仓库根，与上面的守卫取同一个值：
# $0 在被 source 时是父 shell 的名字，不是脚本自身路径。
NSW_SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
NSW_BIN_DIR="$HOME/.local/bin"
NSW_CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/nsw"
NSW_LINK="$NSW_BIN_DIR/nsw"
CHECK=0
if [ "${1:-}" = "--check" ]; then
  CHECK=1
fi

# 输出层与 nsw 命令共用一套视觉规范（颜色 / 缩进 / 对齐）
# shellcheck source=lib/ui.sh
. "$NSW_SRC/lib/ui.sh"

say()  { nsw_info "$*"; }
die()  { nsw_err "$*"; exit 1; }

if [ "$CHECK" = "1" ]; then
  nsw_banner "nsw 安装器" "只读预检 · 不会修改任何文件"
else
  nsw_banner "nsw 安装器" "配置 git / npm / pip 的网络通道"
fi

nsw_head "环境"
nsw_kv "源目录" "$NSW_SRC" 10

# ── 1. 平台预检 ────────────────────────────────────────────
NSW_OS=$(uname -s)
case "$NSW_OS" in
  Darwin) nsw_kv "系统" "macOS $(sw_vers -productVersion) ($(uname -m))" 10 ;;
  Linux)  nsw_kv "系统" "Linux $(uname -r) ($(uname -m))" 10 ;;
  *)      die "仅支持 macOS 与 Linux（当前: ${NSW_OS}）" ;;
esac

# ── 2. 依赖检查 ────────────────────────────────────────────
nsw_head "依赖"
missing=''
for dep in git curl; do
  if command -v "$dep" >/dev/null 2>&1; then
    nsw_ok "$dep"
  else
    nsw_err "$dep 缺失"
    missing="$missing $dep"
  fi
done
# nc：macOS 自带；Linux 上不一定是标配，缺了会退回 bash 内建 /dev/tcp 探测，
# 不阻断安装——不能让用户为了装工具先装 netcat。
if command -v nc >/dev/null 2>&1; then
  nsw_ok "nc"
elif [ "$NSW_OS" = "Darwin" ]; then
  nsw_err "nc 缺失"
  missing="$missing nc"
else
  nsw_note "nc 缺失（将用 bash 内建 /dev/tcp 探测端口，不影响使用）"
fi
[ -z "$missing" ] || die "缺少依赖:${missing}（git / curl 是必需的，请检查 PATH）"

# ── 3. 备份将被改动的配置 ──────────────────────────────────
nsw_head "备份"
BACKUP_DIR="$NSW_CONFIG_DIR/backup/$(date +%Y%m%d-%H%M%S)"
targets=(
  "$HOME/.gitconfig"
  "$HOME/.npmrc"
  "${XDG_CONFIG_HOME:-$HOME/.config}/pip/pip.conf"
  "$HOME/Library/Application Support/pip/pip.conf"
  "$HOME/.pip/pip.conf"
)
backed=''
for f in "${targets[@]}"; do
  [ -f "$f" ] || continue
  if [ "$CHECK" = "1" ]; then
    nsw_plan "备份 $f"
  else
    mkdir -p "$BACKUP_DIR"
    cp -p "$f" "$BACKUP_DIR/$(printf '%s' "${f#"$HOME"/}" | tr '/' '_')" \
      || die "备份失败: ${f}（已中止，不冒险改配置）"
    nsw_ok "备份 $f"
  fi
  backed='1'
done
[ -n "$backed" ] || nsw_note '没有需要备份的配置'
[ "$CHECK" = "1" ] || [ -z "$backed" ] || nsw_kv "备份目录" "$BACKUP_DIR" 10

# ── 4. 初始化用户配置 ──────────────────────────────────────
nsw_head "配置"
if [ -f "$NSW_CONFIG_DIR/config.ini" ]; then
  nsw_ok "已存在，保持不变 $NSW_CONFIG_DIR/config.ini"
elif [ "$CHECK" = "1" ]; then
  nsw_plan "创建 $NSW_CONFIG_DIR/config.ini（git=auto / npm=off / pip=mirror）"
else
  mkdir -p "$NSW_CONFIG_DIR"
  cp "$NSW_SRC/config/nsw.conf" "$NSW_CONFIG_DIR/config.ini"
  nsw_ok "已创建 $NSW_CONFIG_DIR/config.ini"
fi

# ── 5. 建立命令软链 ────────────────────────────────────────
nsw_head "命令"
if [ -L "$NSW_LINK" ] && [ "$(readlink "$NSW_LINK")" = "$NSW_SRC/bin/nsw" ]; then
  nsw_ok "已存在且指向正确 $NSW_LINK"
else
  if [ -e "$NSW_LINK" ] && [ ! -L "$NSW_LINK" ]; then
    nsw_warn "$NSW_LINK 已存在且不是软链，跳过（请自行处理）"
  elif [ "$CHECK" = "1" ]; then
    nsw_plan "创建软链 $NSW_LINK → $NSW_SRC/bin/nsw"
  else
    mkdir -p "$NSW_BIN_DIR"
    ln -sfn "$NSW_SRC/bin/nsw" "$NSW_LINK"
    chmod +x "$NSW_SRC/bin/nsw"
    nsw_ok "已创建软链 $NSW_LINK → $NSW_SRC/bin/nsw"
  fi
fi

# ── 6. shell 集成（幂等 + 探测失败不猜）────────────────────
# shell 配置文件按「用户的登录 shell 实际会读哪个」来选，不按平台写死。
# Ubuntu 默认 bash → 写 ~/.bashrc；装了 zsh 但登录 shell 还是 bash 的机器，
# 绝不能写 ~/.zshrc（终端不读它，命令就不生效）。
. "$NSW_SRC/lib/profile.sh"

LOGIN_SHELL=$(nsw_login_shell_name 2>/dev/null || printf '')
PROFILE=$(nsw_profile_for_shell "$LOGIN_SHELL" "$NSW_OS" 2>/dev/null || printf '')

nsw_head "shell 集成"
if [ -z "$LOGIN_SHELL" ]; then
  nsw_note '未能识别登录 shell'
else
  nsw_kv "登录 shell" "$LOGIN_SHELL" 12
fi

BLOCK_BEGIN='# >>> nsw >>>'
BLOCK_END='# <<< nsw <<<'

if [ -z "$PROFILE" ]; then
  nsw_note '该 shell 无内置集成方式，请手动把下面几行加入你的 shell 配置：'
  printf '\n'
  nsw_profile_manual_steps "$LOGIN_SHELL" "$NSW_SRC"
  printf '\n'
elif [ -f "$PROFILE" ] && grep -qF "$BLOCK_BEGIN" "$PROFILE"; then
  # 文件可能还不存在（首次安装），所以先判存在再 grep：
  # 直接 grep 不存在的文件会把 "No such file or directory" 打到 stderr。
  nsw_ok "已集成，跳过 $PROFILE"
elif [ "$CHECK" = "1" ]; then
  nsw_plan "向 $PROFILE 追加 nsw 集成块"
else
  {
    printf '\n%s\n' "$BLOCK_BEGIN"
    printf 'export NSW_DIR="%s"\n' "$NSW_SRC"
    # shellcheck disable=SC2016  # 这里要写入的是字面量，不能现在展开
    printf '[ -s "$NSW_DIR/lib/init.sh" ] && . "$NSW_DIR/lib/init.sh"\n'
    printf '%s\n' "$BLOCK_END"
  } >> "$PROFILE"
  nsw_ok "已写入 $PROFILE"
fi

# ── 7. 完成 ────────────────────────────────────────────────
printf '\n'
if [ "$CHECK" = "1" ]; then
  nsw_note '预检结束，未修改任何文件。去掉 --check 即可正式安装。'
else
  nsw_note '重新打开终端（或 source 你的 profile）后即可使用：'
  nsw_info '  nsw status'
  nsw_info '  nsw use default'
  nsw_info '  nsw bench'
fi
printf '\n'
