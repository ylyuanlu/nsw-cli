#!/usr/bin/env bash
# nsw 卸载脚本（幂等）
#   ./uninstall.sh            移除软链、shell 集成；保留配置与备份
#   ./uninstall.sh --restore  额外从最近的备份还原被修改过的工具配置

set -euo pipefail

# 与 install.sh 同一套守卫：
#   - stdin 执行（curl ... | bash）：BASH_SOURCE 为空数组，取 [0] 会在 bash 4.4+
#     因 set -u 报 "unbound variable"，在 bash 3.2 上则会被误判成 source。先判长度。
#   - 被 source：BASH_SOURCE[0] != $0。
if [ "${#BASH_SOURCE[@]}" -eq 0 ]; then
  printf 'nsw: 不支持管道执行，请直接运行 ./uninstall.sh\n' >&2
  exit 1
fi

if [ "${BASH_SOURCE[0]}" != "$0" ]; then
  printf 'nsw: 请直接执行 ./uninstall.sh，不要 source 它\n' >&2
  # shellcheck disable=SC2317
  return 1 2>/dev/null || exit 1
fi

NSW_SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
NSW_LINK="$HOME/.local/bin/nsw"
NSW_CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/nsw"
RESTORE=0
if [ "${1:-}" = "--restore" ]; then
  RESTORE=1
fi

# 输出层与 nsw 命令共用一套视觉规范（颜色 / 缩进 / 对齐）
# shellcheck source=lib/ui.sh
. "$NSW_SRC/lib/ui.sh"

nsw_banner "nsw 卸载器" "移除命令入口与 shell 集成"

# ── 1. 移除命令软链（只在确实指向本仓库时）──────────────────
nsw_head "命令"
if [ -L "$NSW_LINK" ]; then
  target=$(readlink "$NSW_LINK")
  case $target in
    "$NSW_SRC"/*)
      rm -f "$NSW_LINK"
      nsw_ok "已删除 $NSW_LINK" ;;
    *)
      nsw_note "跳过 $NSW_LINK 指向 ${target}，不是本仓库" ;;
  esac
elif [ -e "$NSW_LINK" ]; then
  nsw_note "跳过 $NSW_LINK 不是软链"
else
  nsw_note '软链不存在，跳过'
fi

# ── 2. 移除 shell 集成块 ───────────────────────────────────
nsw_head "shell 集成"
# 候选清单来自 lib/profile.sh：当前 shell 的 + 历史版本写过的那些。
# 按标记删除，多扫几个文件无害：只删带标记的块。
. "$NSW_SRC/lib/profile.sh"
while IFS= read -r profile; do
  [ -f "$profile" ] || continue
  grep -qF '# >>> nsw >>>' "$profile" || continue
  tmp="$profile.nsw.tmp.$$"
  awk '/^# >>> nsw >>>$/ { skip = 1; next }
       /^# <<< nsw <<<$/ { skip = 0; next }
       !skip' "$profile" > "$tmp"
  mv "$tmp" "$profile"
  nsw_ok "已清理 $profile"
done < <(nsw_profile_cleanup_candidates)

# ── 3. 还原备份（可选）─────────────────────────────────────
nsw_head "还原备份"
if [ "$RESTORE" != "1" ]; then
  nsw_note '未指定 --restore，保留现有工具配置'
else
  latest=$(find "$NSW_CONFIG_DIR/backup" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | sort | tail -1 || true)
  if [ -z "$latest" ]; then
    nsw_note '没有找到备份，跳过'
  else
    restored=0
    for f in "$latest"*; do
      [ -f "$f" ] || continue
      name=$(basename "$f")
      case $name in
        .gitconfig|_gitconfig)  dest="$HOME/.gitconfig" ;;
        .npmrc|_npmrc)          dest="$HOME/.npmrc" ;;
        # pip 的三个候选路径，备份时 / 被替换成 _，按后缀反推原位置
        *Support_pip_pip.conf)  dest="$HOME/Library/Application Support/pip/pip.conf" ;;
        *config_pip_pip.conf)   dest="${XDG_CONFIG_HOME:-$HOME/.config}/pip/pip.conf" ;;
        *pip_pip.conf)          dest="$HOME/.pip/pip.conf" ;;
        *)                      dest='' ;;
      esac
      [ -n "$dest" ] || { nsw_note "跳过无法定位的备份 $name"; continue; }
      mkdir -p "$(dirname "$dest")"
      cp -p "$f" "$dest"
      nsw_ok "已还原 $dest"
      restored=1
    done
    [ "$restored" = "1" ] || nsw_note "备份目录为空 $latest"
  fi
fi

printf '\n'
nsw_note '若仍残留 nsw 写入的代理 / 镜像配置，可手动执行：'
nsw_info '  git config --global --unset http.proxy'
nsw_info '  npm config delete proxy'
nsw_info '  pip3 config --user unset global.index-url'
printf '\n'
