#!/usr/bin/env bats
# npm 适配器：代理与 registry 切换（坑 12 / 坑 13）

load helpers

@test "npm mirror rewrites registry and off restores it" {
  # npm 切 mirror 后 registry 改写，切 off 后可还原
  proxy_up 51081
  nsw_run use mirror npmmirror npm
  [ "$status" -eq 0 ]

  run npm config get registry
  [ "${output%/}" = "https://registry.npmmirror.com" ]

  nsw_run use off npm
  [ "$status" -eq 0 ]

  run npm config get registry
  [ "${output%/}" = "https://registry.npmjs.org" ]
}

@test "npm proxy writes both proxy and https-proxy" {
  # npm 切 proxy 时同时写入 proxy 与 https-proxy（坑 13）
  proxy_up 51081
  nsw_run use proxy npm
  [ "$status" -eq 0 ]

  run npm config get proxy
  [ "$output" = "http://127.0.0.1:51081" ]

  run npm config get https-proxy
  [ "$output" = "http://127.0.0.1:51081" ]
}
