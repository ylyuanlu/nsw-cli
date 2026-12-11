#!/usr/bin/env bats
# pip 适配器：index-url 与 proxy 切换（坑 14）

load helpers

@test "pip mirror rewrites index-url and off clears it" {
  # pip 切 mirror 后 index-url 改写，切 off 后清除
  proxy_up 51081
  nsw_run use mirror tuna pip
  [ "$status" -eq 0 ]

  run pip3 config --user get global.index-url
  [ "$status" -eq 0 ]
  [ "$output" = "https://pypi.tuna.tsinghua.edu.cn/simple" ]

  nsw_run use off pip
  [ "$status" -eq 0 ]

  run pip3 config --user get global.index-url
  [ "$status" -ne 0 ]
}

@test "pip proxy writes global.proxy and removes index-url" {
  # pip 切 proxy 时写入 global.proxy 并移除 index-url
  proxy_up 51081
  nsw_run use proxy pip
  [ "$status" -eq 0 ]

  run pip3 config --user get global.proxy
  [ "$status" -eq 0 ]
  [ "$output" = "http://127.0.0.1:51081" ]

  run pip3 config --user get global.index-url
  [ "$status" -ne 0 ]
}
