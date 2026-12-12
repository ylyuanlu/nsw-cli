# shellcheck shell=sh
# nsw shell 配置文件探测
#
# 用途：install.sh / uninstall.sh 需要知道「用户的登录 shell 实际会读哪个启动文件」，
# 才能把 nsw 集成块写到正确的位置。
#
# 为什么不用「按固定顺序找第一个存在的文件」：
# Linux 上装了 zsh 的机器通常同时有 ~/.zshrc 和 ~/.bashrc。按存在性挑，
# 块会被写进 ~/.zshrc，而用户实际用的 bash 根本不读它 —— 写了不生效。
# 改成两步：先认登录 shell，再认它对应的启动文件。

# ── 登录 shell ────────────────────────────────────────────
# 依次尝试：
#   1. $NSW_LOGIN_SHELL：显式覆盖（测试与少数特殊场景）
#   2. 系统账户数据库：macOS 用 dscl，Linux 用 getent
#      —— 这是「开一个新终端会启动哪个 shell」的权威来源
#   3. $SHELL：登录时由系统写入，通常与上面一致，作为兜底
# 都拿不到 → 返回非 0，调用方打印手动步骤，不猜。
nsw_login_shell() {
  if [ -n "${NSW_LOGIN_SHELL:-}" ]; then
    printf '%s\n' "$NSW_LOGIN_SHELL"
    return 0
  fi
  _p=''
  if command -v dscl >/dev/null 2>&1; then
    # 管道后跟 || true：调用方开着 set -o pipefail，dscl 查不到账号时
    # 管道会返回非 0，不加这句整个脚本会被 set -e 带走。
    _p=$(dscl . -read "/Users/$(id -un)" UserShell 2>/dev/null | sed -n 's/^UserShell: //p' || true)
  fi
  if [ -z "$_p" ] && command -v getent >/dev/null 2>&1; then
    _p=$(getent passwd "$(id -u)" 2>/dev/null | cut -d: -f7 || true)
  fi
  # 非交互 shell（nologin / false）说明这个账号开不了交互终端，退回 $SHELL
  case "${_p##*/}" in
    ''|nologin|false) _p='' ;;
  esac
  [ -n "$_p" ] || _p="${SHELL:-}"
  [ -n "$_p" ] || return 1
  printf '%s\n' "$_p"
}

# 登录 shell 的名字（去掉路径），如 /bin/zsh → zsh
nsw_login_shell_name() {
  _p=$(nsw_login_shell) || return 1
  printf '%s\n' "${_p##*/}"
}

# ── shell 对应的启动文件 ──────────────────────────────────
# $1 = shell 名，$2 = 平台（Darwin / Linux）
#
# 返回该 shell 确实会读的文件路径；该 shell 无法自动集成时返回 1。
#
# 只认「这个 shell 自己会读」的文件，绝不写别的 shell 的文件：
# Ubuntu 的 ~/.zshrc 就算存在，登录 shell 是 bash 时它也不会被读 —— 写了不生效。
#
# 各 shell 的标准启动文件：
#   zsh   → ~/.zshrc      交互 shell（登录与非登录）都读
#   bash  → Linux: ~/.bashrc
#           macOS: ~/.bash_profile（Terminal 起的是登录 shell，只读它，
#                  不读 ~/.bashrc）
#   sh    → ~/.profile    POSIX 登录 shell
#   ksh   → ~/.kshrc
#
# 同 shell 内部有多个候选时（macOS 的 bash），优先用已经存在的那一个：
# bash 只读「第一个存在的」，写进别的文件等于没写。
#
# fish / csh / tcsh 的语法与 POSIX sh 不同（`set -gx`、`setenv`），
# POSIX 片段会让它们的启动直接报错，所以不代劳，只给手动步骤。
nsw_profile_for_shell() {
  _name=${1:-}
  _os=${2:-}
  _c=''
  case "$_name" in
    zsh)
      _c="$HOME/.zshrc" ;;
    bash)
      if [ "$_os" = "Darwin" ]; then
        for _x in "$HOME/.bash_profile" "$HOME/.bash_login" "$HOME/.profile"; do
          if [ -f "$_x" ]; then
            _c=$_x
            break
          fi
        done
        # 都没有就建 .bash_profile：macOS 的登录 shell 确定会读它
        [ -n "$_c" ] || _c="$HOME/.bash_profile"
      else
        # Linux 终端起的是非登录交互 shell，只读 ~/.bashrc，不读 ~/.profile
        # （~/.profile 是登录 shell 读的；ssh 登录时 Ubuntu 的 .profile
        #   自己会 source .bashrc，所以 .bashrc 一处覆盖两种场景）
        _c="$HOME/.bashrc"
      fi ;;
    ksh)
      _c="$HOME/.kshrc" ;;
    sh|dash|ash|busybox)
      _c="$HOME/.profile" ;;
    *)
      return 1 ;;
  esac
  printf '%s\n' "$_c"
}

# ── 手动步骤（探测不到，或该 shell 语法不同）────────────
# $1 = shell 名，$2 = 仓库根目录
nsw_profile_manual_steps() {
  _name=${1:-}
  _src=${2:-}
  printf '    # >>> nsw >>>\n'
  case "$_name" in
    fish)
      printf '    set -gx NSW_DIR "%s"\n' "$_src"
      # shellcheck disable=SC2016  # 写给用户看的字面量，不能现在展开
      printf '    set -gx PATH "$NSW_DIR/bin" $HOME/.local/bin $PATH\n' ;;
    csh|tcsh)
      printf '    setenv NSW_DIR "%s"\n' "$_src"
      # shellcheck disable=SC2016  # 写给用户看的字面量，不能现在展开
      printf '    setenv PATH "$NSW_DIR/bin":$HOME/.local/bin:$PATH\n' ;;
    *)
      printf '    export NSW_DIR="%s"\n' "$_src"
      # shellcheck disable=SC2016  # 写给用户看的字面量，不能现在展开
      printf '    [ -s "$NSW_DIR/lib/init.sh" ] && . "$NSW_DIR/lib/init.sh"\n' ;;
  esac
  printf '    # <<< nsw <<<\n'
}

# ── 卸载时要扫的候选文件 ─────────────────────────────────
# 当前 shell 对应的 + 历史版本按固定顺序写过的那些。
# 卸载按标记删除，多扫几个文件无害：只删带标记的块。
nsw_profile_cleanup_candidates() {
  for _c in "$HOME/.zshrc" "$HOME/.zprofile" "$HOME/.bashrc" "$HOME/.bash_profile" \
            "$HOME/.bash_login" "$HOME/.profile" "$HOME/.kshrc" "$HOME/.config/fish/config.fish"; do
    printf '%s\n' "$_c"
  done
}
