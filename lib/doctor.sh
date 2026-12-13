#!/usr/bin/env bash
# doctor：只查「配置冲突与残留」，不做全面体检。
# 每条检查都对应一个真实踩过的坑，命中即说明当前配置会让 nsw 的切换失效。

nsw_cmd_doctor() {
  local problems=0 rules proxy intent hp tool raw ch

  nsw_banner "nsw $NSW_VERSION" "配置检查"
  nsw_head "检查项"

  # 1. insteadOf 与 http.proxy 并存：insteadOf 抢先生效，代理形同虚设（坑 7 / I1）
  rules=$(nsw_adapter_git_has_mirror_rules && nsw_git --get-regexp '^url\..*\.insteadof$' 2>/dev/null)
  proxy=$(nsw_adapter_git_proxy_value)
  if [ -n "$rules" ] && [ -n "$proxy" ]; then
    nsw_warn "git 同时存在 insteadOf 规则与 http.proxy（规则会抢先匹配，代理失效）"
    printf '%s\n' "$rules" | sed 's/^/        /'
    problems=$((problems + 1))
  else
    nsw_ok "git 未出现 insteadOf 与 http.proxy 叠加"
  fi

  # 2. 死代理：端口不再监听却仍写着 http.proxy（坑 4 / I5）
  if [ -n "$proxy" ]; then
    hp=${proxy#*://}
    if nsw_probe_host_port "$hp"; then
      nsw_ok "git http.proxy $proxy 端口存活"
    else
      nsw_warn "git http.proxy $proxy 端口无响应（代理已重启或换节点）→ 执行 nsw use default"
      problems=$((problems + 1))
    fi
  else
    nsw_ok "git 未设置失效代理"
  fi

  # 3. HTTPS 被改写成 SSH：协议静默降级，直接绕过代理（坑 1）
  #    注意只能看 section 名（base 以 git@ 开头），不能看 insteadOf 的值——
  #    镜像规则的值本来就是 "git@github.com:"。
  #    必须排除 pushInsteadOf：它的 section 名同样是 url.git@github.com: 开头，
  #    但那条是坑 16 的产物（push 放行），不是协议降级，误报会让 doctor 永远红。
  if [ -n "$(nsw_git --name-only --get-regexp '^url\.git@github\.com:\.insteadof$' 2>/dev/null | head -1)" ]; then
    nsw_warn "存在把 HTTPS 改写成 SSH 的 insteadOf 规则（会让 git 绕过一切代理）"
    problems=$((problems + 1))
  else
    nsw_ok "无 HTTPS→SSH 改写残留"
  fi

  # 4. 传输调优参数缺失：代理下并发会导致 early EOF（坑 9 / 坑 10）
  if [ "$(nsw_adapter_git_detect)" = "off" ]; then
    nsw_ok "git 走直连，无需传输调优参数"
  elif [ "$(nsw_git --get http.maxRequests 2>/dev/null)" = "1" ] \
     && [ "$(nsw_git --get http.lowSpeedLimit 2>/dev/null)" = "0" ]; then
    nsw_ok "git 传输调优参数齐全（maxRequests=1 / lowSpeedLimit=0）"
  else
    nsw_warn "git 缺少传输调优参数，长连接可能 early EOF → 执行 nsw use default 补齐"
    problems=$((problems + 1))
  fi

  # 4.5 push 路径被镜像劫持：镜像不支持 push（坑 16）
  # insteadOf 对 fetch 与 push 同时生效，缺了 pushInsteadOf 时
  # git push 会被改写到镜像地址，表现为 "Repository not found"。
  if nsw_adapter_git_push_is_hijacked; then
    nsw_warn "git push 会被镜像规则劫持（镜像不支持推送）→ 执行 nsw use mirror 重新下发"
    problems=$((problems + 1))
  else
    nsw_ok "git push 走真实 GitHub（镜像不支持推送，已放行 push 路径）"
  fi

  # 5. 各工具「意图 vs 实际」漂移
  for tool in $NSW_TOOLS; do
    intent=$(nsw_config_tool_or_default "$tool")
    raw=$("nsw_adapter_${tool}_detect" 2>/dev/null)
    ch=${raw%%:*}
    if [ "$intent" = "auto" ]; then
      # auto 是「实测择优」，落到直连 / 镜像 / 代理都正常（由当下那次实测决定）
      nsw_ok "$tool 配置（auto，实测择优）与实际（${raw:-off}）一致"
    elif [ "$intent" = "off" ] && [ "$ch" != "off" ]; then
      nsw_warn "$tool 配置为直连但实际走的是 ${raw} → 执行 nsw use off $tool"
      problems=$((problems + 1))
    elif [ "$intent" = "mirror" ] && [ "$ch" != "mirror" ]; then
      nsw_warn "$tool 配置为 mirror 但实际未走镜像 → 执行 nsw use mirror $tool"
      problems=$((problems + 1))
    else
      nsw_ok "$tool 配置（${intent}）与实际（${raw:-off}）一致"
    fi
  done

  printf '\n'
  if [ "$problems" -gt 0 ]; then
    nsw_err "发现 $problems 个问题，建议执行 nsw use default 重新下发配置"
    return 1
  fi
  nsw_ok "未发现配置冲突"
  return 0
}
