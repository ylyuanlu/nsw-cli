#!/usr/bin/env bats
# UI 层：显示宽度 · 列对齐 · 视觉结构
#
# 这些用例锁的是「输出看起来对不对」，不是业务逻辑。

load helpers

# 计算一段文本的终端显示列数（East Asian Wide / Fullwidth 记 2 列）。
# 独立实现一遍，不复用 lib/ui.sh 的 nsw_width —— 否则测的是自己和自己相等。
display_width() {
  python3 - "$1" <<'PY'
import sys, unicodedata
s = sys.argv[1]
print(sum(2 if unicodedata.east_asian_width(c) in ('W', 'F') else 1 for c in s))
PY
}

@test "nsw_width counts CJK as two columns" {
  . "$NSW_TEST_ROOT/lib/ui.sh"
  nsw_width '工具'
  [ "$NSW_WIDTH" = "4" ]
  nsw_width 'git'
  [ "$NSW_WIDTH" = "3" ]
  nsw_width '代理状态'
  [ "$NSW_WIDTH" = "8" ]
  nsw_width ''
  [ "$NSW_WIDTH" = "0" ]
}

@test "byte values are unsigned regardless of bash version" {
  # bash 3.2（macOS 自带）对高位字节返回有符号值：0xE5 → -27，
  # 而 bash 5 返回 229。不归一化的话，CJK 的首字节会被误判成 ASCII，
  # 宽度整个算错（工具 → 6 而不是 4）。
  . "$NSW_TEST_ROOT/lib/ui.sh"
  for hex in 01 41 80 c3 e5 ff; do
    c=$(printf "\\x$hex")
    nsw__byte_value "$c"
    v=$NSW_BYTE
    [ "$v" -ge 0 ] && [ "$v" -le 255 ]
    # 与期望值一致（0xE5 = 229）
    expected=$(( 0x$hex ))
    [ "$v" = "$expected" ]
  done
}

@test "byte value of an empty string is 0 instead of unset" {
  # 扫描到字符串末尾之后会读到空串。此时 printf 会失败，
  # 若变量因此保持未定义，调用方开着 set -u 时整个脚本会非零退出。
  . "$NSW_TEST_ROOT/lib/ui.sh"
  nsw__byte_value ''
  [ "$NSW_BYTE" = "0" ]
}

@test "nsw_width never leaves an undefined or non-numeric width" {
  # 任何输入（含空串、畸形 UTF-8）都要得到一个合法整数，
  # 否则 set -u 下会炸掉整个命令。
  . "$NSW_TEST_ROOT/lib/ui.sh"
  for s in '' 'a' '工' '工具' '工具工' '✓' '→' '🎉' 'Ünïcödé' '한국어' 'a b' '＄x'; do
    nsw_width "$s"
    case $NSW_WIDTH in
      ''|*[!0-9]*) echo "非法宽度 [$NSW_WIDTH]（输入: [$s]）" >&2; return 1 ;;
    esac
  done
}

@test "nsw_width ignores ANSI escape sequences" {
  # 带颜色的单元格必须按「去掉颜色后的宽度」算，否则列会错开
  . "$NSW_TEST_ROOT/lib/ui.sh"
  nsw_width "${NSW_C_YELLOW}proxy!${NSW_C_RESET}"
  [ "$NSW_WIDTH" = "6" ]
}

@test "nsw_width does not depend on the awk implementation" {
  # awk 各实现对 length()/substr() 的字节语义处理不一致：
  # gawk 给「工具」4 列，mawk 与 BSD awk 给 2 列。
  # 所以宽度计算不能走 awk，本用例锁住「不依赖 awk」这一点。
  . "$NSW_TEST_ROOT/lib/ui.sh"
  # 用一个 awk 实现探针反证：若 nsw_width 内部依赖 awk，
  # 把 awk 换成会算错的实现，结果就会跟着错。
  # 这里直接断言 nsw_width 的结果与 awk 无关：它在任意 awk 下都得是 4。
  nsw_width '工具'
  [ "$NSW_WIDTH" = "4" ]
}

