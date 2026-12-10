#!/usr/bin/env bats
# 安装器：只读预检不改文件、重复执行幂等、不污染父 shell

load helpers

@test "install.sh --check 不修改任何文件" {
  printf '# my zshrc\n' > "$HOME/.zshrc"
  printf '[user]\n\tname = test\n' > "$HOME/.gitconfig"
  before=$(find "$HOME" -type f -exec shasum {} + | sort)

  run bash "$NSW_TEST_ROOT/install.sh" --check
  [ "$status" -eq 0 ]

  after=$(find "$HOME" -type f -exec shasum {} + | sort)
  [ "$before" = "$after" ]
  [[ "$output" == *"[预检]"* ]]
}

@test "install.sh 幂等：重复执行不重复写 profile" {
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

@test "install.sh 备份了将被修改的配置" {
  printf '[user]\n\tname = test\n' > "$HOME/.gitconfig"

  run bash "$NSW_TEST_ROOT/install.sh"
  [ "$status" -eq 0 ]

  run bash -c "ls -A $HOME/.config/nsw/backup/*/ | head -3"
  [ "$status" -eq 0 ]
  [[ "$output" == *"gitconfig"* ]]
}

@test "uninstall.sh 移除软链与 profile 集成块" {
  printf '# my zshrc\n' > "$HOME/.zshrc"
  bash "$NSW_TEST_ROOT/install.sh" >/dev/null

  run bash "$NSW_TEST_ROOT/uninstall.sh"
  [ "$status" -eq 0 ]

  [ ! -L "$HOME/.local/bin/nsw" ]
  run grep -c '# >>> nsw >>>' "$HOME/.zshrc"
  [ "$status" -ne 0 ]
}
