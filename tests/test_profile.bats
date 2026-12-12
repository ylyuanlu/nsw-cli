#!/usr/bin/env bats
# shell 配置文件探测：按登录 shell 选，不按平台写死

load helpers

# 探测函数是纯逻辑，直接 source 进来测
setup_profile_lib() {
  . "$NSW_TEST_ROOT/lib/profile.sh"
}

# install.sh 内部用 `uname -s` 判平台，想锁定某个平台的行为就得 mock uname。
# 否则同一个用��在 macOS runner 与 Linux runner 上走的是不同分支。
# 顺带 mock sw_vers：mock 成 Darwin 后 install.sh 会调它（macOS 才有的命令）。
mock_platform() {
  local os="$1"
  export NSW_MOCK_BIN="$BATS_TEST_TMPDIR/mockplatform"
  mkdir -p "$NSW_MOCK_BIN"
  cat > "$NSW_MOCK_BIN/uname" <<MOCK
#!/bin/sh
[ "\${1:-}" = "-s" ] && echo "$os"
[ "\${1:-}" = "-r" ] && echo "24.0.0"
[ "\${1:-}" = "-m" ] && echo "x86_64"
exit 0
MOCK
  cat > "$NSW_MOCK_BIN/sw_vers" <<'MOCK'
#!/bin/sh
[ "${1:-}" = "-productVersion" ] && echo "15.0"
exit 0
MOCK
  chmod +x "$NSW_MOCK_BIN/uname" "$NSW_MOCK_BIN/sw_vers"
  export PATH="$NSW_MOCK_BIN:$PATH"
}

@test "login shell falls back to SHELL when the account db is unavailable" {
  setup_profile_lib
  # 显式指定，不依赖 CI runner 的默认 shell
  export NSW_LOGIN_SHELL=/bin/zsh
  run nsw_login_shell_name
  [ "$status" -eq 0 ]
  [ "$output" = "zsh" ]
}

@test "login shell strips the path" {
  setup_profile_lib
  export NSW_LOGIN_SHELL=/usr/local/bin/fish
  run nsw_login_shell_name
  [ "$status" -eq 0 ]
  [ "$output" = "fish" ]
}

@test "bash on linux targets .bashrc, never .zshrc" {
  setup_profile_lib
  # Ubuntu 的默认登录 shell 是 bash，集成块必须落在 .bashrc
  printf '# my bashrc\n' > "$HOME/.bashrc"
  printf '# my zshrc\n' > "$HOME/.zshrc"

  run nsw_profile_for_shell bash Linux
  [ "$status" -eq 0 ]
  [ "$output" = "$HOME/.bashrc" ]
}

@test "zsh targets .zshrc even when .bashrc also exists" {
  setup_profile_lib
  printf '# my bashrc\n' > "$HOME/.bashrc"
  printf '# my zshrc\n' > "$HOME/.zshrc"

  run nsw_profile_for_shell zsh Linux
  [ "$status" -eq 0 ]
  [ "$output" = "$HOME/.zshrc" ]
}

@test "bash on macos targets .bash_profile because terminal starts a login shell" {
  setup_profile_lib
  printf '# my bashrc\n' > "$HOME/.bashrc"

  run nsw_profile_for_shell bash Darwin
  [ "$status" -eq 0 ]
  # .bash_profile / .bash_login / .profile 都没有 → 建 .bash_profile
  [ "$output" = "$HOME/.bash_profile" ]
}

@test "bash on macos prefers an existing .bash_login over creating .bash_profile" {
  setup_profile_lib
  printf '# my bash_login\n' > "$HOME/.bash_login"

  run nsw_profile_for_shell bash Darwin
  [ "$status" -eq 0 ]
  [ "$output" = "$HOME/.bash_login" ]
}

@test "sh targets .profile and ksh targets .kshrc" {
  setup_profile_lib
  run nsw_profile_for_shell sh Linux
  [ "$status" -eq 0 ]
  [ "$output" = "$HOME/.profile" ]

  run nsw_profile_for_shell ksh Linux
  [ "$status" -eq 0 ]
  [ "$output" = "$HOME/.kshrc" ]
}

