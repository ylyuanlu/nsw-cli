#!/usr/bin/env bats
# git 适配器回归用例 —— 覆盖 I1 / I2 / I3 / I5 / I6 / 坑 16
# 每条都来自一次真实踩坑（docs/pitfalls.md）

load helpers

@test "both insteadOf rules for the same base are kept" {
  # 同一 base 的两条 insteadOf 都能保留（I3 坑 6）
  proxy_up 51081
  nsw_run use mirror ghproxy.net git
  [ "$status" -eq 0 ]

  run git config --global --get-all 'url.https://ghproxy.net/https://github.com/.insteadOf'
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 2 ]
  [ "${lines[0]}" = "https://github.com/" ]
  [ "${lines[1]}" = "git@github.com:" ]
}

@test "base without suffix does not pollute the url" {
  # base 不带任何后缀，URL 不被污染（I2 坑 5）
  proxy_up 51081
  nsw_run use mirror ghproxy.net git

  run git ls-remote --get-url https://github.com/octocat/Hello-World
  [ "$output" = "https://ghproxy.net/https://github.com/octocat/Hello-World" ]
}

@test "git and https inputs both rewrite to the same mirror" {
  # git@ 与 https:// 两种输入都被改写到同一镜像（I3 坑 6）
  proxy_up 51081
  nsw_run use mirror ghproxy.net git

  run git ls-remote --get-url git@github.com:octocat/Hello-World
  [ "$output" = "https://ghproxy.net/https://github.com/octocat/Hello-World" ]

  run git ls-remote --get-url https://github.com/octocat/Hello-World
  [ "$output" = "https://ghproxy.net/https://github.com/octocat/Hello-World" ]
}

@test "switching channel fully clears rules of the other channel" {
  # 切换通道后另一通道的规则完全清除（I1 坑 7）
  proxy_up 51081
  nsw_run use mirror ghproxy.net git
  nsw_run use proxy git
  [ "$status" -eq 0 ]

  run git config --global --get-regexp '^url\..*\.insteadof$'
  [ "$status" -ne 0 ]
  [ -z "$output" ]

  run git config --global --get http.proxy
  [ "$output" = "http://127.0.0.1:51081" ]
}

@test "no proxy is set when the proxy cannot be detected" {
  # 探测不到代理时绝不设置代理（I5 坑 4）
  proxy_down 51081
  nsw_run use proxy git
  [ "$status" -eq 0 ]
  [[ "$output" == *"未设置任何代理"* ]]

  run git config --global --get http.proxy
  [ "$status" -ne 0 ]
}

@test "changed proxy port is rediscovered automatically" {
  # 代理端口变化后能自动重新发现（I4 坑 3）
  proxy_up 51081
  nsw_run use proxy git
  run git config --global --get http.proxy
  [ "$output" = "http://127.0.0.1:51081" ]

  proxy_up 51099
  nsw_run use proxy git
  run git config --global --get http.proxy
  [ "$output" = "http://127.0.0.1:51099" ]
}

@test "legacy insteadOf rules are cleaned up" {
  # 遗留的旧格式 insteadOf 规则能被清理（I6 坑 8）
  # 旧实现留下的两类历史配置：带数字后缀的 base、HTTPS→SSH 改写
  git config --global 'url.https://ghproxy.net/https://github.com/1.insteadOf' 'https://github.com/'
  git config --global 'url.git@github.com:.insteadOf' 'https://github.com/'

  proxy_up 51081
  nsw_run use off git
  [ "$status" -eq 0 ]

  run git config --global --get-regexp '^url\..*\.insteadof$'
  [ "$status" -ne 0 ]
  [ -z "$output" ]
}

@test "auto falls back to a working route when proxy is unavailable" {
  # 代理不可用时 auto 自动降级（I5 坑 4）
  proxy_down 51081
  curl_speed_mock \
    'https://github.com/*|200|279132|5.0|0' \
    '*ghproxy.imciel.com/*|200|279132|1.0|0'

  nsw_run use auto git
  [ "$status" -eq 0 ]

  run git config --global --get http.proxy
  [ "$status" -ne 0 ]

  run git config --global --get-regexp '^url\..*\.insteadof$'
  [ "$status" -eq 0 ]
  [[ "$output" == *"ghproxy.imciel.com"* ]]
}

