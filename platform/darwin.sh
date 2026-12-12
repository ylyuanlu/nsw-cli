#!/usr/bin/env bash
# 平台层（macOS）：系统代理发现。
# 平台差异只允许出现在这一层，核心逻辑不感知具体系统。
#
# 三个平台的平台层都在 platform/ 下，各自对应一个系统：
#   darwin.sh   macOS  scutil --proxy → ProxyAutoConfigEnable / ProxyAutoConfigURLString / HTTPSEnable...
#   linux.sh    Linux  代理环境变量 → GNOME gsettings → KDE kioslaverc
#   windows.ps1 Windows 注册表 HKCU\...\Internet Settings → ProxyEnable / ProxyServer / AutoConfigURL

nsw_platform_name() {
  printf 'macOS %s (%s)\n' "$(sw_vers -productVersion 2>/dev/null)" "$(uname -m)"
}

# scutil --proxy 的单值读取。输出形如:
#   <dictionary> {
#     ProxyAutoConfigEnable : 1
#     ProxyAutoConfigURLString : http://127.0.0.1:51081/myss.pac
#     HTTPSEnable : 1
#     HTTPSProxy : 127.0.0.1
#     HTTPSPort : 51081
#   }

# 归一化输出: <mode> <host:port> <pac_url>
#   mode: none | pac | http | https
nsw_platform_proxy() {
  local out pac_en pac_url en addr port

  out=$(scutil --proxy 2>/dev/null) || { printf 'none - -\n'; return 0; }
  [ -n "$out" ] || { printf 'none - -\n'; return 0; }

  pac_en=$(printf '%s\n' "$out" | awk '$1 == "ProxyAutoConfigEnable" { print $3; exit }')
  pac_url=$(printf '%s\n' "$out" | awk '$1 == "ProxyAutoConfigURLString" { print $3; exit }')
  if [ "$pac_en" = "1" ] && [ -n "$pac_url" ]; then
    printf 'pac - %s\n' "$pac_url"
    return 0
  fi

  # 少数代理工具用显式 HTTP(S) 代理而非 PAC
  for proto in HTTPS HTTP; do
    en=$(printf '%s\n' "$out" | awk -v k="${proto}Enable" '$1 == k { print $3; exit }')
    [ "$en" = "1" ] || continue
    addr=$(printf '%s\n' "$out" | awk -v k="${proto}Proxy" '$1 == k { print $3; exit }')
    port=$(printf '%s\n' "$out" | awk -v k="${proto}Port" '$1 == k { print $3; exit }')
    if [ -n "$addr" ] && [ -n "$port" ]; then
      printf '%s %s:%s -\n' "$(printf '%s' "$proto" | tr '[:upper:]' '[:lower:]')" "$addr" "$port"
      return 0
    fi
  done

  printf 'none - -\n'
}
