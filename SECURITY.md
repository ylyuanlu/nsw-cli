# 安全策略

## 支持范围

| 版本 | 支持 |
|---|---|
| 0.3.x | ✅ |
| 0.2.x | ✅ |
| 0.1.x | ✅ |

## 报告问题

请通过 GitHub 仓库的 **Private vulnerability reporting**（Security → Report a vulnerability）私下报告，不要直接开公开 issue。确认后会在此处致谢。

## 这个工具会碰什么

了解边界有助于判断一个报告是否属于安全问题：

| 行为 | 范围 |
|---|---|
| 读取 | 系统代理设置（macOS `scutil --proxy`、Linux 代理环境变量 / `gsettings` / `kioslaverc`、Windows 注册表 Internet Settings）、`git config`、`npm config`、`pip config`、`~/.config/nsw/` |
| 写入 | `~/.gitconfig`、`~/.npmrc`、pip 用户配置、`~/.config/nsw/`、shell profile 中的标记块、Windows 用户级 PATH |
| 网络 | 仅探测本地代理端口（`nc`，缺失时用 bash 内建 `/dev/tcp`），以及向 GitHub / 镜像地址发起只读 HTTP 请求（响应体丢弃），不上传任何本地数据 |
| 权限 | 不需要 `sudo`，不修改系统级配置、`/etc`、DNS、`hosts` |

任何超出上表范围的写入或联网行为都视为缺陷，请报告。

## 已知边界（不作为漏洞处理）

- `nsw use` 会清理**全部** `url.*.insteadOf` 规则，包括与 GitHub 无关的。这是为保证通道切换结果一致而做出的取舍，已写在 README 的 I6 说明中。
- 安装脚本会向**登录 shell 自己会读的启动文件**（`~/.zshrc` / `~/.bashrc` / `~/.bash_profile` / `~/.profile` 之一，由系统账户库里的登录 shell 决定）追加一个带 `# >>> nsw >>>` 标记的块，卸载时会按标记移除。用户可以随时手动删除该块。
- 安装脚本只写「该 shell 确实会读」的文件：登录 shell 是 bash 时不会写进 `~/.zshrc`（写了终端也不会读，等于白写并污染家目录）。fish / csh 这类语法不同的 shell 不自动写，只打印手动步骤。
