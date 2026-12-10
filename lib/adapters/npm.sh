#!/usr/bin/env bash
# npm 适配器：npm config proxy + registry
# 关键事实（坑 12/13）：npm 完全忽略 HTTP_PROXY/https_proxy，必须写它自己的配置；
# 且官方源直连最快，配代理反而慢 7 倍，因此默认通道是 off。

NSW_NPM_DEFAULT_REGISTRY='https://registry.npmjs.org/'

nsw_npm() { command npm "$@"; }

nsw_adapter_npm_clean() {
  nsw_npm config delete proxy       >/dev/null 2>&1 || true
  nsw_npm config delete https-proxy >/dev/null 2>&1 || true
  nsw_npm config delete registry    >/dev/null 2>&1 || true
}

nsw_adapter_npm_apply_proxy() {
  local url=$1
  nsw_npm config delete registry >/dev/null 2>&1 || true
  nsw_npm config set proxy "$url"       >/dev/null 2>&1
  nsw_npm config set https-proxy "$url" >/dev/null 2>&1
}

nsw_adapter_npm_apply_mirror() {
  local name=$1 base
  base=$(nsw_mirror_base npm "$name") || return 1
  nsw_npm config delete proxy       >/dev/null 2>&1 || true
  nsw_npm config delete https-proxy >/dev/null 2>&1 || true
  nsw_npm config set registry "$base" >/dev/null 2>&1
}

nsw_adapter_npm_detect() {
  local reg proxy name base
  proxy=$(nsw_npm config get proxy 2>/dev/null)
  reg=$(nsw_npm config get registry 2>/dev/null)

  if [ -n "$reg" ] && [ "${reg%/}/" != "$NSW_NPM_DEFAULT_REGISTRY" ]; then
    name=""
    while IFS='|' read -r name base; do
      [ -n "$name" ] || continue
      if [ "${base%/}" = "${reg%/}" ]; then
        printf 'mirror:%s\n' "$name"
        return 0
      fi
    done <<EOF
$(nsw_mirror_lines npm | cut -d'|' -f1,2)
EOF
    printf 'mirror:%s\n' "$reg"
    return 0
  fi

  case $proxy in
    ""|null|undefined) printf 'off\n' ;;
    *) printf 'proxy\n' ;;
  esac
}

nsw_adapter_npm_verify() {
  local ch url proxy
  ch=$(nsw_adapter_npm_detect)
  case $ch in
    mirror:*) url="$(nsw_mirror_base npm "${ch#mirror:}")/react" ;;
    *)        url="${NSW_NPM_DEFAULT_REGISTRY}react" ;;
  esac
  case $ch in
    proxy) proxy=$(nsw_npm config get proxy 2>/dev/null) ;;
    *)     proxy="" ;;
  esac
  nsw_http_probe "$url" "$proxy"
}
