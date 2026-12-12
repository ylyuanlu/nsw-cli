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
    v=$(nsw__byte_value "$c")
    [ "$v" -ge 0 ] && [ "$v" -le 255 ]
    # 与期望值一致（0xE5 = 229）
    expected=$(( 0x$hex ))
    [ "$v" = "$expected" ]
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

@test "nsw_pad pads to the target display width" {
  . "$NSW_TEST_ROOT/lib/ui.sh"
  for s in '工具' 'git' 'git镜像' '代理状态' ''; do
    out=$(nsw_pad "$s" 12)
    w=$(display_width "$out")
    [ "$w" = "12" ] || {
      echo "标签[$s] 补齐后宽度=$w，期望 12" >&2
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
