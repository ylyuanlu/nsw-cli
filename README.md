# nsw

> 让 `git` / `npm` / `pip` 走对通道：常驻配置只放确定性可用的镜像，代理作为加速项按需启用——代理关掉、端口变了，都不会让命令直接失败。

[![Platform](https://img.shields.io/badge/platform-macOS%20%7C%20Windows-lightgrey.svg)](#安装)
[![Shell](https://img.shields.io/badge/shell-bash%203.2%2B%20%7C%20PowerShell%205.1%2B-blue.svg)](#安装)
[![License](https://img.shields.io/badge/license-MIT-green.svg)](LICENSE)

`nsw`（Network Switch）解决一个很具体的问题：**代理客户端明明开着，终端里的 `git` 却完全不走代理。**

---

## 为什么需要它

macOS 的系统代理以 PAC 形式下发，而 PAC 依赖代理客户端自己的 DNS 劫持（fake-ip）来判定分流。命令行工具用系统 `getaddrinfo` 解析域名，拿到的是真实 IP，PAC 的判断等于失效。结果是浏览器访问 GitHub 正常，`git clone` 却卡在 0 字节。

Windows 上的成因类似但机制不同：系统代理由注册表 `HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings` 下发，PAC 同样依赖代理客户端的 fake-ip 劫持，命令行工具不读这套设置。

`nsw` 补的就是这一层。但这里有个容易踩空的地方：**git 没有条件配置**，`http.proxy` 一旦写进 `~/.gitconfig` 就是一个静态值，代理进程退出后 git 不会自动换路，只会报 `Failed to connect`。所以 `nsw` 的默认策略是：**常驻配置只写确定性可用的通道（镜像），代理仅作为加速项按需启用**。

## 特性

- **端口自动发现**：从系统代理设置中实时解析代理端口，代理重启、换节点后无需手动改配置
- **按工具差异化**：`git` 常驻镜像、`npm` 直连、`pip` 走镜像 —— 三者结论不同，实测支撑见下文
- **配置里不放易失的东西**：镜像在互联网上，和你的网络同生共死；本地代理进程会随时消失，所以只在 `nsw use proxy` / `nsw clone` 时启用
- **配置可诊断**：`doctor` 检查残留规则与失效代理，`test` 用真实请求验证是否生效
- **不引入运行时**：纯脚本，不用守护进程、不包装 `git`，只用系统自带的 `git` / `curl` / `nc`
- **双平台**：macOS 走 bash，Windows 走 PowerShell（5.1+），两套行为一致

## 安装

### macOS

要求 macOS（v0.1 仅支持），以及系统自带的 `git` / `curl` / `nc`。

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

### macOS 卸载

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
| Linux | 不支持 | 暂无对应实现 |

平台差异只出现在 `platform/`（macOS）与 `lib/windows/platform.ps1`（Windows）两层，核心逻辑不感知具体系统。

Windows 上代理发现的已知限制：目前解析注册表里的显式代理地址（`ProxyServer`，含 `http=` / `https=` 多协议格式）。PAC 模式下 `AutoConfigURL` 的 URL 能取到，但要真正执行 PAC 的 `FindProxyForURL` 才能确定分流结果，Windows 版暂未实现 —— 用 PAC 的客户端（Clash Verge、dev-sidecar 等）需要手动指定镜像，或改用 `nsw use proxy` 配合系统代理。


## 用法

命令在 macOS 与 Windows 上完全一致（macOS 用 `nsw`，Windows 用 `nsw` / `nsw.cmd`）。

```bash
nsw status                  # 系统代理状态 + 各工具当前通道
nsw use default             # 按出厂策略重新下发（git 镜像 / npm 直连 / pip 镜像）
nsw use proxy               # 点点开着、要全速时手动切到代理
nsw use mirror              # 全部工具强制走镜像
nsw use off                 # 全部工具直连（清空所有代理与镜像配置）
nsw use off npm             # 只切某一个工具
nsw use mirror gh-proxy.com # 指定镜像
nsw clone <url> [参数]       # 一次性自动选路：代理可用走代理，否则镜像（不看配置）
nsw bench                   # 探测各候选通道此刻是否可用
nsw doctor                  # 检查配置冲突与残留
nsw test git                # 用真实请求验证某个工具是否生效
```

日常只需要记住一条：**默认不用管**。镜像常驻，点点开着或关掉都不影响命令可用性；想要 1 MB/s 而不是 200 KB/s 时，用 `nsw use proxy` 或 `nsw clone`。

### 通道

| 通道 | 行为 |
|---|---|
| `default` | 每个工具各自的出厂策略（见下表） |
| `auto` | **下发时**一次性解析：代理可用则写代理，否则写镜像。它不会在 git 运行时切换，代理退出后仍需重新下发 |
| `proxy` | 强制代理；**探测不到代理时不写任何代理配置**，避免必然失败的连接 |
| `mirror` | 强制镜像 |
| `off` | 直连，清空全部配置 |

## 按工具差异化

给所有工具都配代理是错的。同一台机器、同一天实测：

| 工具 | 官方源直连 | 走代理 | 国内镜像 | 结论 |
|---|---|---|---|---|
| `git` | 11 KB/s | **1.0 MB/s** | 200 KB/s | 镜像常驻（不会失败），要全速用 `nsw clone` |
| `npm` | **1.59 MB/s** | 225 KB/s | — | 直连，配代理反而慢 7 倍 |
| `pip` | 58 KB/s | 16 KB/s | **299 KB/s** | 走镜像 |

原因：`github.com` 被墙，`registry.npmjs.org` 没有，而 `pypi.org` 本身就很慢。这也是 `nsw` 不做「一个开关全局生效」的原因。

`git` 为什么不常驻代理？代理比镜像快 5 倍，但它是个本地进程：点点退出、重启换端口、开机还没启动，配置里那条 `http.proxy` 就变成死地址，git 会直接报错而不是回退。**把「有时更快」存进磁盘，换来的是「有时完全不可用」。** 镜像没有这个问题。

出厂配置：

```ini
[tools]
git  = mirror    # 确定性优先；全速请用 nsw clone
npm  = off       # 官方源直连最快
pip  = mirror    # 清华源比官方源快 5 倍
```

## 配置

用户配置在 `~/.config/nsw/config.ini`（遵循 XDG），首次安装时从仓库内模板复制：

```ini
[global]
fallback = mirror        # auto 时代理不可用的降级方向
mirror   = ghproxy.net   # mirror 通道默认使用的镜像，可省略

[tools]
git  = mirror
npm  = off
pip  = mirror

[proxy]
probe_timeout = 20       # 探测超时（秒），镜像首包可能就要十几秒
```

镜像清单在 [`config/mirrors.conf`](config/mirrors.conf)，按优先级排列，每条带实测日期。`mirror` 通道取清单第一条，不会自动换下一个 —— 切换前用 `nsw bench` 确认哪条可用。

注意 `bench` 只验证 `info/refs` 是否可达，不能保证大仓库能完整传完；克隆中途报 `early EOF` 或 `429` 时，换清单里的下一条即可。

## 故障排查

先跑 `nsw doctor`，它会指出具体是哪种配置冲突。

| 现象 | 处理 |
|---|---|
| `status` 里出现 `proxy!` | 代理已退出但配置仍指向它，`nsw use default` 重新下发 |
| `git clone` 报 `Failed to connect` | 同上：`http.proxy` 指向了没人监听的端口 |
| `git clone` 报 `early EOF` | `nsw use default` 会补齐 `http.maxRequests=1` 等传输参数 |
| 输入 HTTPS 却走了 SSH | 历史遗留的 `insteadOf` 规则把协议改写了，`nsw use default` 会清理 |
| `git push` 报 `Repository not found` | 镜像通道的 `insteadOf` 也会改写 SSH 地址，push 前先 `nsw use off git`，推完 `nsw use default` 恢复 |
| 镜像 429 | 镜像限流，隔一会儿再试或换 `mirrors.conf` 里的下一条 |
| 想彻底还原 | `./uninstall.sh --restore`（macOS）/ `.\uninstall.ps1 --restore`（Windows） |
| Windows 上报「未知命令」 | 确认用的是完整命令名（`nsw status`）；若 `nsw.cmd` 是从别处手工拷贝的，重新执行 `.\install.ps1` 让它写入正确的 `NSW_ROOT` |
| Windows 上 `nsw` 不生效 | 安装后需**重开终端**让新 PATH 生效；或直接用 `%LOCALAPPDATA%\nsw\bin\nsw.cmd` |

更细的排查过程见 [docs/pitfalls.md](docs/pitfalls.md)。

## 开发

### macOS

```bash
# 依赖：brew install bats-core shellcheck
bats tests/          # 36 个用例
shellcheck -x bin/nsw install.sh uninstall.sh lib/*.sh lib/adapters/*.sh platform/*.sh
```

### Windows

```powershell
# 依赖：Install-Module Pester -MinimumVersion 5.0 -Force
pwsh -NoProfile -File tests/windows/run-tests.ps1       # 63 个用例
pwsh -NoProfile -File tests/windows/check-syntax.ps1    # PS 5.1 / 7 双版本语法检查
```

> 所有 `.ps1` 文件必须存为 **UTF-8 with BOM**。PowerShell 5.1 默认按 ANSI 读取无 BOM 的 UTF-8 文件，中文会变乱码并导致解析失败。
>
> `nsw.cmd` 必须保持 **纯 ASCII**。cmd.exe 按 ANSI 解析它，非 ASCII 注释会导致脚本崩溃。

### 目录结构

```
bin/nsw                 macOS 入口：参数解析、子命令分发
lib/core.sh             通道状态机、切换不变量
lib/config.sh           配置与镜像清单解析
lib/detect.sh           代理发现、端口与 HTTP 探测
lib/bench.sh            候选通道可用性检测
lib/doctor.sh           配置冲突与残留检查
lib/adapters/*.sh       各工具的 apply / clean / detect / verify
platform/darwin.sh      macOS 平台差异
config/                 出厂配置模板与镜像清单（两平台共用）
tests/                  bats 用例

nsw.ps1                 Windows 入口
nsw.cmd                 Windows 命令包装（避免符号链接的权限问题）
install.ps1             Windows 安装器
uninstall.ps1           Windows 卸载器
lib/windows/            Windows 核心层（config / detect / core / bench / doctor / ui）
lib/windows/adapters/   Windows 各工具适配器
tests/windows/          Pester 用例
```

设计约束：三个适配器共享同一套契约，平台差异只允许出现在 `platform/`（macOS）与 `lib/windows/platform.ps1`（Windows）。新增工具只需实现 `apply_proxy` / `apply_mirror` / `clean` / `detect` 四个函数。


提交前请确认上面两条命令都通过（CI 会重复检查一遍）。变更记录见 [CHANGELOG.md](CHANGELOG.md)；安全相关问题请按 [SECURITY.md](SECURITY.md) 私下报告，不要开公开 issue。

## License

[MIT](LICENSE)
