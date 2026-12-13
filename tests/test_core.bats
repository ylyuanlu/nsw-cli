#!/usr/bin/env bats
# 核心层：通道状态机、按工具差异化、切换不变量

load helpers

@test "unknown channel is rejected with exit code 2" {
  # 未知通道被拒绝且退出码为 2
  nsw_run use 不存在的通道
  [ "$status" -eq 2 ]
  [[ "$output" == *"未知通道"* ]]
}

@test "use default resets per-tool factory policy" {
  # use default 回到出厂策略（git 实测择优 / npm 直连 / pip 实测择优）
  proxy_up 51081
  nsw_run use proxy
  # 测速走 mock：否则用例会真的去连网（结果随网络环境变化，用例就不确定了）
  curl_speed_mock \
    'https://github.com/*|200|279132|5.0|0' \
    '*ghproxy.imciel.com/*|200|279132|1.0|0' \
    'https://pypi.org/simple/*|200|538021|5.0|0' \
    '*pypi.tuna.tsinghua.edu.cn/*|200|391865|1.0|0'

  nsw_run use default
  [ "$status" -eq 0 ]

  # 常驻配置不写代理：git 落镜像改写规则，npm 回 off，pip 回 mirror
  run git config --global --get http.proxy
  [ "$status" -ne 0 ]

  # 正则要精确到 .insteadof 结尾：写成 'insteadof' 会连 pushInsteadOf 一起匹配
  run git config --global --get-regexp '^url\..*\.insteadof$'
  [ "$status" -eq 0 ]
  [[ "$output" == *"ghproxy.imciel.com"* ]]

  run npm config get proxy
  [ "$output" = "null" ]

  run pip3 config --user get global.index-url
  [ "$output" = "https://pypi.tuna.tsinghua.edu.cn/simple" ]
}

@test "use off clears all tool configurations" {
  # use off 清空全部工具配置（I1）
  proxy_up 51081
  nsw_run use proxy
  nsw_run use off
  [ "$status" -eq 0 ]

  run git config --global --get http.proxy
  [ "$status" -ne 0 ]

  run git config --global --get-regexp '^url\..*'
  [ "$status" -ne 0 ]

  run npm config get proxy
  [ "$output" = "null" ]

  run pip3 config --user get global.index-url
  [ "$status" -ne 0 ]
}

@test "status reports both intent and effective channel" {
  # status 同时反映意图与实际通道
  proxy_up 51081
  curl_speed_mock \
    'https://github.com/*|200|279132|5.0|0' \
    '*ghproxy.imciel.com/*|200|279132|1.0|0' \
    'https://pypi.org/simple/*|200|538021|5.0|0' \
    '*pypi.tuna.tsinghua.edu.cn/*|200|391865|1.0|0'

  nsw_run use default
  nsw_run status
  # 失败时把退出码与输出打出来：断言挂了却看不到实际输出，排查全靠猜
  if [ "$status" -ne 0 ]; then
    echo "nsw status 退出码=$status" >&2
    echo "--- 输出 ---" >&2
    printf '%s\n' "$output" >&2
    return 1
  fi
  [[ "$output" == *"git"* ]]
  [[ "$output" == *"mirror"* ]]
  [[ "$output" == *"npm"* ]]
  [[ "$output" == *"off"* ]]
  [[ "$output" == *"pip"* ]]
  # auto 通道标出「实测择优」
  [[ "$output" == *"实测择优"* ]]
}

@test "status stops reporting proxy as available after shutdown" {
  # 代理被关掉后 status 不再把 proxy 报成可用（配置与实际脱节）
  proxy_up 51081
  nsw_run use proxy               # 写入 http.proxy

  # 代理客户端退出：PAC 消失、端口也不再监听，但 gitconfig 里仍写着 proxy
  proxy_down 51081
  nsw_run status
  [ "$status" -eq 0 ]
  [[ "$output" == *"proxy!"* ]]
  [[ "$output" == *"端口无响应"* ]]
  [[ "$output" == *"nsw use default"* ]]
}

