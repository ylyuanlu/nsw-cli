#!/usr/bin/env bash
# git 适配器：http.proxy + url.<base>.insteadOf
# 全部踩坑见 docs/pitfalls.md（坑 1/2/3/4/5/6/7/8/9/10）
#
# 契约: clean / apply_proxy / apply_mirror / detect

nsw_git() { git config --global "$@"; }

# 传输调优参数。early EOF 由并发引起，与通道无关，因此代理与镜像两条通道都写。
nsw_adapter_git__apply_tuning() {
  nsw_git http.maxRequests 1                  # 坑 9：并发导致 early EOF
  nsw_git http.postBuffer 4294967296
  nsw_git http.lowSpeedLimit 0                # 坑 10：避免慢速被判失败
  nsw_git http.lowSpeedTime 999999
}

# I1：清空本适配器可能写入的一切（含其它通道的规则）
nsw_adapter_git_clean() {
  local k
  nsw_git --unset http.proxy   >/dev/null 2>&1 || true
  nsw_git --unset https.proxy  >/dev/null 2>&1 || true
  for k in http.maxrequests http.postbuffer http.lowspeedlimit http.lowspeedtime; do
    nsw_git --unset "$k" >/dev/null 2>&1 || true
  done
  nsw_adapter_git__clear_url_rules
}

# I6：清理任意历史格式的 insteadOf 规则。
# 不能用 --unset-regexp：git 2.39 对含 "/" 的 section 名匹配不可靠（坑 8）。
nsw_adapter_git__clear_url_rules() {
  local k
  for k in $(nsw_git --name-only --get-regexp '^url\..*\.insteadof$' 2>/dev/null); do
    nsw_git --unset-all "${k%% *}" >/dev/null 2>&1 || true
  done
  for k in $(nsw_git --name-only --get-regexp '^url\..*' 2>/dev/null \
             | sed 's/\.[^.]*$//' | sort -u); do
    nsw_git --remove-section "${k%% *}" >/dev/null 2>&1 || true
  done
}

# 代理通道：显式写入 http.proxy（命令行工具不读 PAC，见坑 2）
# I4：传入的 URL 由 core 在运行时探测得到，适配器不假设端口
nsw_adapter_git_apply_proxy() {
  local url=$1
  nsw_git --unset https.proxy >/dev/null 2>&1 || true
  nsw_git http.proxy "$url"
  nsw_adapter_git__apply_tuning
}

# 镜像通道
nsw_adapter_git_apply_mirror() {
  local name=$1 base
  base=$(nsw_mirror_base github "$name") || return 1
  # I2：base 就是 URL 前缀，只允许以 "/" 结尾，不得附加任何数字/字符
  case $base in
    */) ;;
    *) base="$base/" ;;
  esac
  # I3：同一 base 的两条规则用 --add 累积为多值（拆成两个 section 会互相覆盖）
  nsw_git --add "url.${base}.insteadOf" "https://github.com/"
  nsw_git --add "url.${base}.insteadOf" "git@github.com:"
  nsw_adapter_git__apply_tuning
}

# 当前生效通道: proxy | mirror:<name> | off
# insteadOf 优先于 http.proxy，因此先看规则（坑 7）
nsw_adapter_git_detect() {
  local key base name
  key=$(nsw_git --name-only --get-regexp '^url\..*\.insteadof$' 2>/dev/null | head -1)
  if [ -n "$key" ]; then
    base=${key#url.}
    base=${base%.insteadOf}
    base=${base%.insteadof}
    name=$(nsw_git__mirror_name_of "$base")
    printf 'mirror:%s\n' "${name:-$base}"
    return 0
  fi
  if [ -n "$(nsw_git --get http.proxy 2>/dev/null)" ]; then
    printf 'proxy\n'
    return 0
  fi
  printf 'off\n'
}

# 由 base 反查镜像名
nsw_git__mirror_name_of() {
  local base=$1 name b
  while read -r name b; do
    [ -n "$name" ] || continue
    case $b in */) b=${b%/} ;; esac
    case $base in */) base=${base%/} ;; esac
    if [ "$base" = "$b" ]; then
      printf '%s\n' "$name"
      return 0
    fi
  done <<EOF
$(nsw_mirror_lines github | cut -d'|' -f1,2 | sed 's/|/ /')
EOF
  return 1
}

# 是否已有镜像改写规则（doctor 的冲突检查用）
nsw_adapter_git_has_mirror_rules() {
  [ -n "$(nsw_git --name-only --get-regexp '^url\..*\.insteadof$' 2>/dev/null | head -1)" ]
}

# 实际连通性验证（nsw test git）：按当前通道探测 git 的 smart-http 端点
nsw_adapter_git_verify() {
  local ch probe_url proxy n
  ch=$(nsw_adapter_git_detect)
  case $ch in
    mirror:*)
      n=$(nsw_mirror_base github "${ch#mirror:}") || return 1
      probe_url="${n}octocat/Hello-World.git/info/refs?service=git-upload-pack"
      nsw_http_probe "$probe_url" ;;
    proxy)
      probe_url='https://github.com/octocat/Hello-World.git/info/refs?service=git-upload-pack'
      proxy=$(nsw_proxy_http_url) || return 1
      nsw_http_probe "$probe_url" "$proxy" ;;
    *)
      probe_url='https://github.com/octocat/Hello-World.git/info/refs?service=git-upload-pack'
      nsw_http_probe "$probe_url" ;;
  esac
}

# 当前 http.proxy 的值（doctor / status 展示用）
nsw_adapter_git_proxy_value() { nsw_git --get http.proxy 2>/dev/null; }
