# Changelog

格式参考 [Keep a Changelog](https://keepachangelog.com/zh-CN/1.1.0/)，版本号遵循 [语义化版本](https://semver.org/lang/zh-CN/)。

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

[Unreleased]: https://github.com/ylyuanlu/nsw-cli/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/ylyuanlu/nsw-cli/releases/tag/v0.1.0
