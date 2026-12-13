#!/usr/bin/env bats
# 选路层：实测择优（而不是按 mirrors.conf 的清单顺序选）
#
# 这组用例锁定的核心不变量：
#   选谁由**当下这一次实测的速度**决定，清单里的优先级不参与决策。
# 背景见 docs/pitfalls.md 坑 21：按清单顺序选 = 把用户从 282KB/s 送到 25KB/s。

load helpers

# 载入核心库（bin/nsw 会加载，这里为了直接调用内部函数）
load_libs() {
  export NSW_ROOT="$NSW_TEST_ROOT"
  # shellcheck disable=SC1091
  . "$NSW_TEST_ROOT/lib/ui.sh"
  # shellcheck disable=SC1091
  . "$NSW_TEST_ROOT/lib/config.sh"
  # shellcheck disable=SC1091
  . "$NSW_TEST_ROOT/lib/detect.sh"
  # shellcheck disable=SC1091
  . "$NSW_TEST_ROOT/lib/route.sh"
}

# imciel 最快（1 秒），直连次之（5 秒），ghproxy.net 最慢（9 秒，清单第一顺位）
mock_speeds() {
  curl_speed_mock \
    'https://github.com/*|200|279132|5.0|0' \
    '*ghproxy.imciel.com/*|200|279132|1.0|0' \
    '*ghproxy.net/*|200|279132|9.0|0'
}

@test "route candidates include direct and every mirror" {
  # 候选清单里直连与各镜像都在 —— 直连也必须是候选，
  # 否则「直连比所有镜像都快」这种情况会被误判成「必须用镜像」
  load_libs
  run nsw_route_candidates github
  [ "$status" -eq 0 ]
  [[ "$output" == *"github|direct|直连|"* ]]
  [[ "$output" == *"github|mirror|ghproxy.net|"* ]]
}

@test "probe path is appended to both direct origin and mirror base" {
  # 直连与镜像必须指向同一个资源：探测路径相对家族根，两边都要能拼
  load_libs
  run nsw_route_candidates pypi
  [ "$status" -eq 0 ]
  [[ "$output" == *"https://pypi.org/simple/setuptools/"* ]]
  [[ "$output" == *"https://pypi.tuna.tsinghua.edu.cn/simple/setuptools/"* ]]
}

@test "pick chooses the fastest measured route, not the first in the list" {
  # 清单第一顺位是 ghproxy.net，但它实测最慢 → 不能选它
  load_libs
  mock_speeds

  nsw_route_measure github
  run nsw_route_pick github mirror
  [ "$status" -eq 0 ]
  [[ "$output" == *"ghproxy.imciel.com"* ]]
  [[ "$output" != *"ghproxy.net"* ]]
}

@test "pick prefers direct when direct is the fastest" {
  # 直连最快时选直连（选直连 = 什么都不写 = 最稳）
  load_libs
  curl_speed_mock \
    'https://github.com/*|200|279132|0.5|0' \
    '*ghproxy.imciel.com/*|200|279132|3.0|0'

  nsw_route_measure github
  run nsw_route_pick github direct mirror
  [ "$status" -eq 0 ]
  [[ "$output" == *"direct"* ]]
}

@test "pick excludes routes that transferred nothing" {
  # 超时且一个字节都没拿到 → 不可用，不能被选中
  load_libs
  curl_speed_mock \
    'https://github.com/*|000|0|10|28' \
    '*ghproxy.imciel.com/*|200|279132|3.0|0'

  nsw_route_measure github
  run nsw_route_pick github direct mirror
  [ "$status" -eq 0 ]
  [[ "$output" == *"ghproxy.imciel.com"* ]]
  [[ "$output" != *"direct"* ]]
}

@test "pick prefers complete transfers over truncated ones at the same speed" {
  # 同样速度下，完整传完的优先 —— 传不完的克隆大仓库会 early EOF
  load_libs
  curl_speed_mock \
    'https://github.com/*|200|279132|3.0|18' \
    '*ghproxy.imciel.com/*|200|279132|3.0|0'

  nsw_route_measure github
  run nsw_route_pick github direct mirror
  [ "$status" -eq 0 ]
  [[ "$output" == *"ghproxy.imciel.com"* ]]
  [[ "$output" != *"direct"* ]]
}

@test "pick ignores kind filters that are not allowed" {
  # 指定只选镜像时，直连不能被选中
  load_libs
  curl_speed_mock \
    'https://github.com/*|200|279132|0.5|0' \
    '*ghproxy.imciel.com/*|200|279132|3.0|0'

  nsw_route_measure github
  run nsw_route_pick github mirror
  [ "$status" -eq 0 ]
  [[ "$output" == *"ghproxy.imciel.com"* ]]
  [[ "$output" != *"direct"* ]]
}

@test "pick fails when no route is usable" {
  # 全灭时返回非 0，调用方据此走降级路径
  load_libs
  curl_speed_mock 'https://github.com/*|000|0|10|28'

  nsw_route_measure github || true
  run nsw_route_pick github direct mirror
  [ "$status" -ne 0 ]
}

@test "use default writes the fastest measured mirror, not the first in the list" {
  # 端到端：use default 落到实测最快的镜像上（imciel），而不是清单第一顺位（net）
  mock_speeds

  nsw_run use default git
  [ "$status" -eq 0 ]
  [[ "$output" == *"ghproxy.imciel.com"* ]]

  run git config --global --get-regexp '^url\..*\.insteadof$'
  [ "$status" -eq 0 ]
  [[ "$output" == *"ghproxy.imciel.com"* ]]
  [[ "$output" != *"ghproxy.net"* ]]
}

@test "use default writes nothing when direct is the fastest" {
  # 直连最快 → 什么都不写，git 保持原生行为
  curl_speed_mock \
    'https://github.com/*|200|279132|0.5|0' \
    '*ghproxy.imciel.com/*|200|279132|3.0|0'

  nsw_run use default git
  [ "$status" -eq 0 ]

  run git config --global --get-regexp '^url\.'
  [ "$status" -ne 0 ]
}

@test "bench reports measured speed and marks the fastest" {
  # bench 输出实测速度，并标出最快的那个
  mock_speeds

  nsw_run bench
  [ "$status" -eq 0 ]
  [[ "$output" == *"速度 KB/s"* ]]
  [[ "$output" == *"最快"* ]]
  [[ "$output" == *"ghproxy.imciel.com"* ]]
}

@test "bench marks unusable routes instead of counting them as available" {
  # 超时的路线要标出来，不能算成「可用」
  curl_speed_mock \
    'https://github.com/*|200|279132|1.0|0' \
    '*ghfast.top/*|000|0|10|28'

  nsw_run bench
  [ "$status" -eq 0 ]
  [[ "$output" == *"超时"* ]]
  [[ "$output" == *"条路线可用"* ]]
}