@test "fish and csh are refused because their syntax differs from posix sh" {
  setup_profile_lib
  # POSIX 片段会让 fish / csh 启动直接报错，宁可不给也不能写坏
  run nsw_profile_for_shell fish Linux
  [ "$status" -ne 0 ]
  [ -z "$output" ]

  run nsw_profile_for_shell csh Linux
  [ "$status" -ne 0 ]
  [ -z "$output" ]
}

@test "manual steps for fish use fish syntax not posix sh" {
  setup_profile_lib
  run nsw_profile_manual_steps fish /opt/nsw
  [ "$status" -eq 0 ]
  [[ "$output" == *"set -gx NSW_DIR"* ]]
  [[ "$output" != *"[ -s "* ]]
}

@test "install.sh writes the integration block to the login shell's own file" {
  mock_platform Linux
  export NSW_LOGIN_SHELL=/bin/bash
  printf '# my bashrc\n' > "$HOME/.bashrc"
  printf '# my zshrc\n' > "$HOME/.zshrc"

  run bash "$NSW_TEST_ROOT/install.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"登录 shell"* ]]
  [[ "$output" == *"bash"* ]]

  # 写进 .bashrc
  run grep -c '# >>> nsw >>>' "$HOME/.bashrc"
  [ "$output" = "1" ]
  # 没有污染 .zshrc —— 那不是 bash 会读的文件
  run grep -c '# >>> nsw >>>' "$HOME/.zshrc"
  [ "$status" -ne 0 ]
}

@test "install.sh writes to .zshrc when zsh is the login shell" {
  mock_platform Linux
  export NSW_LOGIN_SHELL=/bin/zsh
  printf '# my zshrc\n' > "$HOME/.zshrc"
  printf '# my bashrc\n' > "$HOME/.bashrc"

  run bash "$NSW_TEST_ROOT/install.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"登录 shell"* ]]
  [[ "$output" == *"zsh"* ]]

  run grep -c '# >>> nsw >>>' "$HOME/.zshrc"
  [ "$output" = "1" ]
  run grep -c '# >>> nsw >>>' "$HOME/.bashrc"
  [ "$status" -ne 0 ]
}

@test "install.sh writes to .bash_profile for bash on macos" {
  mock_platform Darwin
  export NSW_LOGIN_SHELL=/bin/bash
  printf '# my bashrc\n' > "$HOME/.bashrc"

  run bash "$NSW_TEST_ROOT/install.sh"
  [ "$status" -eq 0 ]
  # macOS 的 Terminal 起登录 shell，只读 .bash_profile
  run grep -c '# >>> nsw >>>' "$HOME/.bash_profile"
  [ "$output" = "1" ]
  # .bashrc 不会被登录 shell 读，不该写
  run grep -c '# >>> nsw >>>' "$HOME/.bashrc"
  [ "$status" -ne 0 ]
}

@test "install.sh gives manual steps instead of writing broken syntax for fish" {
  mock_platform Linux
  export NSW_LOGIN_SHELL=/usr/bin/fish

  run bash "$NSW_TEST_ROOT/install.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"set -gx NSW_DIR"* ]]

  # 没有创建任何 fish 配置文件
  [ ! -f "$HOME/.config/fish/config.fish" ]
}

@test "uninstall.sh removes the block from the login shell's own file" {
  mock_platform Linux
  export NSW_LOGIN_SHELL=/bin/bash
  printf '# my bashrc\n' > "$HOME/.bashrc"
  printf '# my zshrc\n' > "$HOME/.zshrc"
  bash "$NSW_TEST_ROOT/install.sh" >/dev/null

  run bash "$NSW_TEST_ROOT/uninstall.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"已清理 $HOME/.bashrc"* ]]

  run grep -c '# >>> nsw >>>' "$HOME/.bashrc"
  [ "$status" -ne 0 ]
}
