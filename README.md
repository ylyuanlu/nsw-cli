# nsw

> 让 `git` / `npm` / `pip` 走对通道：常驻配置只放确定性可用的镜像，代理作为加速项按需启用——代理关掉、端口变了，都不会让命令直接失败。

[![Platform](https://img.shields.io/badge/platform-macOS%20%7C%20Linux%20%7C%20Windows-lightgrey.svg)](#安装)
[![Shell](https://img.shields.io/badge/shell-bash%203.2%2B%20%7C%20PowerShell%205.1%2B-blue.svg)](#安装)
[![License](https://img.shields.io/badge/license-MIT-green.svg)](LICENSE)

`nsw`（Network Switch）解决一个很具体的问题：**代理客户端明明开着，终端里的 `git` 却完全不走代理。**

---

## 为什么需要它

macOS 的系统代理以 PAC 形式下发，而 PAC 依赖代理客户端自己的 DNS 劫持（fake-ip）来判定分流。命令行工具用系统 `getaddrinfo` 解析域名，拿到的是真实 IP，PAC 的判断等于失效。结果是浏览器访问 GitHub 正常，`git clone` 却卡在 0 字节。

Windows 上的成因类似但机制不同：系统代理由注册表 `HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings` 下发，PAC 同样依赖代理客户端的 fake-ip 劫持，命令行工具不读这套设置。

Linux 上没有 PAC 这一层，但问题一样存在：桌面环境的系统代理（GNOME 的 `gsettings`、KDE 的 `kioslaverc`）与 shell 里的 `http_proxy` 环境变量，命令行工具要么不读、要么读的是另一份。浏览器能走、终端不能走，是同一个病因的不同表现。

`nsw` 补的就是这一层。但这里有个容易踩空的地方：**git 没有条件配置**，`http.proxy` 一旦写进 `~/.gitconfig` 就是一个静态值，代理进程退出后 git 不会自动换路，只会报 `Failed to connect`。所以 `nsw` 的默认策略是：**常驻配置只写确定性可用的通道（镜像），代理仅作为加速项按需启用**。

## 特性

- **端口自动发现**：从系统代理设置中实时解析代理端口，代理重启、换节点后无需手动改配置
- **按实测择优**：`use default` 不是照着清单顺序写死一条路，而是**当场测速**再选 —— 同一台机器上，镜像的速度能差 10 倍以上，昨天的最快今天可能已经是最慢
- **直连也是候选**：实测里直连常常比所有镜像都快，选中直连就**什么都不写**，工具保持原生行为
- **按工具差异化**：`git` / `npm` / `pip` 各测各的家族，三者结论不同，实测支撑见下文
- **配置里不放易失的东西**：镜像在互联网上，和你的网络同生共死；本地代理进程会随时消失，所以只在 `nsw use proxy` / `nsw clone` 时启用
- **配置可诊断**：`doctor` 检查残留规则与失效代理，`test` 用真实请求验证是否生效
- **不引入运行时**：纯脚本，不用守护进程、不包装 `git`，只用系统自带的 `git` / `curl`（`nc` 缺失时退回 bash 内建探测）
- **三平台**：macOS / Linux 走 bash，Windows 走 PowerShell（5.1+），行为一致

## 安装

### macOS / Linux

要求 macOS 或 Linux，以及 `git` / `curl`。`nc` 只在 macOS 上是必需的（系统自带）；Linux 上没有也会自动改用 bash 内建的 `/dev/tcp` 探测端口。

```bash
git clone https://github.com/ylyuanlu/nsw-cli ~/Workspace/nsw
cd ~/Workspace/nsw && ./install.sh
```

装之前可以先看一眼它会做什么（只读，不改任何文件）：

```bash
./install.sh --check
```

不想 clone 的话，可以下载 tarball 后本地执行（安装器需要仓库里的 `config/` 与 `bin/`，所以不能只下载 `install.sh` 单个文件）：

```bash
mkdir -p ~/Workspace/nsw && \
  curl -fsSL https://codeload.github.com/ylyuanlu/nsw-cli/tar.gz/refs/heads/main \
    | tar xz --strip-components=1 -C ~/Workspace/nsw && \
  ~/Workspace/nsw/install.sh
```

> 不要用 `curl … install.sh | bash`：管道执行时安装器拿不到同仓库的 `config/nsw.conf` 与 `bin/nsw`，安装无法完成。安装器会明确拒绝这种执行方式。

安装会做四件事：备份将被修改的配置、创建 `~/.config/nsw/config.ini`、把 `nsw` 软链到 `~/.local/bin`、向 shell profile 追加一段加载语句（幂等，可重复执行）。

> **集成块写进哪个文件，由你的登录 shell 决定**，不是按平台写死：安装器先查系统账户库（macOS `dscl` / Linux `getent`）拿到登录 shell，再写它自己会读的那个文件。Ubuntu 默认 bash → 写 `~/.bashrc`；装了 zsh 但登录 shell 还是 bash → 仍写 `~/.bashrc`，绝不写 `~/.zshrc`（终端不读它，写了不生效）。macOS 的 Terminal 起的是登录 shell，bash 用户写 `~/.bash_profile`。
>
> fish / csh 这类语法与 POSIX sh 不同的 shell 不自动写（POSIX 片段会让它们启动报错），改为打印该 shell 专用的手动步骤。

### macOS / Linux 卸载

```bash
cd ~/Workspace/nsw
./uninstall.sh             # 移除软链与 shell 集成，保留配置和备份
./uninstall.sh --restore   # 额外从最近的备份还原 git / npm / pip 配置
```

### Windows

要求 Windows 10/11 + PowerShell 5.1（系统自带）。`git` 必须存在；`npm` / `pip` 缺失只提示不阻断 —— 缺了只是对应适配器不生效，不影响其余功能。

```powershell
git clone https://github.com/ylyuanlu/nsw-cli $env:USERPROFILE\Workspace\nsw
cd $env:USERPROFILE\Workspace\nsw
.\install.ps1
```

装之前可以先看一眼它会做什么（只读，不改任何文件）：

```powershell
.\install.ps1 --check
```

安装会做四件事：备份将被修改的配置、创建 `~/.config/nsw/config.ini`、把 `nsw.cmd` 放到 `%LOCALAPPDATA%\nsw\bin`、把该目录加入用户 PATH（幂等，可重复执行）。

> Windows 上不用符号链接：创建符号链接需要管理员权限或开启开发者模式，普通用户装不上。`nsw.cmd` 是零依赖的包装脚本，任何用户都能用。

> 备份时会写一份 `manifest.tsv` 记录「备份文件名 → 原始路径」。pip 的配置位置由 pip 自己决定（有多个候选），靠文件名反推不可靠，`--restore` 优先读 manifest。

### Windows 卸载

```powershell
cd $env:USERPROFILE\Workspace\nsw
.\uninstall.ps1             # 移除命令入口与 PATH，保留配置和备份
.\uninstall.ps1 --restore   # 额外从最近的备份还原 git / npm / pip 配置
```

### 平台支持

| 平台 | 状态 | 代理发现方式 |
|---|---|---|
| macOS | v0.1 起支持 | `scutil --proxy`（PAC 解析） |
| Windows | v0.2 起支持 | 注册表 `ProxyEnable` / `ProxyServer` / `AutoConfigURL` |
| Linux | v0.3 起支持 | 环境变量 → GNOME `gsettings` → KDE `kioslaverc` |

平台差异只允许出现在 `platform/` 下的三个文件里（`darwin.sh` / `linux.sh` / `windows.ps1`），核心逻辑不感知具体系统。

Linux 上没有 macOS 那样唯一的「系统代理」入口——同一台机器上可能同时存在多个来源（shell 里 export 的环境变量、桌面环境的系统代理开关、KDE 配置）。`nsw` 会依次收集这些候选端点，**优先采用端口正在监听的那个**：残留的失效环境变量不会盖掉一个活着的系统代理。全部候选都不通时，仍会报出端点，好让 `status` 标注 `proxy!` 而不是谎称「未开启」。

各平台的已知限制：

- **PAC 不做 `FindProxyForURL` 解析**（Windows / Linux）——能读到 PAC 地址但不能确定分流结果。用 PAC 的客户端（Clash Verge、dev-sidecar 等）需手动指定镜像，或改用 `nsw use proxy` 配合系统代理。
- **SOCKS 端点不参与**（Linux）——`nsw` 写进各工具配置的是 HTTP 代理，写 SOCKS 会连不通，因此 `socks5://` 开头的环境变量会被跳过。
- **端口探测不依赖 `nc`**（Linux）——最小安装常常没有 netcat，此时自动改用 bash 内建的 `/dev/tcp` 探测，功能不受影响。


## 用法

命令在 macOS、Linux 与 Windows 上完全一致（macOS / Linux 用 `nsw`，Windows 用 `nsw` / `nsw.cmd`）。

```bash
nsw status                  # 系统代理状态 + 各工具当前通道
nsw use default             # 按出厂策略重新下发（每个工具当场测速择优）
nsw use proxy               # 点点开着、要全速时手动切到代理
nsw use mirror              # 全部工具强制走镜像（也按实测挑最快的那条）
nsw use off                 # 全部工具直连（清空所有代理与镜像配置）
nsw use off npm             # 只切某一个工具
nsw use mirror gh-proxy.com # 指定镜像
nsw clone <url> [参数]       # 一次性自动选路：实测后取最快的一条（不看配置）
nsw bench [github|npm|pypi]  # 实测各候选路线此刻的速度并排序
nsw doctor                  # 检查配置冲突与残留
nsw test git                # 用真实请求验证某个工具是否生效
```

日常只需要记住一条：**默认不用管**。`use default` 会自己测速择优；想要 1 MB/s 而不是 200 KB/s 时，用 `nsw use proxy` 或 `nsw clone`。

### 输出长什么样

所有命令共用一套视觉规范：横幅 → 小节 → 条目，缩进只有 2 / 4 两级，颜色只用来表达状态。

```
  nsw 0.3.0  全景：系统代理 + 各工具当前通道

  环境
    平台       Ubuntu 24.04.4 LTS (x86_64)
    系统代理   未开启
    代理状态   未运行

  工具
    工具     当前通道       生效方式
    ────────────────────────────────────────────────────────
    git      mirror         镜像 ghproxy.imciel.com [auto（实测择优）]
    npm      off            直连 [off]
    pip      mirror         镜像 tuna [auto（实测择优）]

  说明
    · 系统代理只管浏览器：命令行工具不读 PAC，必须显式配置——这正是 nsw 的作用。
    · auto = 每次下发都实测直连与各镜像，取当下最快的；想看实测结果用 nsw bench。
```

| 符号 | 含义 |
|---|---|
| `✓` | 已完成 / 检查通过 |
| `✗` | 失败 |
| `⚠` | 警告 |
| `○` | 计划中的动作（`--check` 预检模式） |
| `·` | 说明性文字 |

> **表格为什么能对齐**：CJK 一个字占 2 列、3 字节，而 `printf '%-10s'` 按字节补齐，
> 直接用会让中英文混排的列错开。`nsw` 自己算显示宽度（按 Unicode East Asian Width），
> 所以 `工具` 和 `git` 会被补到**同一屏幕列**。
>
> 宽字符区间表以 Unicode 的 `EastAsianWidth` 为唯一真源，bash 与 PowerShell **内嵌同一份**，
> 并共用 `tests/fixtures/wide_widths.tsv` 这份期望值做验收——任一端算错都会在 CI 里露出来。
> 这条规则由 `tests/test_ui.bats` 与 `tests/windows/test_ui.Tests.ps1` 锁定。

### 通道

| 通道 | 行为 |
|---|---|
| `default` | 每个工具各自的出厂策略（见下表） |
| `auto` | **下发时**当场测速：在「直连 / 各镜像」里挑当下最快的一条。选直连就什么都不写 |
| `proxy` | 强制代理；**探测不到代理时不写任何代理配置**，避免必然失败的连接 |
| `mirror` | 强制镜像（不指定镜像名时，实测挑当前最快的那个） |
| `off` | 直连，清空全部配置 |

## 选路靠实测，不靠清单顺序

这是本工具存在的主要理由。

镜像的可用性与速度**随时间与网络变化**。同一台机器上，两次实测（相隔 20 分钟）的结果可以完全相反：

| 候选 | 第一次实测 | 第二次实测 |
|---|---|---|
| 直连 github.com | 282–300 KB/s | **12 KB/s**（10 秒都没传完） |
| ghproxy.imciel.com | 147–172 KB/s | **206 KB/s** |
| ghproxy.net | 25–31 KB/s | **超时** |
| gh-proxy.com | 19–44 KB/s | 6.8 KB/s（被掐断） |

注意 `ghproxy.net` 在清单里是**第一顺位**。按清单顺序选，就是把用户从 300 KB/s 送到 25 KB/s —— 工具成了负优化。

所以 `nsw use default` 的流程是：

1. 列出候选：直连 + 该家族清单里的每个镜像
2. **并发**测速（总耗时 ≈ 最慢的那个候选，而不是各候选超时之和）
3. 按实测速度排序，选最快的；同速度下完整传完的优先（传不完的克隆大仓库会 `early EOF`）
4. 选直连 → **什么都不写**（工具保持原生行为）；选镜像 → 写镜像规则

想看每次的实测结果：

```
  nsw 0.3.0  候选路线实测（github）

  源
    源                       速度 KB/s  大小
    ────────────────────────────────────────────────────────
    ghproxy.imciel.com          165.3    273
    ghproxy.net                  38.8    273
    gh-proxy.com                  8.8     88  超时
    ghfast.top               超时
    直连                     超时
    代理                     ✗ 未运行

    ✓ 最快：ghproxy.imciel.com（165 KB/s）
    ⚠ 3/6 条路线可用
    · nsw use default 会按这个实测结果选路（而不是按 mirrors.conf 的顺序）
```

## 按工具差异化

给所有工具都配代理是错的。同一台机器、同一天实测：

| 工具 | 官方源直连 | 走代理 | 国内镜像 | 结论 |
|---|---|---|---|---|
| `git` | 11 KB/s | **1.0 MB/s** | 200 KB/s | 镜像常驻（不会失败），要全速用 `nsw clone` |
| `npm` | **1.59 MB/s** | 225 KB/s | — | 直连，配代理反而慢 7 倍 |
| `pip` | 58 KB/s | 16 KB/s | **299 KB/s** | 走镜像 |

原因：`github.com` 被墙，`registry.npmjs.org` 没有，而 `pypi.org` 本身就很慢。这也是 `nsw` 不做「一个开关全局生效」的原因。

`git` 为什么不常驻代理？代理比镜像快 5 倍，但它是个本地进程：点点退出、重启换端口、开机还没启动，配置里那条 `http.proxy` 就变成死地址，git 会直接报错而不是回退。**把「有时更快」存进磁盘，换来的是「有时完全不可用」。** 镜像没有这个问题。

### 镜像只管拉，推送走原地址

镜像只提供读转发，**不接受 push**。而 `insteadOf` 对 fetch 与 push 同时生效，
所以只用 `insteadOf` 的话，`git push` 也会被改写到镜像地址，报 `Repository not found`。

`nsw` 因此在写镜像规则的同时，补两条 `pushInsteadOf` 恒等规则，把 push 放回真实 GitHub：

| | 用的规则 | 实际地址 |
|---|---|---|
| `git clone` / `fetch` / `pull` | `insteadOf` | 镜像 |
| `git push` | `pushInsteadOf` | 真实 GitHub |

验证方法：

```bash
git remote get-url origin         # fetch 用的地址（镜像）
git remote get-url --push origin  # push 用的地址（GitHub）
```

代价是 push 需要能直连 GitHub（或改用 `nsw use proxy` 走代理）。
这是对的取舍——镜像本来就不支持推送。

出厂配置：

```ini
[tools]
git  = auto       # 实测择优：直连最快就什么都不写（git 保持原生）
npm  = off        # 官方源直连最快（1.59MB/s），走代理反而慢 7 倍
pip  = auto       # 实测择优：官方源与清华镜像谁快用谁
```

`npm` 为什么固定直连、不参与择优？因为它的结论与另外两个工具相反（官方源没被墙，直连最快），
而且 npm 的镜像源（`registry.npmmirror.com`）与官方源的可用性差异很大，
固定成一种不如让用户自己 `nsw use mirror npmmirror` 切换。`git` 与 `pip` 的镜像/直连差异
随网络环境剧烈波动，所以交给实测。

## 配置

用户配置在 `~/.config/nsw/config.ini`（遵循 XDG），首次安装时从仓库内模板复制：

```ini
[global]
fallback = mirror        # auto 实测全灭时的降级方向
mirror   = ghproxy.net   # mirror 通道默认使用的镜像，可省略

[tools]
git  = auto
npm  = off
pip  = auto

[proxy]
probe_timeout = 20       # 探测超时（秒），镜像首包可能就要十几秒

[route]
probe_timeout = 10       # 测速窗口（秒）。并发探测，总耗时 ≈ 最慢的那个候选
```

镜像清单在 [`config/mirrors.conf`](config/mirrors.conf)，按优先级排列，每条带实测日期。
清单里的优先级**只决定清单内的排序，不决定选谁** —— 真正选谁由实测速度决定。
想知道此刻谁最快，跑 `nsw bench`；想固定用某一条，`nsw use mirror <名字>`。

`bench` 测的是「固定窗口内传了多少字节」，所以它反映的是真实体感速度，
而不只是「能不能连通」。注意 `bench` 的窗口是 10 秒：窗口内没传完的路线会被标成
`超时` 或 `中途被掐断`，克隆大仓库时这类路线容易 `early EOF`。

## 故障排查

先跑 `nsw doctor`，它会指出具体是哪种配置冲突。

| 现象 | 处理 |
|---|---|
| `status` 里出现 `proxy!` | 代理已退出但配置仍指向它，`nsw use default` 重新下发 |
| `git clone` 报 `Failed to connect` | 同上：`http.proxy` 指向了没人监听的端口 |
| `git clone` 报 `early EOF` | `nsw use default` 会补齐 `http.maxRequests=1` 等传输参数 |
| 输入 HTTPS 却走了 SSH | 历史遗留的 `insteadOf` 规则把协议改写了，`nsw use default` 会清理 |
| `git push` 报 `Repository not found` | 镜像不支持推送，旧配置的 `insteadOf` 把 push 地址也劫持到了镜像。`nsw use mirror` 重新下发即可（会补上 `pushInsteadOf`，让 push 走真实 GitHub） |
| 镜像 429 | 镜像限流，隔一会儿再试；`nsw bench` 看现在哪条最快 |
| 选了某条镜像后变慢了 | 那条镜像此刻就是慢的。`nsw use default` 会重新实测择优 |
| Linux 上 `status` 显示「系统代理 未开启」 | 代理客户端没开系统代理，或它只设了环境变量 —— `env | grep -i proxy` 确认；代理客户端开了但这里看不到，说明它既没写 `gsettings` 也没设环境变量 |
| Linux 上代理端口对但探测不到 | 该端口只监听 IPv6 / 非回环地址时探测不到；`nsw status` 的「代理状态」一栏会显示实际用的端点 |
| 想彻底还原 | `./uninstall.sh --restore`（macOS / Linux）/ `.\uninstall.ps1 --restore`（Windows） |
| Windows 上报「未知命令」 | 确认用的是完整命令名（`nsw status`）；若 `nsw.cmd` 是从别处手工拷贝的，重新执行 `.\install.ps1` 让它写入正确的 `NSW_ROOT` |
| Windows 上 `nsw` 不生效 | 安装后需**重开终端**让新 PATH 生效；或直接用 `%LOCALAPPDATA%\nsw\bin\nsw.cmd` |

更细的排查过程见 [docs/pitfalls.md](docs/pitfalls.md)。

## 开发

### macOS / Linux

```bash
# macOS: brew install bats-core shellcheck
# Linux: sudo apt install shellcheck python3-pip
#        bats 建议按 CI 的方式克隆 bats-core v1.14（发行版仓库里的版本偏旧）
bats tests/          # 91 个用例
shellcheck -x bin/nsw install.sh uninstall.sh lib/*.sh lib/adapters/*.sh platform/*.sh
```

### Windows

```powershell
# 依赖：Install-Module Pester -MinimumVersion 5.0 -Force
pwsh -NoProfile -File tests/windows/run-tests.ps1       # 94 个用例
pwsh -NoProfile -File tests/windows/check-syntax.ps1    # PS 5.1 / 7 双版本语法检查
```

> 所有 `.ps1` 文件必须存为 **UTF-8 with BOM**。PowerShell 5.1 默认按 ANSI 读取无 BOM 的 UTF-8 文件，中文会变乱码并导致解析失败。
>
> `nsw.cmd` 必须保持 **纯 ASCII**。cmd.exe 按 ANSI 解析它，非 ASCII 注释会导致脚本崩溃。

### 目录结构

```
platform/                 平台层：三个平台各一个文件，只放系统代理发现
  darwin.sh               macOS    scutil --proxy
  linux.sh                Linux    环境变量 → GNOME gsettings → KDE kioslaverc
  windows.ps1             Windows  注册表 Internet Settings

bin/nsw                   bash 入口（macOS / Linux）：参数解析、子命令分发
lib/core.sh               通道状态机、切换不变量
lib/config.sh             配置与镜像清单解析
lib/detect.sh             代理发现、端口与 HTTP 探测
lib/route.sh              选路层：并发测速各候选路线，按实测速度择优
lib/bench.sh              候选路线实测与排序
lib/doctor.sh             配置冲突与残留检查
lib/profile.sh            shell 启动文件探测（按登录 shell 选，不按平台写死）
lib/ui.sh                 输出层：颜色 · 符号 · 显示宽度 · 列对齐
lib/adapters/*.sh         各工具的 apply / clean / detect / verify
config/                   出厂配置模板与镜像清单（三平台共用）
tests/                    bats 用例
tests/fixtures/           两端共用的期望值（如宽字符的显示列数）

nsw.ps1                   Windows 入口
nsw.cmd                   Windows 命令包装（见下）
install.ps1               Windows 安装器
uninstall.ps1             Windows 卸载器
lib/windows/              Windows 核心层（config / detect / route / core / bench / doctor / ui）
lib/windows/adapters/     Windows 各工具适配器
tests/windows/            Pester 用例
```

**两套实现的关系**：bash 版（macOS / Linux）**共用同一份核心层**，只有系统代理发现随平台不同，所以平台差异抽到 `platform/` 下；PowerShell 版（Windows）核心层整层重写，不与 bash 共用，但平台层的角色完全对等——`platform/windows.ps1` 就是 Windows 的平台层。

设计约束：三个适配器共享同一套契约，平台差异只允许出现在 `platform/` 下的三个文件里。新增工具只需实现 `apply_proxy` / `apply_mirror` / `clean` / `detect` 四个函数。

**为什么 Windows 需要 `.cmd` 包装**：Windows 的 `PATHEXT` 里没有 `.PS1`，所以 cmd 找不到 `.ps1` 文件——`.cmd` 在列表里，它才是"能被 PATH 找到的那个入口"。`nsw.cmd` 只有几行，负责把参数转交给 `nsw.ps1`；仓库里它是模板，`install.ps1` 安装时复制到 `%LOCALAPPDATA%\nsw\bin\` 并把 `NSW_ROOT` 写死成实际安装目录。`.cmd` 必须保持**纯 ASCII**——cmd.exe 按 ANSI 解析，非 ASCII 注释会导致脚本崩溃。


提交前请确认上面各平台的检查都通过（CI 会在 macOS / Linux / Windows 各跑一遍）。变更记录见 [CHANGELOG.md](CHANGELOG.md)；安全相关问题请按 [SECURITY.md](SECURITY.md) 私下报告，不要开公开 issue。

## License

[MIT](LICENSE)
