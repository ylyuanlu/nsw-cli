# Changelog

格式参考 [Keep a Changelog](https://keepachangelog.com/zh-CN/1.1.0/)，版本号遵循 [语义化版本](https://semver.org/lang/zh-CN/)。

## [未发布]

> 发布时把标题改成 `## [0.3.0] - YYYY-MM-DD`，并在文末补上对应的 release 链接。

### 新增

- **Linux 支持（v0.3）**：bash 版新增 `platform/linux.sh`，与 macOS 版共用核心层与适配器
  - 代理发现按可靠性依次收集三个来源：代理环境变量 → GNOME `gsettings` → KDE `kioslaverc`
  - 多个候选端点并存时**优先采用端口正在监听的那个**：残留的失效环境变量不会盖掉活着的系统代理
  - 全部候选都不通时仍报出端点，让 `status` 标注 `proxy!` 而不是谎称「未开启」
  - `install.sh` 平台闸门放开到 macOS + Linux；`install.sh` / `uninstall.sh` 的 shell 配置候选增加 `~/.profile`
  - `nc` 在 Linux 上降为可选依赖（缺失时安装器只提示，不阻断）
  - 新增 `tests/test_linux_platform.bats`（8 个 Linux 专有用例），bats 用例总数 36 → 44
  - CI 新增 `linux` 档（ubuntu-22.04 / ubuntu-24.04），跑 shellcheck + bats
- **选路改为「实测择优」**（本工具存在的主要理由，此前最大的缺口）：
  `nsw use default` / `use auto` / `use mirror` / `nsw clone` 改为**当场测速再选**，
  不再按 `mirrors.conf` 的清单顺序写死一条路。
  - 清单里的优先级只是某一天的静态快照。同一台机器上相隔 20 分钟的两次实测可以完全相反：
    直连从 282 KB/s 掉到 12 KB/s（10 秒都没传完），清单第一顺位的 `ghproxy.net`
    从 25 KB/s 变成超时 —— 按清单顺序选就是把用户从 300 KB/s 送到 25 KB/s，工具成了负优化
  - **直连也是候选**：实测里直连常常快过所有镜像，选中直连就**什么都不写**，
    工具保持原生行为（最稳，也不会因镜像/代理变动而失效）
  - **并发探测**：串行要等每个候选各超时一次（10s × 5 ≈ 50s），并发后总耗时 ≈ 最慢的那个
  - 测速判据：固定窗口内传了多少字节（字节/秒），而不是首包时间
    ——首包快不代表传得快（实测 gh-proxy.com 首包 0.85s，20s 只传回 95KB 就被掐断）
  - 完整性用 **curl 退出码**判定（0=传完 / 18=被掐断 / 28=超时），
    不用字节数：pypi 索引页内容因镜像而异（tuna 391KB vs 直连 538KB），按字节数卡会误杀好镜像
  - 同速度下**完整传完的优先**：传不完的路线克隆大仓库会 `early EOF`
  - 新增 `lib/route.sh`（bash）与 `lib/windows/route.ps1`（PowerShell）：
    选路层，两端语义一致
  - `config/mirrors.conf` 新增 `[probe]` 段：各家族的测速载荷路径与参考字节数
  - `nsw bench` 改为输出**实测速度**并按快慢排序，标出最快的那条
    （旧版只探测「能不能通」，全部返回 200 时用户无从判断该选哪个）
  - `nsw bench` 新增家族参数：`nsw bench github|npm|pypi`（默认 github）
  - `nsw status` 的意图列改为 `auto（实测择优）`，说明里给出 `nsw bench` 的提示
  - 新增 `tests/test_route.bats`（12 个用例）与 `tests/windows/test_route.Tests.ps1`（12 个用例），
    锁定「按实测速度选」而非「按清单顺序选」
  - 出厂策略：`git` 与 `pip` 改为 `auto`（实测择优），`npm` 保持 `off`
    —— npm 的结论与另两个工具相反（官方源没被墙，直连最快），且镜像源可用性差异大，
    固定成一种不如让用户自己 `nsw use mirror npmmirror` 切换

### 修复

- **Windows 侧测试从未真正隔离用户环境**（坑 24）：`BeforeAll` 写在被 dot-source 的
  `tests/windows/helpers.ps1` 里时，Pester 5 **根本不会执行它**
  （Pester 只在「发现阶段」扫描测试文件自身的 `BeforeAll` / `AfterAll`）。
  于是隔离环境从未生效，测试直接写用户真实的 `~/.gitconfig` 与 `~/.npmrc` ——
  实测跑完一轮 Pester 后，用户真实的 `~/.npmrc` 被删了。
  现在隔离环境放在 `helpers.ps1` 的顶层（dot-source 时立即执行），
  临时 HOME 按进程固定并在 `run-tests.ps1` 结束时清理
- **npm 的三层配置会互相牵连**（坑 25）：`npm config delete`（不带 `--location`）
  会把键**从所有层级里删掉**，而 npm 的 project 级 `.npmrc` 是从当前目录往上找
  `package.json` 得到的，在仓库里跑就可能落到用户主目录。
  夹具现在显式指定 `npm_config_userconfig` 并把工作目录切到临时 HOME
- **Windows 上 pip 的用户配置会写到当前工作目录**（坑 23）：
  没重定向 `APPDATA` 时，pip 会退回到相对路径 `.\pip\pip.ini`（写进仓库根）。
  夹具现在一并重定向 `APPDATA` 与 `LOCALAPPDATA`
- **`nsw use default` 可能让工具变慢**（本工程存在的理由，此前没做到）：
  旧实现按 `mirrors.conf` 的清单顺序选镜像，而清单里的优先级只是某一天的静态快照。
  实测（2026-12-13）清单第一顺位的 `ghproxy.net` 只有 25 KB/s，
  而同机实测的 `ghproxy.imciel.com` 有 172 KB/s、直连有 282 KB/s ——
  「按清单顺序选」把用户从 282 KB/s 送到 25 KB/s，工具成了负优化。
  现在改为实测择优（详见上方「选路改为实测择优」）
- **镜像通道不再劫持 `git push`**（坑 16，最严重的一个）：`insteadOf` 对 fetch 与 push 同时生效，
  而镜像只提供读转发、不接受 push——旧实现下 `git push` 会被改写到镜像地址，报 `Repository not found`。
  现在镜像通道同时写两条 `pushInsteadOf` 恒等规则：fetch 走镜像，push 走真实 GitHub。
  两条都要写（只写 https 那条，`git@github.com:` 形式的 push 仍会被劫持）
- `doctor` 新增一条检查：push 路径是否被镜像规则劫持。缺 `pushInsteadOf` 时报出来并提示重新下发
- `doctor` 的「HTTPS→SSH 改写残留」检查不再误报 `pushInsteadOf`（它的 section 名同样以 `url.git@github.com:` 开头）
- `docs/pitfalls.md` 新增坑 18：手工验证脚本必须先隔离 `GIT_CONFIG_GLOBAL`，否则会污染用户真实的 `~/.gitconfig`（仓库自带的 bats / Pester 夹具早已这么做了）
- **shell 集成块不再写进终端不读的文件**（坑 19）：安装器原先按一份跨平台写死的清单挑
  启动文件（`~/.zshrc` → `~/.bash_profile` → `~/.bashrc` → `~/.profile` 取第一个存在的），
  与用户实际用的 shell 无关。Ubuntu 上装了 zsh 的机器通常同时有 `~/.zshrc` 和 `~/.bashrc`，
  集成块于是被写进 `~/.zshrc`——而 bash 只读 `~/.bashrc`，命令装了却用不了。
  现在改为「先认登录 shell（系统账户库 → `$SHELL`），再写它自己会读的那个文件」
  - Ubuntu 默认 bash → `~/.bashrc`；装了 zsh 但登录 shell 仍是 bash → 仍写 `~/.bashrc`
  - macOS 的 Terminal 起登录 shell → bash 用户写 `~/.bash_profile` / `.bash_login` / `.profile`（取已存在的那个）
  - fish / csh / tcsh 语法与 POSIX sh 不同，不自动写（POSIX 片段会让它们启动报错），改为打印该 shell 专用的手动步骤
  - 新增 `lib/profile.sh` 承载这段探测逻辑；`install.sh` 与 `uninstall.sh` 共用，避免两处清单漂移
  - 新增 `tests/test_profile.bats`（14 个用例），bats 用例总数 49 → 63

### 变更

- **选路语义**：`auto` 从「代理活着就用代理，否则用清单第一的镜像」改为
  「当场测速，在直连与各镜像里挑最快的一条」；
  `mirror` 通道（不指定镜像名时）同样改为实测挑最快的那个。
  `nsw clone` 也是一次性实测择优，代理在其中作为候选参与比较
- **输出层整体重做**：统一「横幅 → 小节 → 条目」结构，缩进只有 2 / 4 两级，
  颜色只用来表达状态（✓ 通过 ✗ 失败 ⚠ 警告 ○ 计划中 · 说明）。
  安装器、卸载器、`status` / `use` / `clone` / `test` / `bench` / `doctor` 全部改版，
  PowerShell 侧同步同一套规范（两侧输出结构逐行一致）
  - **表格对齐改为按显示宽度计算**：CJK 一个字占 2 列、3 字节，而 `printf '%-10s'`
    按字节补齐，中英文混排的列会错开（旧 `bench` 表头实测差 2 列）。
    新增 `nsw_width`（bash：纯 bash 解 UTF-8 字节；PowerShell：码点区间判断），
    按 Unicode East Asian Width 算显示列数
    - 宽度计算**不依赖 awk**：awk 各实现对 `length()` / `substr()` 的字节语义
      处理不一致（gawk 给「工具」4 列，mawk 与 BSD awk 给 2 列），
      macOS 上会用 BSD awk，列会全错开
    - bash 3.2（macOS 自带）对高位字节返回**有符号**值（0xE5 → -27），
      不归一化到 0..255 就会把 CJK 首字节误判成 ASCII，宽度整个算错
    - 判「是不是数字」时不能漏掉负号：`[!0-9]` 会把 `-27` 整条丢掉，
      所有高位字节退化成 0 → 全被当成 ASCII → 宽度 = 字节数
    - 扫描越界读到空串时变量必须先给初值：`printf` 失败会让它保持未定义，
      调用方开着 `set -u` 时整个命令直接非零退出（与 UI 无关，极难定位）
  - 表头与数据行共用同一套列宽算法（`nsw__row_core` / `Get-NswRowText`），
    从结构上保证两行的内容起始列一致
  - 宽度计算会跳过 ANSI 转义序列，否则带颜色的单元格会被算宽好几列
  - `install.sh` / `install.ps1` 不再自带一套 `step`/`say`/`die`，改用共用的 UI 层；
    `--check` 预检模式用 ○ 标记计划中的动作，区别于已完成的 ✓
  - 版本号上移到 UI 层（横幅与 `--version` 共用一份），消除两处定义
  - 新增 `tests/test_ui.bats`（15 个用例）与 `tests/windows/test_ui.Tests.ps1`（10 个用例），
    锁定显示宽度、CJK 对齐、字节值符号归一、越界安全、缩进层级与 stderr 无泄漏；
    bats 用例总数 63 → 78，Pester 用例总数 71 → 81
- **平台层归位到 `platform/`**：`lib/windows/platform.ps1` → `platform/windows.ps1`。三个平台的平台层现在都在同一个目录下（`darwin.sh` / `linux.sh` / `windows.ps1`），一眼能看全「哪些差异是平台造成的」。bash 版核心层跨 macOS / Linux 共用，PowerShell 版核心层整层重写不共用——这个结构差异保持不变
- 端口探测不再强依赖 `nc`：缺 `nc` / `ncat` 时改用 bash 内建的 `/dev/tcp`（Linux 最小安装常常没有 netcat）。macOS 上 `nc` 存在时行为不变
- `nsw_hostport_from_url` 放宽为接受主机名（`proxy.local:7890` 这类写法在 Linux 上很常见）
- README：平台表补 Linux、补充多来源择优与已知限制、安装段改为「macOS / Linux」、徽章与目录结构同步；新增「两套实现的关系」与「为什么 Windows 需要 `.cmd` 包装」的说明
- 文档三平台同步：`SECURITY.md` 的支持范围与读写 / 联网行为、Issue 模板的环境采集命令都覆盖 macOS / Linux / Windows
- `install.sh` 依赖缺失提示不再写死「macOS 自带的 git/curl/nc」（Linux 上只需 git / curl）

### 修复

- **Windows 侧表格在带颜色的单元格上会错列**：`nsw status` 在代理失效时
  把通道名染成黄色（`proxy!`），而 PowerShell 的宽度计算**没跳过 ANSI 转义序列**，
  `ESC[33m` 被算成 5 列，「生效方式」整列跟着歪——这正是「输出文本不对齐」的来源之一。
  bash 侧原本就跳过了，两端行为不一致
- **两端的宽字符区间表既不互相一致，也不符合 Unicode 标准**：bash 与 PowerShell
  各写了一份 16 条区间的手写表，逐码点核对 `east_asian_width` 发现
  **漏判 8505 个码点**（emoji 扩展区、Tangut、彝文）、**多判 385 个码点**
  （如 `0xA97F-0xA9A0` 实际是窄的）。现改为内嵌同一份
  Unicode 15.0.0 `EastAsianWidth` W+F 区间（121 条，两端逐条一致），
  并以 `tests/fixtures/wide_widths.tsv` 为共同验收基准
- **PowerShell 侧没处理代理对**：UTF-16 的代理对（emoji、CJK 扩展 B）是 2 个 `char`，
  但终端只占 2 列。不合成完整码点的话，窄字符被算成 2 列、宽字符被算成 4 列
- `nsw status` 慢：宽度计算每字节 fork 一个子 shell（`b=$(nsw__byte_value ...)`）。
  改用 `printf -v` 直接写变量，宽度计算这一路径实测快约 4 倍
  （同一 shell 内循环 200 次：572ms → 152ms）。
  整条命令仍要 1.6 秒左右——瓶颈是 `npm config get` / `pip config list` 的 CLI 启动开销（约 0.9 秒），与 UI 无关
- `install.sh` 会把 `grep: ... No such file or directory` 打到 stderr：
  集成块存在性检查直接 `grep` 了尚不存在的 profile 文件。改为先判文件存在再 grep
- `nsw doctor` 的检查条目在第 0 列、小节标题在第 2 列，层级不一致；现已统一

### 已知限制

- Linux 版不执行 PAC 的 `FindProxyForURL`（与 Windows 版同理）
- Linux 版跳过 SOCKS 端点：`nsw` 写进各工具配置的是 HTTP 代理，写 SOCKS 会连不通

## [0.2.0] - 2026-12-11

### 新增

- **Windows 支持（v0.2）**：新增 PowerShell 实现，与 macOS 版行为一致
  - `nsw.ps1`：入口；`nsw.cmd`：命令包装（不用符号链接，避免管理员权限依赖）
  - `install.ps1` / `uninstall.ps1`：安装与卸载，支持 `--check` 只读预检与 `--restore` 还原备份
  - `lib/windows/`：核心层（config / detect / core / bench / doctor / ui），平台差异收敛在 `platform.ps1`
  - `lib/windows/adapters/`：git / npm / pip 三个适配器，契约与 bash 版一致
  - `tests/windows/`：63 个 Pester 用例 + `check-syntax.ps1`（PS 5.1 / 7 双版本语法检查）+ `run-tests.ps1`
- 代理发现新增 Windows 注册表支持：`ProxyEnable` / `ProxyServer`（含 `http=` `https=` 多协议格式）/ `AutoConfigURL`
- Windows 端口探测用 `TcpClient` 替代 `nc`（Windows 默认无 `nc`）
- 备份新增 `manifest.tsv`，记录「备份文件名 → 原始路径」。pip 配置位置由 pip 自己决定（有多个候选），靠文件名反推不可靠

### 修复

- `install.sh` / `uninstall.sh`：管道执行（`curl … | bash`）时不再报 `BASH_SOURCE[0]: unbound variable`（bash 4.4+）或被误判成 source（bash 3.2），改为明确拒绝并提示正确用法；仓库根定位改用 `BASH_SOURCE[0]`，不再依赖调用方当前目录
- `install.ps1`：平台检查不再引用 `$IsWindows`（PowerShell 6+ 才有），5.1 下 StrictMode 会直接抛错
- `detect.ps1`：`$script:NSWMockCurlResult` 未初始化时不再触发 StrictMode 错误 —— 此前 `bench` / `test` 在真实运行（无 mock）时会报错，测试因夹具恰好设好该变量而未能发现
- `install.ps1`：依赖检查的死代码已清理，`git` 缺失现在会正确阻断（此前只打印不拦截，与 macOS 版行为不一致）
- `uninstall.ps1 --restore`：现在能还原 pip 配置（此前备份了却只还原 git/npm，与文档不符）
- `nsw.cmd`：改为纯 ASCII —— cmd.exe 按 ANSI 解析，非 ASCII 注释会导致脚本崩溃；`install.ps1` 改为以它为模板生成，避免两份实现漂移
- README：移除无法工作的 `curl …/install.sh | bash` 一键安装，改为 tarball 下载后本地执行；补充平台支持对照表

### 已知限制

- Windows 版暂未执行 PAC 的 `FindProxyForURL`：能读到 `AutoConfigURL`，但不能确定分流结果。用 PAC 的客户端需手动指定镜像
- Windows 版不做 MITM 代理的 CA 注入：探测到证书错误时只做诊断提示，不自动改动 `http.sslCAInfo` 等安全配置

## [0.1.0] - 2026-12-10

首个版本，仅支持 macOS。

### 新增

- `nsw status`：系统代理状态 + 各工具当前通道，代理端口无响应时标注 `proxy!`
- `nsw use`：`default` / `auto` / `proxy` / `mirror` / `off` 五种通道，支持指定镜像与单个工具
- `nsw clone`：现探现用（代理可用走代理，否则镜像）；`proxy` 通道下自动把 `git@github.com:` 转成 HTTPS；镜像分支显式清除残留的 `http.proxy`，避免被已关闭的代理带走
- `nsw bench`：探测代理与各镜像的智能 HTTP 端点是否可用
- `nsw doctor`：检查 `insteadOf` 与 `http.proxy` 叠加、失效代理、协议改写残留、传输参数缺失
- `nsw test`：用真实 HTTP 请求验证 git / npm / pip 是否生效
- 三个适配器：git（`http.proxy` + `url.insteadOf`）、npm（`proxy` + `registry`）、pip（`proxy` + `index-url`）
- 代理端口从系统 PAC 运行时解析，不落盘固定端口
- `install.sh`（含 `--check` 只读预检、配置备份、幂等写入）与 `uninstall.sh`（支持 `--restore`）

### 说明

- 按工具差异化配置：`git` 常驻镜像、`npm` 直连、`pip` 走镜像，不提供全局一刀切开关
- **常驻配置只放确定性可用的通道**：代理是本地进程，退出后写死的 `http.proxy` 会让 git 直接报错而不会回退，因此默认走镜像；`nsw use proxy` 与 `nsw clone` 才启用代理（`auto` 亦为下发时一次性解析，不做运行时守护）
- 清理 `url.*.insteadOf` 时会移除**全部**同类规则，包括与 GitHub 无关的改写

[未发布]: https://github.com/ylyuanlu/nsw-cli/compare/v0.2.0...HEAD
[0.2.0]: https://github.com/ylyuanlu/nsw-cli/releases/tag/v0.2.0
[0.1.0]: https://github.com/ylyuanlu/nsw-cli/releases/tag/v0.1.0