#!/usr/bin/env bash
# pip 适配器：pip config --user proxy + index-url
# 与 npm 结论相反（坑 14）：pypi 官方源慢，清华镜像快 5 倍，因此默认通道是 mirror。
# 用 `pip config --user` 而不是直接编辑文件：pip 自己决定配置文件位置（macOS 上曾有多套路径）。

nsw_pip_cmd() {
  if command -v pip3 >/dev/null 2>&1; then
    printf 'pip3\n'
  elif command -v pip >/dev/null 2>&1; then
    printf 'pip\n'
  else
    return 1
  fi
}

nsw_npip() { "$(nsw_pip_cmd)" config --user "$@"; }

nsw_adapter_pip_clean() {
  nsw_npip unset global.proxy     >/dev/null 2>&1 || true
  nsw_npip unset global.index-url >/dev/null 2>&1 || true
}

nsw_adapter_pip_apply_proxy() {
  local url=$1
  nsw_npip unset global.index-url >/dev/null 2>&1 || true
  nsw_npip set global.proxy "$url" >/dev/null 2>&1
}

nsw_adapter_pip_apply_mirror() {
  local name=$1 base
  base=$(nsw_mirror_base pypi "$name") || return 1
  nsw_npip unset global.proxy >/dev/null 2>&1 || true
  nsw_npip set global.index-url "$base" >/dev/null 2>&1
}

nsw_adapter_pip_detect() {
  local idx proxy name base
  idx=$(nsw_npip get global.index-url 2>/dev/null)
  proxy=$(nsw_npip get global.proxy 2>/dev/null)

  if [ -n "$idx" ]; then
    while IFS='|' read -r name base; do
      [ -n "$name" ] || continue
      if [ "${base%/}" = "${idx%/}" ]; then
        printf 'mirror:%s\n' "$name"
        return 0
      fi
    done <<EOF
$(nsw_mirror_lines pypi | cut -d'|' -f1,2)
EOF
    printf 'mirror:%s\n' "$idx"
    return 0
  fi

  if [ -n "$proxy" ]; then
    printf 'proxy\n'
  else
    printf 'off\n'
  fi
}

nsw_adapter_pip_verify() {
  local ch url proxy
  ch=$(nsw_adapter_pip_detect)
  case $ch in
    mirror:*) url="$(nsw_mirror_base pypi "${ch#mirror:}")/requests/" ;;
    *)        url='https://pypi.org/simple/requests/' ;;
  esac
  case $ch in
    proxy) proxy=$(nsw_npip get global.proxy 2>/dev/null) ;;
    *)     proxy="" ;;
  esac
  nsw_http_probe "$url" "$proxy"
}

# pip 配置文件候选路径（install/uninstall 备份用）
nsw_pip_config_paths() {
  printf '%s\n' "${XDG_CONFIG_HOME:-$HOME/.config}/pip/pip.conf"
  printf '%s\n' "$HOME/Library/Application Support/pip/pip.conf"
  printf '%s\n' "$HOME/.pip/pip.conf"
}
