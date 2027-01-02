# RackRef Release Repository

RackRef 运行时发行产物仓库。

## Runner（SSH / RDP 连接代理）

当前版本：`0.3.1`（Linux x86_64，静态链接，musl static-pie，无动态库依赖）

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

也可以直接使用本仓库中的脚本：

```bash
curl -fsSL https://raw.githubusercontent.com/skyhhjmk/rackref-release-repo/main/runner/install.sh | sudo bash -s -- \
  --backend https://<你的面板地址> \
  --token rkr_xxxxxxxxxxxxxxxx \
  --binary-url https://raw.githubusercontent.com/skyhhjmk/rackref-release-repo/main/runner/rackref-runner-linux-x86_64 \
  --sha256 2796e51ebc66f7021833433b95d533247560faeb2fd29f1338166e0b0c1d162c
```

## Vhost Agent（虚拟主机管理代理）

当前版本：`0.12.1`（Linux x86_64，静态链接，musl static-pie，无动态库依赖）

| 文件 | 说明 |
| --- | --- |
| `vhost-agent/rackref-vhost-agent-linux-x86_64` | Vhost Agent 静态可执行文件 |
| `vhost-agent/rackref-vhost-agent-linux-x86_64.sha256` | SHA-256 校验值 |
| `vhost-agent/install.sh` | 一键安装脚本（下载二进制、校验、写入配置并注册为系统服务） |
| `vhost-agent/VERSION` | 当前发布版本 |
| [Seeray](vhost-agent/seeray-php/) | PHP 性能探针与节点安装脚本 |

### 一键安装

```bash
curl -fsSL https://raw.githubusercontent.com/skyhhjmk/rackref-release-repo/main/vhost-agent/install.sh | sudo bash -s -- \
  --token <agent-token> \
  --bind 0.0.0.0:18443 \
  --sites-per-cell 10
```

## Guest Assistant（Linux 客户机助手）

当前版本：`0.2.2`（Linux x86_64，静态链接，musl static-pie，无动态库依赖）

| 文件 | 说明 |
| --- | --- |
| `assistant/rackref-assistant-linux-x86_64` | 客户机助手静态可执行文件 |
| `assistant/rackref-assistant-linux-x86_64.sha256` | SHA-256 校验值 |
| `assistant/install.sh` | 一键安装脚本（下载二进制、校验、写入配置并注册为系统服务） |
| `assistant/VERSION` | 当前发布版本 |

### 一键安装

```bash
curl -fsSL https://<你的面板地址>/install/assistant.sh | sudo bash -s -- \
  --backend https://<你的面板地址> \
  --token rka_xxxxxxxxxxxxxxxx \
  --host-id 1
```

也可以直接使用本仓库中的脚本：

```bash
curl -fsSL https://raw.githubusercontent.com/skyhhjmk/rackref-release-repo/main/assistant/install.sh | sudo bash -s -- \
  --backend https://<你的面板地址> \
  --token rka_xxxxxxxxxxxxxxxx \
  --host-id 1 \
  --binary-url https://raw.githubusercontent.com/skyhhjmk/rackref-release-repo/main/assistant/rackref-assistant-linux-x86_64 \
  --sha256 1de4299d8e697082c4ebdef76200766e93a35d7954098af8bced294b60d335e9
```

## Container Agent（k3s 容器管理代理）

当前版本：`0.1.0`（Linux x86_64，静态链接，musl static-pie，无动态库依赖）

| 文件 | 说明 |
| --- | --- |
| `container-agent/rackref-container-agent-linux-x86_64` | Container Agent 静态可执行文件 |
| `container-agent/rackref-container-agent-linux-x86_64.sha256` | SHA-256 校验值 |
| `container-agent/install.sh` | 一键安装脚本（下载二进制、校验、写入配置并注册为系统服务） |
| `container-agent/VERSION` | 当前发布版本 |

## WAF Agent（Pingora WAF 节点代理）

当前版本：`0.1.1`（Linux x86_64，静态链接，musl static-pie，无动态库依赖）

| 文件 | 说明 |
| --- | --- |
| `waf-agent/rackref-waf-agent-linux-x86_64` | WAF Agent 静态可执行文件 |
| `waf-agent/rackref-waf-agent-linux-x86_64.sha256` | SHA-256 校验值 |
| `waf-agent/install.sh` | 一键安装脚本（下载二进制、校验、写入配置并注册为系统服务） |
| `waf-agent/VERSION` | 当前发布版本 |

## 校验静态链接与完整性

```bash
sha256sum -c runner/rackref-runner-linux-x86_64.sha256
sha256sum -c vhost-agent/rackref-vhost-agent-linux-x86_64.sha256
sha256sum -c assistant/rackref-assistant-linux-x86_64.sha256
ldd runner/rackref-runner-linux-x86_64
ldd vhost-agent/rackref-vhost-agent-linux-x86_64
ldd assistant/rackref-assistant-linux-x86_64
```