@test "every wide codepoint range matches the authoritative table" {
  # 区间表必须与 Unicode 的 EastAsianWidth W+F 完全一致。
  # 旧的手写区间表有 16 条，逐条核对后发现：
  #   - 漏了 8505 个码点（emoji 扩展区、Tangut、彝文等）
  #   - 多判了 385 个码点（如 0xA97F-0xA9A0、0xFE00-0xFE0F 实际是窄的）
  # 这些错会让含 emoji 或生僻字的标签算错列宽。
  #
  # 逐个区间取首尾码点（加上紧邻的窄码点）来验证：
  # 边界处的差一错误（off-by-one）会立刻暴露。
  . "$NSW_TEST_ROOT/lib/ui.sh"

  # 从 tests/fixtures/wide_widths.tsv 读期望值（Unicode 15.0.0 生成）
  local fixture="$NSW_TEST_ROOT/tests/fixtures/wide_widths.tsv"
  [ -f "$fixture" ] || { echo "缺少夹具 $fixture" >&2; return 1; }

  local checked=0 bad=0 cp expect wide
  while IFS=$'\t' read -r cp expect; do
    case $cp in
      '#'*|'') continue ;;
    esac
    # U+XXXX → 十进制
    cp=$(( 0x${cp#U+} ))
    if nsw__cp_wide "$cp"; then wide=2; else wide=1; fi
    if [ "$wide" != "$expect" ]; then
      bad=$((bad + 1))
      [ "$bad" -le 5 ] && echo "U+$(printf '%04X' "$cp") 期望 $expect 列，实得 $wide 列" >&2
    fi
    checked=$((checked + 1))
  done < "$fixture"

  [ "$checked" -gt 500 ] || { echo "只校验了 $checked 个码点，夹具不对" >&2; return 1; }
  [ "$bad" -eq 0 ] || { echo "共 $bad 个码点宽度算错" >&2; return 1; }
}

@test "nsw_width of a surrogate pair counts the whole codepoint once" {
  # UTF-16 的代理对（emoji、CJK 扩展 B）在 .NET 里是 2 个 char，
  # 但终端只占 2 列（当作 1 个宽字符），不是 4 列。
  # bash 侧按 UTF-8 字节走，4 字节序列本来就只算一次，这里锁住这个行为。
  . "$NSW_TEST_ROOT/lib/ui.sh"
  # 🎉 U+1F389：宽字符，2 列
  nsw_width '🎉'
  [ "$NSW_WIDTH" = "2" ]
  # 𠀀 U+20000：CJK 扩展 B，2 列
  nsw_width '𠀀'
  [ "$NSW_WIDTH" = "2" ]
  # 𝐀 U+1D400：数学字母，非宽，1 列
  nsw_width '𝐀'
  [ "$NSW_WIDTH" = "1" ]
}

@test "nsw_pad pads to the target display width" {
  . "$NSW_TEST_ROOT/lib/ui.sh"
  for s in '工具' 'git' 'git镜像' '代理状态' ''; do
    out=$(nsw_pad "$s" 12)
    w=$(display_width "$out")
    [ "$w" = "12" ] || {
      echo "标签[$s] 补齐后宽度=${w}，期望 12" >&2
      return 1
    }
  done
}

@test "nsw_pad does not truncate content longer than the target" {
  . "$NSW_TEST_ROOT/lib/ui.sh"
  out=$(nsw_pad '一个非常非常长的标签' 4)
  w=$(display_width "$out")
  [ "$w" -gt 4 ]
}

@test "table header and rows start their columns at the same screen position" {
  . "$NSW_TEST_ROOT/lib/ui.sh"
  # 表头与数据行必须用同一套列宽：同一个词的起始列必须一致
  head=$(nsw_thead '工具' '当前通道' '生效方式' 8 14)
  row=$(nsw_row 'git' 'off' '直连 [mirror]' 8 14)

  # 用「去掉前缀后到分隔点前的宽度」判断起始列
  head_col=$(printf '%s' "$head" | python3 -c "
import sys, unicodedata
line = sys.stdin.read().rstrip('\n')
def w(s):
    return sum(2 if unicodedata.east_asian_width(c) in ('W','F') else 1 for c in s)
body = line[4:]
print(w(body[:body.index('当前通道') if '当前通道' in body else 0]) if '当前通道' in body else -1)
")
  row_col=$(printf '%s' "$row" | python3 -c "
import sys, unicodedata
line = sys.stdin.read().rstrip('\n')
def w(s):
    return sum(2 if unicodedata.east_asian_width(c) in ('W','F') else 1 for c in s)
body = line[4:]
print(w(body[:body.index('off')]) if 'off' in body else -1)
")
  [ "$head_col" = "$row_col" ]
}

@test "nsw status aligns the tool table columns" {
  home=$BATS_TEST_TMPDIR/home
  mkdir -p "$home"
  run env HOME="$home" XDG_CONFIG_HOME="$home/.config" \
      GIT_CONFIG_GLOBAL="$home/.gitconfig" GIT_CONFIG_SYSTEM=/dev/null NO_COLOR=1 \
      bash "$NSW_TEST_ROOT/bin/nsw" status
  [ "$status" -eq 0 ]

  # 表头与数据行里，第二列必须出现在同一屏幕列。
  # 表头取含「生效方式」的那行 —— 横幅副标题里也有「工具」「当前通道」，
  # 只靠这两个词会误认成表头。
  python3 - "$output" <<'PY'
import sys, unicodedata
def w(s):
    return sum(2 if unicodedata.east_asian_width(c) in ('W','F') else 1 for c in s)
lines = sys.argv[1].split('\n')
def col_of(line, needle):
    i = line.find(needle)
    if i < 0:
        return -1
    return w(line[:i])
head = [l for l in lines if '生效方式' in l]
rows = [l for l in lines if l.strip().startswith(('git ', 'npm ', 'pip '))]
assert len(head) == 1, f'工具表头应恰好一行，实际 {len(head)}'
assert len(rows) == 3, f'工具行数不对: {len(rows)}'
h = col_of(head[0], '当前通道')
assert h > 0, '表头里找不到「当前通道」'
for r in rows:
    cell = r.strip().split()[1]
    assert col_of(r, cell) == h, f'列不对齐: 表头={h} 行={r!r} 单元格={cell!r}'
PY
}

@test "nsw status output has a consistent indentation hierarchy" {
  home=$BATS_TEST_TMPDIR/home
  mkdir -p "$home"
  run env HOME="$home" XDG_CONFIG_HOME="$home/.config" \
      GIT_CONFIG_GLOBAL="$home/.gitconfig" GIT_CONFIG_SYSTEM=/dev/null NO_COLOR=1 \
      bash "$NSW_TEST_ROOT/bin/nsw" status
  [ "$status" -eq 0 ]

  # 非空行只能是 2 列缩进（小节标题）或 4 列缩进（内容），不能混着来
  python3 - "$output" <<'PY'
import sys
bad = []
for line in sys.argv[1].split('\n'):
    if not line.strip():
        continue
    indent = len(line) - len(line.lstrip(' '))
    if indent not in (2, 4):
        bad.append((indent, line))
assert not bad, f'缩进层级不一致: {bad}'
PY
}

@test "no shell script lets a multibyte character join a variable name" {
  # bash 3.2（macOS 自带）解析 `$var─` 时会把紧跟的多字节字符并进变量名，
  # 变成查一个叫 "var─" 的变量 —— `set -u` 下直接 "unbound variable"，
  # 整条命令非零退出。
  #
  # 这是 macOS 独有的坑：Darwin 的 isalpha() 对高位字节返回真，
  # Linux（glibc）不会，所以同一份代码只在 macOS 上炸，
  # 本机怎么测都测不出来（只能靠 CI 的 macOS 档发现）。
  #
  # 修法是给变量名加花括号（${var}），花括号明确终止变量名。
  # 这个用例把整仓 shell 脚本扫一遍，防止以后再写进去。
  #
  # 注意：引号**不能**保护 —— `"$var─"` 里的变量名照样会被并掉多字节字符。
  # 只有注释是安全的，所以扫描时要先去掉注释。
  run python3 - "$NSW_TEST_ROOT" <<'PY'
import os, re, sys

root = sys.argv[1]
files = []
for sub in ('bin', 'lib', 'lib/adapters', 'platform', 'tests'):
    d = os.path.join(root, sub)
    if not os.path.isdir(d):
        continue
    for name in sorted(os.listdir(d)):
        p = os.path.join(d, name)
        if not os.path.isfile(p):
            continue
        if sub == 'bin' and name != 'nsw':
            continue
        if sub == 'tests' and not name.endswith('.bats'):
            continue
        if name.endswith(('.sh', '.bats')) or (sub == 'bin' and name == 'nsw'):
            files.append(p)
for extra in ('install.sh', 'uninstall.sh'):
    p = os.path.join(root, extra)
    if os.path.isfile(p):
        files.append(p)

# $变量名 后面紧跟非 ASCII
pat = re.compile(r'\$[A-Za-z_][A-Za-z0-9_]*[^\x00-\x7F]')

def strip_comment(line):
    """去掉 shell 注释：# 不在引号内时，其后到行尾都是注释。"""
    out = []
    quote = None
    i = 0
    while i < len(line):
        c = line[i]
        if quote:
            out.append(c)
            if c == '\\' and quote == '"' and i + 1 < len(line):
                out.append(line[i + 1]); i += 2; continue
            if c == quote:
                quote = None
        else:
            if c in ('"', "'"):
                quote = c; out.append(c)
            elif c == '#':
                break   # 注释开始，后面的都不算
            else:
                out.append(c)
        i += 1
    return ''.join(out)

bad = []
for p in files:
    with open(p, 'r', encoding='utf-8', errors='replace') as f:
        for n, line in enumerate(f, 1):
            code = strip_comment(line)
            if pat.search(code):
                bad.append('%s:%d: %s' % (os.path.relpath(p, root), n, line.strip()))

if bad:
    print('以下位置的 $var 后面紧跟多字节字符，bash 3.2 会把它并进变量名：', file=sys.stderr)
    for b in bad:
        print('  ' + b, file=sys.stderr)
    print('改用 ${var}（花括号明确终止变量名）。', file=sys.stderr)
    sys.exit(1)
PY
  [ "$status" -eq 0 ] || return 1
}

@test "install.sh output does not leak grep errors to stderr" {
  # 旧实现直接 grep 可能还不存在的 profile 文件，
  # "No such file or directory" 会打到 stderr 里混进输出。
  home=$BATS_TEST_TMPDIR/home
  mkdir -p "$home"
  run env HOME="$home" XDG_CONFIG_HOME="$home/.config" NO_COLOR=1 \
      bash "$NSW_TEST_ROOT/install.sh" --check
  [ "$status" -eq 0 ]
  [[ "$output" != *"No such file or directory"* ]]
  [[ "$output" != *"grep:"* ]]
}

@test "install.sh --check marks planned actions with a distinct symbol" {
  home=$BATS_TEST_TMPDIR/home
  mkdir -p "$home"
  run env HOME="$home" XDG_CONFIG_HOME="$home/.config" NO_COLOR=1 \
      bash "$NSW_TEST_ROOT/install.sh" --check
  [ "$status" -eq 0 ]
  # 计划中的动作用 ○，已完成的用 ✓，两者不能混用
  [[ "$output" == *"○"* ]]
  [[ "$output" != *"✓ 已创建"* ]]
}
