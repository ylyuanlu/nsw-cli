# Changelog

格式参考 [Keep a Changelog](https://keepachangelog.com/zh-CN/1.1.0/)，版本号遵循 [语义化版本](https://semver.org/lang/zh-CN/)。

## [Unreleased]

### 修复

- `install.sh` / `uninstall.sh`：管道执行（`curl … | bash`）时不再报 `BASH_SOURCE[0]: unbound variable`（bash 4.4+）或被误判成 source（bash 3.2），改为明确拒绝并提示正确用法；仓库根定位改用 `BASH_SOURCE[0]`，不再依赖调用方当前目录
- README：移除无法工作的 `curl …/install.sh | bash` 一键安装，改为 tarball 下载后本地执行；补充「v0.1 仅支持 macOS」的平台说明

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
