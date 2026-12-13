#!/usr/bin/env bash
# 配置层：读取 ~/.config/nsw/config.ini（缺失时回落仓库内 config/nsw.conf）
# 只做解析与写入，不碰任何工具配置。

NSW_CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}/nsw"
NSW_CONFIG_FILE="$NSW_CONFIG_HOME/config.ini"
NSW_MIRRORS_FILE="${NSW_ROOT:-.}/config/mirrors.conf"

# 当前生效的配置文件
nsw_config_source() {
  if [ -f "$NSW_CONFIG_FILE" ]; then
    printf '%s\n' "$NSW_CONFIG_FILE"
  else
    printf '%s\n' "${NSW_ROOT:-.}/config/nsw.conf"
  fi
}

# ini 读值: nsw_ini_get <file> <section> <key>
nsw_ini_get() {
  awk -v sect="$2" -v key="$3" '
    /^[[:space:]]*\[/ {
      s = $0
      gsub(/^[[:space:]]*\[/, "", s); gsub(/\][[:space:]]*$/, "", s)
      insec = (s == sect); next
    }
    !insec { next }
    /^[[:space:]]*#/ { next }
    index($0, "=") == 0 { next }
    {
      k = $0; sub(/[[:space:]]*=.*$/, "", k); gsub(/^[[:space:]]+/, "", k)
      if (k != key) next
      v = $0; sub(/^[^=]*=/, "", v)
      sub(/#.*$/, "", v)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", v)
      print v; exit
    }' "$1" 2>/dev/null
}

nsw_config_tool()   { nsw_ini_get "$(nsw_config_source)" tools "$1"; }
nsw_config_global() { nsw_ini_get "$(nsw_config_source)" global "$1"; }
nsw_config_proxy()  { nsw_ini_get "$(nsw_config_source)" proxy "$1"; }
nsw_config_route()  { nsw_ini_get "$(nsw_config_source)" route "$1"; }

# 出厂默认：与 config/nsw.conf 一致，配置文件整个缺失时兜底
nsw_tool_default() {
  local v
  # 出厂策略只有一个来源：仓库模板 config/nsw.conf。
  # 不要在这里硬编码，否则改了模板仍会被旧值覆盖（改过一次 `default` 才暴露）
  v=$(nsw_ini_get "${NSW_ROOT:-.}/config/nsw.conf" tools "$1")
  [ -n "$v" ] || v=off
  printf '%s\n' "$v"
}

nsw_config_tool_or_default() {
  local v
  v=$(nsw_config_tool "$1")
  [ -n "$v" ] || v=$(nsw_tool_default "$1")
  printf '%s\n' "$v"
}

# 写入 [tools] <tool> = <channel>（配置不存在时先初始化）
nsw_config_set_tool() {
  local tool=$1 val=$2 tmp
  mkdir -p "$NSW_CONFIG_HOME"
  [ -f "$NSW_CONFIG_FILE" ] || cp "${NSW_ROOT:-.}/config/nsw.conf" "$NSW_CONFIG_FILE"

  if [ -n "$(nsw_config_tool "$tool")" ]; then
    tmp="$NSW_CONFIG_FILE.tmp.$$"
    awk -v t="$tool" -v v="$val" '
      /^[[:space:]]*\[/ {
        s = $0; gsub(/^[[:space:]]*\[/, "", s); gsub(/\][[:space:]]*$/, "", s)
        insec = (s == "tools")
      }
      insec && /^[[:space:]]*[A-Za-z]/ {
        k = $0; sub(/[[:space:]]*=.*$/, "", k); gsub(/^[[:space:]]+/, "", k)
        if (k == t) { printf "%-4s= %s\n", t, v; next }
      }
      { print }' "$NSW_CONFIG_FILE" > "$tmp" && mv "$tmp" "$NSW_CONFIG_FILE"
  else
    tmp="$NSW_CONFIG_FILE.tmp.$$"
    awk -v t="$tool" -v v="$val" '
      { print }
      /^[[:space:]]*\[tools\]/ { printf "%-4s= %s\n", t, v }' "$NSW_CONFIG_FILE" > "$tmp" \
      && mv "$tmp" "$NSW_CONFIG_FILE"
  fi
}

# 写入 [global] mirror = <name>（mirror 通道的默认镜像）
nsw_config_set_global_mirror() {
  local val=$1 tmp
  mkdir -p "$NSW_CONFIG_HOME"
  [ -f "$NSW_CONFIG_FILE" ] || cp "${NSW_ROOT:-.}/config/nsw.conf" "$NSW_CONFIG_FILE"
  if [ -n "$(nsw_config_global mirror)" ]; then
    tmp="$NSW_CONFIG_FILE.tmp.$$"
    awk -v v="$val" '
      /^[[:space:]]*\[/ {
        s = $0; gsub(/^[[:space:]]*\[/, "", s); gsub(/\][[:space:]]*$/, "", s)
        insec = (s == "global")
      }
      insec && /^[[:space:]]*mirror[[:space:]]*=/ { printf "%-9s= %s\n", "mirror", v; next }
      { print }' "$NSW_CONFIG_FILE" > "$tmp" && mv "$tmp" "$NSW_CONFIG_FILE"
  else
    tmp="$NSW_CONFIG_FILE.tmp.$$"
    awk -v v="$val" '
      { print }
      /^[[:space:]]*\[global\]/ { printf "%-9s= %s\n", "mirror", v }' "$NSW_CONFIG_FILE" > "$tmp" \
      && mv "$tmp" "$NSW_CONFIG_FILE"
  fi
}

# 镜像清单: 输出 "名称|base|优先级" 行
nsw_mirror_lines() {
  awk -v fam="$1" '
    /^[[:space:]]*\[/ {
      s = $0; gsub(/^[[:space:]]*\[/, "", s); gsub(/\][[:space:]]*$/, "", s)
      insec = (s == fam); next
    }
    !insec { next }
    /^[[:space:]]*#/ { next }
    index($0, "|") == 0 { next }
    {
      n = split($0, f, "|")
      if (n < 2) next
      for (i = 1; i <= n; i++) gsub(/^[[:space:]]+|[[:space:]]+$/, "", f[i])
      if (f[1] == "") next
      printf "%s|%s|%s\n", f[1], f[2], (n >= 3 ? f[3] : "")
    }' "$NSW_MIRRORS_FILE" 2>/dev/null
}

nsw_mirror_names() { nsw_mirror_lines "$1" | cut -d'|' -f1; }

# 探测载荷路径: nsw_mirror_probe_path <family>
# 来自 mirrors.conf 的 [probe] 段，用于测速（见 lib/route.sh）
nsw_mirror_probe_path() {
  awk -v fam="$1" '
    /^[[:space:]]*\[/ {
      s = $0; gsub(/^[[:space:]]*\[/, "", s); gsub(/\][[:space:]]*$/, "", s)
      insec = (s == "probe"); next
    }
    !insec { next }
    /^[[:space:]]*#/ { next }
    index($0, "|") == 0 { next }
    {
      n = split($0, f, "|")
      if (n < 2) next
      for (i = 1; i <= n; i++) gsub(/^[[:space:]]+|[[:space:]]+$/, "", f[i])
      if (f[1] != fam) next
      print f[2]; exit
    }' "$NSW_MIRRORS_FILE" 2>/dev/null
}

# 探测载荷的参考字节数: nsw_mirror_probe_size <family>
# 直连下载该路径应有的字节数。镜像返回明显更少 → 连接被掐断 → 不可用。
nsw_mirror_probe_size() {
  awk -v fam="$1" '
    /^[[:space:]]*\[/ {
      s = $0; gsub(/^[[:space:]]*\[/, "", s); gsub(/\][[:space:]]*$/, "", s)
      insec = (s == "probe"); next
    }
    !insec { next }
    /^[[:space:]]*#/ { next }
    index($0, "|") == 0 { next }
    {
      n = split($0, f, "|")
      if (n < 3) next
      for (i = 1; i <= n; i++) gsub(/^[[:space:]]+|[[:space:]]+$/, "", f[i])
      if (f[1] != fam) next
      print f[3]; exit
    }' "$NSW_MIRRORS_FILE" 2>/dev/null
}

nsw_mirror_base() {
  local fam=$1 name=$2 base
  [ -n "$name" ] || return 1
  base=$(nsw_mirror_lines "$fam" | awk -F'|' -v n="$name" '$1 == n { print $2; exit }')
  [ -n "$base" ] || return 1
  printf '%s\n' "$base"
}

# 首选镜像：优先用户配置的 mirror，其次清单第一条
nsw_mirror_preferred() {
  local fam=$1 want base
  want=$(nsw_config_global mirror)
  if [ -n "$want" ]; then
    base=$(nsw_mirror_base "$fam" "$want") && { printf '%s\n' "$want"; return 0; }
  fi
  nsw_mirror_names "$fam" | head -1
}
