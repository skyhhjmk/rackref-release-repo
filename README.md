# RackRef Release Repository

RackRef 运行时发行产物仓库。

## Runner（SSH / RDP 连接代理）

当前版本：`0.2.0`（Linux x86_64，静态链接，musl static-pie，无动态库依赖）

| 文件 | 说明 |
| --- | --- |
| `runner/rackref-runner-linux-x86_64` | Runner 静态可执行文件 |
| `runner/rackref-runner-linux-x86_64.sha256` | SHA-256 校验值 |
| `runner/install.sh` | 一键安装脚本（下载二进制、校验、写入配置并注册为系统服务） |
| `runner/VERSION` | 当前发布版本 |

### 一键安装

在可访问 RackRef 面板与目标实例的新服务器上执行：

```bash
curl -fsSL https://<你的面板地址>/install/runner.sh | sudo bash -s -- \
  --backend https://<你的面板地址> \
  --token rkr_xxxxxxxxxxxxxxxx \
  --runner-id 1 \
  --name "NAT 接入节点" \
  --max-sessions 20
```

安装脚本会：

1. 下载静态二进制并校验 SHA-256（校验失败会拒绝使用下载文件并回退到调用方提供的二进制文件）。
2. 安装至 `/usr/local/bin/rackref-runner`（非 root 用户安装到 `~/.local/bin`）。
3. 写入权限为 `600` 的环境配置（`/etc/rackref-runner/rackref-runner-<id>.env`）。
4. 通过 systemd 注册并启动 `rackref-runner-<id>.service`；没有 systemd 时自动回退为后台进程。

也可以直接使用本仓库中的脚本，显式指定二进制地址：

```bash
curl -fsSL https://raw.githubusercontent.com/skyhhjmk/rackref-release-repo/main/runner/install.sh | sudo bash -s -- \
  --backend https://<你的面板地址> \
  --token rkr_xxxxxxxxxxxxxxxx \
  --binary-url https://raw.githubusercontent.com/skyhhjmk/rackref-release-repo/main/runner/rackref-runner-linux-x86_64 \
  --sha256 169b50d3553687520c443989c95f5ec3bd924c61bb92675ff59055fd9132da9a
```

### 校验静态链接

```bash
file runner/rackref-runner-linux-x86_64
# ELF 64-bit LSB pie executable, x86-64, ... static-pie linked, stripped
ldd runner/rackref-runner-linux-x86_64
# statically linked
sha256sum -c runner/rackref-runner-linux-x86_64.sha256
```
