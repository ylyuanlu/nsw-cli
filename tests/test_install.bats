#!/usr/bin/env bats
# 安装器：只读预检不改文件、重复执行幂等、不污染父 shell

load helpers

# 集成块写进哪个文件取决于登录 shell，而这个用例要跨 macOS / Linux 稳定，
# 所以显式指定登录 shell，不依赖 CI runner 的默认 shell。
# 用例里写 .zshrc 还是 .bashrc 由它决定。
export NSW_LOGIN_SHELL=/bin/zsh

@test "install.sh --check does not modify any file" {
  # install.sh --check 不修改任何文件
  printf '# my zshrc\n' > "$HOME/.zshrc"
  printf '[user]\n\tname = test\n' > "$HOME/.gitconfig"
  before=$(find "$HOME" -type f -exec shasum {} + | sort)

  run bash "$NSW_TEST_ROOT/install.sh" --check
  [ "$status" -eq 0 ]

  after=$(find "$HOME" -type f -exec shasum {} + | sort)
  [ "$before" = "$after" ]
  # 预检模式下计划中的动作用 ○ 标记
  [[ "$output" == *"○"* ]]
}

@test "install.sh is idempotent and does not rewrite profile" {
  # install.sh 幂等：重复执行不重复写 profile
  printf '# my zshrc\n' > "$HOME/.zshrc"

  run bash "$NSW_TEST_ROOT/install.sh"
  [ "$status" -eq 0 ]
  run bash "$NSW_TEST_ROOT/install.sh"
  [ "$status" -eq 0 ]

  run grep -c '# >>> nsw >>>' "$HOME/.zshrc"
  [ "$output" = "1" ]

  [ -L "$HOME/.local/bin/nsw" ]
  [ -f "$HOME/.config/nsw/config.ini" ]
}

@test "install.sh backs up the config it is about to modify" {
  # install.sh 备份了将被修改的配置
  printf '[user]\n\tname = test\n' > "$HOME/.gitconfig"

  run bash "$NSW_TEST_ROOT/install.sh"
  [ "$status" -eq 0 ]

  run bash -c "ls -A $HOME/.config/nsw/backup/*/ | head -3"
  [ "$status" -eq 0 ]
  [[ "$output" == *"gitconfig"* ]]
}

@test "uninstall.sh removes the symlink and the profile block" {
  # uninstall.sh 移除软链与 profile 集成块
  printf '# my zshrc\n' > "$HOME/.zshrc"
  printf '# my bashrc\n' > "$HOME/.bashrc"
  bash "$NSW_TEST_ROOT/install.sh" >/dev/null

  run bash "$NSW_TEST_ROOT/uninstall.sh"
  [ "$status" -eq 0 ]

  [ ! -L "$HOME/.local/bin/nsw" ]
  run grep -c '# >>> nsw >>>' "$HOME/.zshrc"
  [ "$status" -ne 0 ]
}

@test "install.sh rejects piped execution with actionable hint" {
  # install.sh 拒绝管道执行并给出可操作提示
  # 管道执行时 BASH_SOURCE 为空数组，旧版会报 "unbound variable"（bash 4.4+）
  # 或被误判成 source（bash 3.2）。两种情况都应改为明确提示。
  run bash -c "cat '$NSW_TEST_ROOT/install.sh' | bash"
  [ "$status" -eq 1 ]
  [[ "$output" == *"不支持管道安装"* ]]
  [[ "$output" != *"unbound variable"* ]]
}

@test "uninstall.sh rejects piped execution" {
  # uninstall.sh 拒绝管道执行
  run bash -c "cat '$NSW_TEST_ROOT/uninstall.sh' | bash"
  [ "$status" -eq 1 ]
  [[ "$output" == *"不支持管道执行"* ]]
  [[ "$output" != *"unbound variable"* ]]
}

@test "install.sh still finds the repo root when called elsewhere" {
  # install.sh 从其它目录调用时仍能定位仓库根
  # 仓库根由 BASH_SOURCE[0] 推导，不受调用方 cwd 影响。
  # 断言输出里的「源目录」等于仓库的物理路径（pwd -P），而不是调用方 cwd。
  mkdir -p "$BATS_TEST_TMPDIR/elsewhere"
  cd "$BATS_TEST_TMPDIR/elsewhere"
  expected_root=$(cd "$NSW_TEST_ROOT" && pwd -P)

  run bash "$NSW_TEST_ROOT/install.sh" --check
  [ "$status" -eq 0 ]
  [[ "$output" == *"$expected_root"* ]]
  [[ "$output" != *"$BATS_TEST_TMPDIR/elsewhere"* ]]
}