@test "nsw clone picks route once regardless of channel config" {
  # nsw clone 一次性自动选路，不受通道配置影响
  proxy_up 51081
  nsw_run use off git           # 配置成直连也不影响 clone 的选路
  curl_speed_mock \
    'https://github.com/*|200|279132|5.0|0' \
    '*ghproxy.imciel.com/*|200|279132|1.0|0' \
    'proxy|200|279132|0.5|0'

  git init -q --bare "$BATS_TEST_TMPDIR/src.git"
  run "$(nsw_bin)" clone "file://$BATS_TEST_TMPDIR/src.git" "$BATS_TEST_TMPDIR/dst"
  [ "$status" -eq 0 ]
  [[ "$output" == *"代理"* ]]
  [ -d "$BATS_TEST_TMPDIR/dst/.git" ]
}

@test "nsw clone uses a working route when proxy is down" {
  # 代理未运行时 nsw clone 仍要选到一条能走的路
  proxy_down 51081
  curl_speed_mock \
    'https://github.com/*|200|279132|5.0|0' \
    '*ghproxy.imciel.com/*|200|279132|1.0|0'

  git init -q --bare "$BATS_TEST_TMPDIR/src.git"
  run "$(nsw_bin)" clone "file://$BATS_TEST_TMPDIR/src.git" "$BATS_TEST_TMPDIR/dst"
  [ "$status" -eq 0 ]
  [[ "$output" == *"镜像"* ]]
}

@test "clone clears leftover proxy settings" {
  # 克隆时显式清空残留代理（避免被已关闭的代理带走）
  proxy_up 51081
  nsw_run use proxy            # 写入 http.proxy，随后代理退出，配置残留
  proxy_down 51081             # 代理退出，但 gitconfig 里还留着 http.proxy
  curl_speed_mock \
    'https://github.com/*|200|279132|5.0|0' \
    '*ghproxy.imciel.com/*|200|279132|1.0|0'

  git init -q --bare "$BATS_TEST_TMPDIR/src.git"

  # 用 shim 记录 git 的完整参数，验证克隆时确实传了 -c http.proxy=
  real_git=$(command -v git)
  cat > "$MOCKBIN/git" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >> "$BATS_TEST_TMPDIR/git-args"
exec "$real_git" "\$@"
EOF
  chmod +x "$MOCKBIN/git"

  run "$(nsw_bin)" clone "file://$BATS_TEST_TMPDIR/src.git" "$BATS_TEST_TMPDIR/dst"
  [ "$status" -eq 0 ]

  run grep -c 'http.proxy=' "$BATS_TEST_TMPDIR/git-args"
  [ "$status" -eq 0 ]
  [ "$output" -ge 1 ]
}

@test "bench returns 0 when some routes are unavailable" {
  # bench 在部分路线不可用时返回 0（代理关闭属正常状态）
  proxy_down 51081
  curl_speed_mock 'https://github.com/*|200|279132|1.0|0'

  nsw_run bench
  [ "$status" -eq 0 ]
  [[ "$output" == *"条路线可用"* ]]
}

@test "bench returns 1 when all routes are unavailable" {
  # bench 在所有路线都不可用时返回 1
  proxy_down 51081
  curl_speed_mock '*|000|0|10|28'

  nsw_run bench
  [ "$status" -eq 1 ]
  [[ "$output" == *"全部不可用"* ]]
}

@test "doctor reports conflict when insteadOf and http.proxy coexist" {
  # doctor 在 insteadOf 与 http.proxy 并存时报冲突（I1）
  proxy_up 51081
  nsw_run use mirror ghproxy.net git
  git config --global http.proxy http://127.0.0.1:51081

  nsw_run doctor
  [ "$status" -eq 1 ]
  [[ "$output" == *"insteadOf 规则与 http.proxy"* ]]
}

@test "doctor passes when configuration is consistent" {
  # doctor 在配置一致时通过
  proxy_up 51081
  curl_speed_mock \
    'https://github.com/*|200|279132|5.0|0' \
    '*ghproxy.imciel.com/*|200|279132|1.0|0' \
    'https://pypi.org/simple/*|200|538021|5.0|0' \
    '*pypi.tuna.tsinghua.edu.cn/*|200|391865|1.0|0'

  nsw_run use default

  nsw_run doctor
  [ "$status" -eq 0 ]
  [[ "$output" == *"未发现配置冲突"* ]]
}