@test "auto picks proxy when it is the fastest measured route" {
  # 代理实测最快时 auto 选代理（代理也是一条真实可走的路）
  proxy_up 51081
  curl_speed_mock \
    'https://github.com/*|200|279132|5.0|0' \
    '*ghproxy.imciel.com/*|200|279132|3.0|0' \
    'proxy|200|279132|1.0|0'

  nsw_run use auto git
  [ "$status" -eq 0 ]

  run git config --global --get http.proxy
  [ "$output" = "http://127.0.0.1:51081" ]

  run git config --global --get-regexp '^url\..*\.insteadof$'
  [ "$status" -ne 0 ]
}

@test "proxy channel adds transport tuning parameters" {
  # proxy 通道补齐传输调优参数（坑 9 / 坑 10）
  proxy_up 51081
  nsw_run use proxy git

  run git config --global --get http.maxRequests
  [ "$output" = "1" ]
  run git config --global --get http.lowSpeedLimit
  [ "$output" = "0" ]
  run git config --global --get http.lowSpeedTime
  [ "$output" = "999999" ]
}

@test "mirror channel lets fetch go to mirror but push go to github" {
  # 镜像通道：fetch 走镜像，push 走真实 GitHub（坑 16）
  # 镜像不支持 push，push 被改写到镜像会报 Repository not found
  proxy_up 51081
  nsw_run use mirror ghproxy.net git
  [ "$status" -eq 0 ]

  git init -q "$BATS_TEST_TMPDIR/repo"
  cd "$BATS_TEST_TMPDIR/repo"
  git remote add origin https://github.com/owner/repo.git

  run git remote get-url origin
  [ "$output" = "https://ghproxy.net/https://github.com/owner/repo.git" ]

  run git remote get-url --push origin
  [ "$output" = "https://github.com/owner/repo.git" ]
}

@test "mirror channel also lets ssh push go to github" {
  # ssh 形式的 push 也必须放行（坑 16）
  # 只写 https 那条 pushInsteadOf 时，git@github.com: 仍会被劫持到镜像
  proxy_up 51081
  nsw_run use mirror ghproxy.net git

  git init -q "$BATS_TEST_TMPDIR/repo-ssh"
  cd "$BATS_TEST_TMPDIR/repo-ssh"
  git remote add origin git@github.com:owner/repo.git

  run git remote get-url --push origin
  [ "$output" = "git@github.com:owner/repo.git" ]
}

@test "pushinsteadof rules are removed when switching to another channel" {
  # 切换通道时 pushInsteadOf 也要清掉（否则会挡住新规则）
  proxy_up 51081
  nsw_run use mirror ghproxy.net git
  nsw_run use proxy git
  [ "$status" -eq 0 ]

  run git config --global --get-regexp '^url\..*\.pushinsteadof$'
  [ "$status" -ne 0 ]
  [ -z "$output" ]
}

@test "doctor reports when push is hijacked by mirror rules" {
  # 镜像规则存在但缺少 pushInsteadOf 时，doctor 要报出来（坑 16）
  proxy_up 51081
  nsw_run use mirror ghproxy.net git

  # 手工删掉 pushInsteadOf，模拟旧版本留下的配置
  git config --global --unset-all 'url.https://github.com/.pushInsteadOf'
  git config --global --unset-all 'url.git@github.com:.pushInsteadOf'

  nsw_run doctor
  [ "$status" -eq 1 ]
  [[ "$output" == *"push 会被镜像规则劫持"* ]]
}

@test "doctor passes when push is not hijacked" {
  # 正常镜像配置下 doctor 不该报 push 问题
  proxy_up 51081
  curl_speed_mock \
    'https://github.com/*|200|279132|5.0|0' \
    '*ghproxy.imciel.com/*|200|279132|1.0|0' \
    'https://pypi.org/simple/*|200|538021|5.0|0' \
    '*pypi.tuna.tsinghua.edu.cn/*|200|391865|1.0|0'

  nsw_run use default
  [ "$status" -eq 0 ]

  nsw_run doctor
  [ "$status" -eq 0 ]
  [[ "$output" == *"push 走真实 GitHub"* ]]
}
