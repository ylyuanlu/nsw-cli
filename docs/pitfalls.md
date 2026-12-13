# 踩坑记录

每一条都对应一次真实可复现的失败，并已固化为 `tests/` 下的回归用例。

> 本文的命令与路径以 **macOS** 为准（`scutil --proxy`、`nc -z`、`~/.config` 等）。
> Windows 版的等价实现：代理发现用注册表 `HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings`，
> 端口探测用 `TcpClient`，配置目录用 `%USERPROFILE%\.config\nsw`。
> Linux 版的等价实现：代理发现依次用代理环境变量、GNOME `gsettings`、KDE `kioslaverc`；
> 端口探测优先 `nc`，没有则用 bash 内建 `/dev/tcp`；配置目录同为 `~/.config/nsw`。
> Windows 上的排查建议先看 [README 的故障排查表](../README.md#故障排查)。

---

## 一、代理机制

### 1. 输入 HTTPS，实际走了 SSH

**现象**：`git clone https://github.com/...` 挂起，抓连接发现走的是 `github.com:22`。

**根因**：`~/.gitconfig` 里有把 HTTPS 改写成 SSH 的规则：

```ini
[url "git@github.com:"]
	insteadOf = https://github.com/
```

`insteadOf` 在协议选择之前生效，于是 HTTPS 输入被静默降级成 SSH，绕过一切代理。

**解法**：清掉这类规则。验证：

```bash
GIT_TRACE=1 git ls-remote https://github.com/<owner>/<repo> 2>&1 | grep run_command
# 看到 git-remote-https 才算走对了协议
```

### 2. 以为「开了代理 = 走代理」

**现象**：删掉 `insteadOf` 后，`git` 依然不走代理。

**根因**：命令行工具不读系统 PAC。PAC 依赖代理客户端的 fake-ip DNS 劫持，而 `git` / `curl` 用 `getaddrinfo` 拿真实 IP，分流判断失效。

**解法**：显式写 `http.proxy`（`git` 还会读小写 `https_proxy` 环境变量，但不读大写 `HTTP_PROXY`）。

### 3. 代理端口写死后必然失效

**现象**：写死 `http.proxy=http://127.0.0.1:51081`，代理重启后 `git` 又变慢。

**根因**：本地代理端口随重启 / 换节点变化。

**解法**：运行时从系统 PAC 解析，不落盘固定端口。

```bash
scutil --proxy | awk '$1 == "ProxyAutoConfigURLString" { print $3 }'
# http://127.0.0.1:51081/myss.pac  →  取 host:port
```

### 4. 探测不到代理，却设置了一个必然失败的代理

**现象**：

```
fatal: unable to access '...': Failed to connect to 127.0.0.1 port 59999
```

**解法**：`nc -z -w 1` 确认端口存活后再写配置；探测不到就**什么都不写**。

### 5. 以为界面上的「已开启」等于端口在听

**现象**：代理客户端已退出（或正在重启），`nsw status` 仍显示 `proxy`，看起来一切正常，实际 `git` 直接连不上。

**根因**：工具配置里写的是 `http.proxy`，它不会因为代理退出而自动消失；`git` 遇到死端口是报错，不是回落直连。

**解法**：`status` 必须同时看配置与端口存活，端口不通时标注为 `proxy!` 并提示重新下发。同一个原因还会让「镜像通道」的克隆失败：`gitconfig` 里残留的 `http.proxy` 会把连镜像的请求也带去死端口，所以镜像通道克隆时必须显式传 `-c http.proxy=`。

---

## 二、git config 写入

### 6. 镜像写入后 URL 多出一个字符

**现象**：实际 clone 的地址变成 `https://ghproxy.net/https://github.com/1octocat/Hello-World`。

**根因**：`[url "<base>"]` 的 `<base>` **就是 URL 前缀本身**，为了区分规则而给它加序号，序号会进入真实 URL。

**解法**：base 不得附加任何后缀。

### 7. 两条 `insteadOf` 只剩一条

**根因**：同名 section 重复写入会互相覆盖。

**解法**：同一 base 用 `--add` 累积为多值：

```bash
base="https://ghproxy.net/https://github.com/"
git config --global --add "url.${base}.insteadOf" "https://github.com/"
git config --global --add "url.${base}.insteadOf" "git@github.com:"
```

### 8. 切到代理后仍然走镜像

**根因**：旧的 `insteadOf` 残留，它优先于 `http.proxy` 匹配。

**解法**：切换通道时**先全清、再写入**，不允许两套规则共存。

### 9. `--unset-regexp` 删不干净

**现象**：`git config --global --unset-regexp '^url\..*\.insteadof$'` 删不掉部分规则。

**根因**：git 2.39（Apple Git-143）对含 `/` 的 section 名正则匹配不可靠。

**解法**：先按 key 逐个 `--unset-all`，再删空 section：

```bash
for k in $(git config --global --name-only --get-regexp '^url\..*\.insteadof$' 2>/dev/null); do
    git config --global --unset-all "$k" 2>/dev/null
done
```

---

## 三、传输稳定性

### 10. `early EOF`

**现象**：`fetch-pack: unexpected disconnect while reading sideband packet` / `fatal: early EOF`。

**根因**：代理环境下 git 并发请求把连接掐断。

**解法**：`http.maxRequests = 1`。

### 11. 速度稍慢就被判定失败

**解法**：放宽低速阈值。

```ini
http.lowSpeedLimit = 0
http.lowSpeedTime  = 999999
http.postBuffer    = 4294967296
```

### 12. 镜像 429

**现象**：`remote: 429 Too Many Requests`。

**根因**：镜像有请求频率限制，连续探测容易触发。

**解法**：探测之间留间隔，失败后退避重试。

---

## 四、工具差异

### 13. npm 配了代理反而慢 7 倍

**根因**：`registry.npmjs.org` 未被墙，直连本就很快。

| 通道 | tarball 下载速度 |
|---|---|
| 官方源直连 | **1.59 MB/s** |
| 官方源走代理 | 225 KB/s |

**解法**：`npm` 默认直连，不配代理。

### 14. npm 完全忽略代理环境变量

**现象**：`export https_proxy=...` 之后 `npm view react version` 依然成功。

**根因**：npm 不读 `HTTP_PROXY` / `https_proxy`（大小写都不读），必须写它自己的配置：

```bash
npm config set proxy http://127.0.0.1:51081
npm config set https-proxy http://127.0.0.1:51081
```

这也是本项目采用「一个工具一个适配器」的直接原因。

### 15. pip 的结论与 npm 相反

| 通道 | wheel 下载速度 |
|---|---|
| pypi 官方直连 | 58 KB/s |
| pypi 官方走代理 | 16 KB/s |
| 清华源 | **299 KB/s** |

**解法**：`pip` 默认走镜像。这条也说明「一个全局代理开关」在设计上就是错的。

---

## 五、镜像与推送

### 16. 镜像规则把 push 也劫持了

**现象**：镜像通道下 `git clone` 正常，`git push` 却报：

```
remote: Repository not found.
```

**根因**：`insteadOf` 对 **fetch 与 push 同时生效**。镜像通道写的是：

```ini
[url "https://ghproxy.net/https://github.com/"]
	insteadOf = https://github.com/
	insteadOf = git@github.com:
```

于是 `git push` 的地址也被改写成 `https://ghproxy.net/https://github.com/owner/repo.git`。
镜像只提供读转发，收到 push 请求一律拒绝——所以表现为「仓库不存在」，
而不是「镜像不支持推送」这种更准确的提示。

**验证**（`git remote get-url --push` 能看到改写结果）：

```bash
git remote get-url origin         # fetch 用的地址
git remote get-url --push origin  # push 实际用的地址
```

改写前后：

| 配置 | fetch | push |
|---|---|---|
| 只有 `insteadOf` | 镜像 | **镜像**（错） |
| 加 `pushInsteadOf` | 镜像 | 真实 GitHub（对） |

**解法**：镜像通道同时写两条 `pushInsteadOf` **恒等**规则——把 GitHub 地址映射回自己：

```ini
[url "https://github.com/"]
	pushInsteadOf = https://github.com/
[url "git@github.com:"]
	pushInsteadOf = git@github.com:
```

git 选规则时 **pushInsteadOf 优先于 insteadOf**（且取最长匹配），于是：

- fetch → 命中 `insteadOf` → 走镜像
- push  → 命中 `pushInsteadOf` → 保持原地址 → 走真实 GitHub

**两条都要写**：只写 `https` 那条，`git@github.com:` 形式的 push 仍会被劫持到镜像。

**代价**：push 不再走镜像，需要能直连 GitHub（或走 `nsw use proxy`）。
这是对的取舍——镜像本来就不支持推送。

**顺带一个坑**：写完规则后 `git config --get-regexp` 输出的 key 名是**小写**
（`pushinsteadof`），比对时别写成 `pushInsteadOf`，否则永远匹配不上。
另外 `--get-all <key>` 返回的是**值**，不是 `key=value`。

### 17. doctor 把 pushInsteadOf 误报成「协议降级」

**现象**：加了 `pushInsteadOf` 之后，`nsw doctor` 报「存在把 HTTPS 改写成 SSH 的 insteadOf 规则」，
而这条检查本来是查坑 1 的残留规则。

**根因**：坑 1 的检查用正则 `^url\.git@github\.com:` 匹配 section 名，
而 `pushInsteadOf` 的 section 名恰好也是 `url.git@github.com:` 开头——被误判。

**解法**：正则精确到键名结尾，`^url\.git@github\.com:\.insteadof$`。

---

## 六、shell 集成

### 19. 集成块写进了终端根本不读的文件

**现象**：Ubuntu 上装完 nsw，`nsw` 命令提示「command not found」，
但集成块明明写进去了 —— 写的是 `~/.zshrc`，而用户终端跑的是 bash。

**根因**：安装器按「`~/.zshrc` → `~/.bash_profile` → `~/.bashrc` → `~/.profile`
取第一个存在的」来挑文件。这份清单是**跨平台写死的**，与用户实际用的 shell 无关。
Ubuntu 上装了 zsh 的机器通常同时有 `~/.zshrc` 和 `~/.bashrc`，
于是集成块被写进 `~/.zshrc` —— 而 bash 只读 `~/.bashrc`，不读 `~/.zshrc`。

**写入 ≠ 生效**：shell 配置文件只在它对应的那个 shell 启动时被读取。
写错文件，等于什么都没写。

**解法**：先认登录 shell，再认它对应的启动文件：

```bash
# 登录 shell：系统账户库是权威来源（开新终端会启动哪个 shell）
dscl . -read "/Users/$USER" UserShell    # macOS
getent passwd "$(id -u)" | cut -d: -f7  # Linux

# 登录 shell → 它会读的文件
zsh  → ~/.zshrc          交互 shell（登录与非登录）都读
bash → Linux: ~/.bashrc  终端起的是非登录交互 shell
        macOS: ~/.bash_profile / .bash_login / .profile
                           Terminal 起的是登录 shell，不读 .bashrc
sh   → ~/.profile
```

**顺带两个坑**：

1. `~/.profile` 与 `~/.bashrc` 不是一回事。`~/.profile` 只有**登录** shell
   （`ssh` 登录、`su -`）才读；桌面终端起的是**非登录**交互 shell，只读 `~/.bashrc`。
   macOS 的 Terminal 恰好相反 —— 它起登录 shell，所以 bash 用户在 macOS 上要写
   `~/.bash_profile`。
2. fish / csh / tcsh 的语法与 POSIX sh 不同（`set -gx`、`setenv`）。
   把 POSIX 片段写进 `~/.config/fish/config.fish` 会让 fish 启动直接报错。
   这类 shell 不该自动写，只给手动步骤。

**验证**：

```bash
grep -l '# >>> nsw >>>' ~/.bashrc ~/.zshrc ~/.profile 2>/dev/null
# 只应命中登录 shell 对应的那一个
```

---

## 七、输出排版

### 20. 中英文混排的表格列对不齐

**现象**：表格里中文标签与英文标签混排时，两列的内容起始位置差了几格：

```
  通道                   探测结果      ← 表头
  proxy                    ✗ 未运行      ← 数据行
```

**根因**：`printf '%-24s'` 按**字节数**补齐，而终端按**显示列数**排版。
CJK 一个字占 2 列、3 字节，于是：

| 内容 | 字节数 | `%-24s` 补的空格 | 实际显示列宽 |
|---|---|---|---|
| `通道` | 6 | 18 | 4 + 18 = **22** |
| `proxy` | 5 | 19 | 5 + 19 = **24** |

差 2 列 —— 而且这个差值随 CJK 字符个数变化，不是固定的偏移量，
所以「手工调空格」这种办法根本调不准。

**同样的坑在 PowerShell 里也有**：`"{0,-8}" -f '工具'` 得到 10 列而不是 8 列。

**解法**：自己算显示宽度，按显示列数补空格。

宽度按 Unicode East Asian Width：Wide / Fullwidth 记 2 列，其余记 1 列。
PowerShell 侧直接按码点区间判断。

**bash 侧有个大坑：不能用 awk 算。** awk 各实现对「`length()` / `substr()`
是按字节还是按字符」的处理并不一致，同一段代码实测：

| awk 实现 | `工具` 的宽度 | 说明 |
|---|---|---|
| gawk | 4 | 正确 |
| mawk | 2 | `LC_ALL=C` 下仍按字符算 |
| BSD awk（macOS 的 `/usr/bin/awk`） | 2 | 同上 |

macOS 上所有列就都错开了。所以宽度计算改用**纯 bash**：局部 `LC_ALL=C`
让 `${#s}` 与 `${s:i:1}` 按字节走，再自己解 UTF-8 序列。

```bash
# bash：解出 3 字节序列的码点后判断是否落在 Wide 区间
cp = (b - 224) * 4096 + (b1 - 128) * 64 + (b2 - 128)
```

**三个容易踩的细节**：

1. **bash 3.2（macOS 自带）对高位字节返回有符号值**：
   `printf '%d' "'$c"` 对 0xE5 给出 **-27**（bash 5 给 229）。
   直接比大小会把 CJK 的首字节误判成 ASCII（`-27 < 128` 成立），宽度整个算错。
   必须归一化到 0..255。注意 bash 的 `%` **保留符号**（`-27 % 256` 仍是 -27），
   所以负值要 `+ 256` 而不是 `% 256`：

   ```bash
   printf -v v '%d' "'$1"
   [ "$v" -lt 0 ] && v=$((v + 256))
   ```

2. **判「是不是数字」时别漏掉负号**：用 `[!0-9]` 判定会把 `-27` 整条丢掉，
   结果所有高位字节都退化成 0 → 全部被当成 ASCII → 宽度 = 字节数。
   判据要写成 `[!0-9-]`。

3. **扫描越界读到空串时，变量必须先给初值**：`printf` 对非法序列会失败，
   若 `v` 因此保持未定义，调用方开着 `set -u` 时**整个脚本直接非零退出**——
   表现是「命令莫名其妙失败」，与 UI 毫无关系，极难定位。

   ```bash
   local v=0
   printf -v v '%d' "'$1" 2>/dev/null || v=0
   ```

**顺带**：宽度计算必须跳过 ANSI 转义序列——带颜色的单元格如果把转义符算进宽度，
列会凭空宽出好几格。

**顺带**：表头与数据行必须走**同一个**列宽算法（bash 的 `nsw__row_core`、
PowerShell 的 `Get-NswRowText`）。各写一份的话，迟早有一处会漏掉参数。

**验证**：

```bash
# 两行的第二列必须在同一屏幕列
python3 -c "
import unicodedata
def w(s): return sum(2 if unicodedata.east_asian_width(c) in ('W','F') else 1 for c in s)
print(w('工具'), w('git'))   # 4 3
"
```

### 21. 手写的宽字符区间表，两端还不一样

**现象**：Windows 上 `nsw status` 的表格比 macOS 上宽一截，
「生效方式」那一列整体错开；两边单独看都「像是对齐的」。

**根因**：bash 版与 PowerShell 版各写了一份手写的宽字符区间表，
而两份表**内容不同**，而且**都与 Unicode 标准不符**：

- 两边的表只有 16 条区间，其中 bash 版把 `0xA97F-0xA9A0` 算成宽字符
  （正确是 `0xA960-0xA97C`），把 `0xFE00-0xFE0F`（变体选择符）也算成宽字符。
- 逐码点核对 Python 的 `unicodedata.east_asian_width`（Unicode 15.0.0）：
  **漏判 8505 个码点**（emoji 扩展区、Tangut、彝文等），
  **多判 385 个码点**。
- 更要命的是 PowerShell 侧的旧实现**根本没跳过 ANSI 转义序列**，
  而 `nsw status` 在代理失效时会给通道名染色（`proxy!`）：
  `ESC[33m` 被算成 5 列，后面整列跟着歪。

**解法**：区间表不要手写。

1. 以 Unicode 的 `EastAsianWidth.txt`（W + F 两类）为唯一真源，
   bash 与 PowerShell **内嵌同一份**。
2. 把期望值固化成 `tests/fixtures/wide_widths.tsv`，
   两边各自跑这份夹具——任一端算错都会在 CI 里露出来。
3. 采样点要覆盖**每个区间的边界内外各一**，
   否则 off-by-one（区间差一格）测不出来。

```bash
# 用 Python 生成夹具与区间表（一次性，生成后提交进仓库）
python3 -c "
import unicodedata
rs, st, pv = [], None, None
for cp in range(0x110000):
    if unicodedata.east_asian_width(chr(cp)) in ('W','F'):
        st = cp if st is None else st; pv = cp
    elif st is not None:
        rs.append((st, pv)); st = None
print(' '.join('%X-%X' % r for r in rs))
"
```

**顺带**：区间表有 121 条时，线性扫描每字符要 121 次比较——用二分查找，
两端都是「解析成两个数组 + 二分」。

**顺带**：**代理对（emoji、CJK 扩展 B）在 .NET 里是 2 个 `char`**，
但终端只占 2 列（当作 1 个宽字符）。不把代理对合成一个码点，
窄字符会被算成 2 列、宽字符被算成 4 列。

```powershell
# 高代理 + 低代理 → 完整码点
$cp = 0x10000 + (([int]$ch - 0xD800) -shl 10) + ([int]$Text[$i + 1] - 0xDC00)
```

### 22. 每字节 fork 一次，命令慢 50 倍

**现象**：`nsw status` 要 1.7 秒。逐段计时发现宽度计算占了其中一大截。

**根因**：取字节值时用了命令替换：

```bash
b=$(nsw__byte_value "$c")   # 每个字节 fork 一个子 shell
```

一个 6 字节的「工具」要 fork 6 次，整条命令里的标签加起来几十次。
实测对比（同一台机器，同一 shell 内循环 200 次 `nsw_width 工具`）：

| 写法 | 耗时 |
|---|---|
| `b=$(printf '%d' "'$c")`（每次 fork） | 572 ms |
| `printf -v b '%d' "'$c"`（不 fork） | 152 ms |

单看「取一次字节值」的裸开销差距更大：200 次里
命令替换 94 ms，`printf -v` 只要 2 ms。

**解法**：`printf -v` 直接写变量，不 fork。
函数改成把结果写进全局变量（`NSW_BYTE`），调用方直接读。

```bash
nsw__byte_value() {
  local v=0
  printf -v v '%d' "'$1" 2>/dev/null || v=0
  # ... 归一化 ...
  NSW_BYTE=$v
}
```

**注意**：这条只解决**宽度计算**这一路径。整条 `nsw status` 仍要 1.6 秒左右——
瓶颈是 `npm config get` / `pip config list` 的 CLI 启动开销（约 0.9 秒），
与 UI 无关。别把两件事混在一起说。

---

## 八、验证与测试

### 18. 手工验证脚本污染了用户的全局 gitconfig

**现象**：跑完一个手工写的验证脚本后，用户的 `~/.gitconfig` 里多出了：

```ini
[url "https://ghproxy.net/https://github.com/"]
	insteadOf = https://github.com/
	insteadOf = git@github.com:
```

接着 `git push` 全部失败（`Repository not found`），而脚本本身是绿的。

**根因**：git 默认把 `~/.gitconfig` 当全局配置。验证脚本直接调 `nsw use mirror`，
而 nsw 的 git 适配器**就是往全局 git 配置里写规则**——这不是 bug，是它的设计。
脚本没做隔离，等于拿用户真实的 git 配置当测试沙箱。

**解法**：任何手工跑 nsw 的验证脚本，必须先把全局配置指向临时文件：

```bash
export GIT_CONFIG_GLOBAL="$(mktemp -d)/gitconfig"
export GIT_CONFIG_SYSTEM=/dev/null
```

或者更省事：给脚本一个独立的 `HOME`，让 `~/.gitconfig` 落在临时目录里。

仓库自带的夹具已经这么做了，不用手写：

| 夹具 | 隔离方式 |
|---|---|
| `tests/windows/helpers.ps1` | `GIT_CONFIG_GLOBAL` + `GIT_CONFIG_SYSTEM=/dev/null` + 独立 `HOME` |
| `tests/helpers.bash` | 独立 `HOME` + 固定 `XDG_CONFIG_HOME` |

**顺带**：验证完顺手看一眼全局配置有没有残留，多半是被测工具「清理不干净」而不是
「测试没隔离」——两者现象一样，但修的地方不同：

```bash
git config --global --get-regexp '^url\.'
```

### 23. Windows 上 pip 的用户配置会写到当前工作目录

**现象**：跑完 Windows 测试后，仓库根多出一个 `pip/pip.ini`。

**根因**：pip 的用户配置目录由 `APPDATA` 决定。没重定向 `APPDATA` 时，
pip 会退回到**相对路径** `.\pip\pip.ini` —— 也就是当前工作目录。
测试夹具只重定向了 `HOME` / `USERPROFILE` / `XDG_CONFIG_HOME`，漏了 `APPDATA`。

**解法**：夹具里把 `APPDATA` 与 `LOCALAPPDATA` 一并指向临时目录
（见 `tests/windows/helpers.ps1`）。

**顺带**：bash 侧没有这个问题（pip 在 Linux 上的用户配置目录是 `~/.config/pip/`，
由 `HOME` 决定，已经被夹具重定向了）。

### 24. Pester 的 `BeforeAll` 写在 dot-source 的文件里 = 从未执行

**现象**：Windows 侧测试跑完后，**用户真实的 `~/.npmrc` 被删了**，
里面的代理设置也没了。git 的全局配置同样受影响。

**根因**：Pester 5 只在「发现阶段」扫描**测试文件本身**的 `BeforeAll` / `AfterAll`。
被 dot-source 进来的文件里的同名块**根本不会被注册**：

```powershell
# tests/windows/helpers.ps1
BeforeAll {
    $env:HOME = $script:NSWTestHome        # ← 从未执行
    $env:GIT_CONFIG_GLOBAL = ...
}

# tests/windows/test_core.Tests.ps1
BeforeAll {
    . (Join-Path $PSScriptRoot 'helpers.ps1')   # ← dot-source 本身执行了
}
```

于是隔离环境**从未生效**：测试直接写用户的真实 `~/.gitconfig` 与 `~/.npmrc`。
git 那边有 `Clear-NswGit` 兜底（切换时先清干净），所以看不出问题；
npm 那边 `npm config delete` 会**把键从所有层级里删掉**，
于是用户真实的 `~/.npmrc` 被清空并删除。

**解法**：隔离环境放在 `helpers.ps1` 的**顶层**（dot-source 时立即执行）。

顶层代码在 dot-source 的那一刻执行，也就是在「发现阶段」——
此时改环境变量对随后运行的用例同样有效。
清理则放在 `tests/windows/run-tests.ps1` 里（测试进程内部删不掉：
`PowerShell.Exiting` 事件在 `Invoke-Pester` 期间不触发）。

**顺带**：临时 HOME 的路径要**按进程固定**（`nsw-test-$PID`）。
每个测试文件都会 dot-source 一次 `helpers.ps1`，按文件新建就会留下一堆目录。

### 25. npm 的三层配置：`delete` 会动到所有层级

**现象**：`npm config delete proxy` 之后，用户项目目录里的 `.npmrc` 也少了键。

**根因**：npm 有三层配置，**读取时合并、越靠前优先级越高**：

| 层级 | 位置 |
|---|---|
| project | `<npm local prefix>/.npmrc` |
| user | `%USERPROFILE%/.npmrc` |
| global | `<prefix>/etc/npmrc` |

`npm config set`（不带 `--location`）只写 user 级，
但 `npm config delete`（同样不带 `--location`）会把键**从所有层级里删掉**。

而 npm 的 local prefix 是**从当前目录往上找** `package.json` / `node_modules` 得到的，
找不到就退回 home 目录 —— 于是「在仓库里跑 npm」的 project 级往往就是
用户主目录下的 `.npmrc`。

**解法**：夹具里两道防线（见 `tests/windows/helpers.ps1`）：

1. `npm_config_userconfig` 显式指定 user 级文件 → 写/读都不落到用户主目录
2. 把工作目录切到临时 HOME → local prefix 落在临时目录里，project 级也落在临时目录

**顺带**：bash 侧没有这个问题 —— npm 在 Linux 上的 user 配置目录是 `~/.npmrc`，
由 `HOME` 决定，已经被夹具重定向了；而 bash 侧的夹具不会删用户主目录下的文件
（npm 装在 WSL 里，`~` 是 Linux 的 home，不是 Windows 的）。

---

## 九、选路

### 26. 按清单顺序选镜像 = 把用户从 282 KB/s 送到 25 KB/s

**现象**：`nsw use default` 之后 git 明显变慢。用户反馈「本来直连 github.com 还不错」。

**根因**：旧实现按 `mirrors.conf` 里的优先级选镜像。那份清单是**某一天的静态快照**，
而镜像的可用性与速度随时间与网络剧烈变化。同一台机器上相隔 20 分钟的两次实测：

| 候选 | 上午实测 | 下午实测 |
|---|---|---|
| 直连 github.com | 282–300 KB/s | **12 KB/s**（10 秒都没传完） |
| ghproxy.imciel.com | 147–172 KB/s | **206 KB/s** |
| ghproxy.net（清单第一顺位） | 25–31 KB/s | **超时** |
| gh-proxy.com | 19–44 KB/s | 6.8 KB/s（被掐断） |

清单第一顺位 `ghproxy.net` 实测只有 25 KB/s —— 按清单顺序选，
就是**主动**把用户从 282 KB/s 送到 25 KB/s。工具成了负优化。

**更早的版本还犯过一个相反的错误**：把「官方源直连最快」写成常量。
那也是某一天的结论。同一台机器上，npm 官方源一会儿 1.59 MB/s、一会儿 42 KB/s，
而 npmmirror 一会儿 182 KB/s、一会儿 662 KB/s。**写死的结论和写死的顺序一样不可靠。**

**解法**：选路由**当下这一次实测**决定（`lib/route.sh` / `lib/windows/route.ps1`）。

三个关键点：

1. **直连也是候选**。实测里直连常常快过所有镜像，选中直连就**什么都不写** ——
   工具保持原生行为，既最快也不会因镜像/代理变动而失效。
2. **并发探测**。串行要等每个候选各超时一次（10s × 5 ≈ 50s），
   并发后总耗时 ≈ 最慢的那一个。
3. **测「传了多少字节」而不是「首包多快」**。首包快不代表传得快：
   实测 `gh-proxy.com` 首包 0.85s 看着不错，20s 只传回 95KB 就被掐断。

**完整性用 curl 退出码判定，不用字节数**：

| 退出码 | 含义 |
|---|---|
| 0 | 完整传完 |
| 18 | 部分文件（连接被中途掐断） |
| 28 | 超时（我们自己掐的，说明它慢） |

光看 HTTP 200 会把「掐断后只传了 1/3」当成可用。
也不能用「字节数 == 参考值」：pypi 的索引页内容因镜像而异
（tuna 391KB vs 直连 538KB），按字节数卡会误杀好镜像。

**顺带**：同速度下**完整传完的优先**。传不完的路线克隆大仓库会 `early EOF`，
「慢一点但能传完」比「快但会断」更可用。
