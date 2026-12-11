#!/usr/bin/env bats
# 系统代理发现与端口探测（I4 / I5 的前置条件）

load helpers

@test "pac mode discovers host and port from system proxy" {
  # PAC 模式能从系统代理中发现 host:port（I4）
  proxy_up 51081
  nsw_run status
  [ "$status" -eq 0 ]
  [[ "$output" == *"127.0.0.1:51081"* ]]
  [[ "$output" == *"运行中"* ]]
}

@test "pac without listening port is detected as not running" {
  # PAC 存在但端口无监听时判定为未运行（I5 前置）
  proxy_down 51081
  nsw_run status
  [ "$status" -eq 0 ]
  [[ "$output" == *"未运行"* ]]
}

@test "explicit http proxy mode also discovers endpoint" {
  # 显式 HTTP 代理模式同样能发现端点
  cat > "$BATS_TEST_TMPDIR/http.txt" <<'EOF'
<dictionary> {
  HTTPEnable : 1
  HTTPPort : 7890
  HTTPProxy : 127.0.0.1
}
EOF
  export NSW_MOCK_SCUTIL="$BATS_TEST_TMPDIR/http.txt"
  export NSW_MOCK_NC_ALIVE=1
  nsw_run status
  [ "$status" -eq 0 ]
  [[ "$output" == *"127.0.0.1:7890"* ]]
}
