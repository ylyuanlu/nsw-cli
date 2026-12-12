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
