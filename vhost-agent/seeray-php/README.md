# Seeray PHP 性能探针

支持 Linux x86_64、glibc 2.28+、LSPHP 8.1–8.4 NTS。节点程序 0.5.0 起可在「PHP 与扩展」按版本一键安装。命令行安装示例为 PHP 8.4。

```bash
curl -fsSL https://raw.githubusercontent.com/skyhhjmk/rackref-release-repo/main/vhost-agent/seeray-php/install-seeray.sh | sudo bash -s -- 8.4
```

安装前校验 SHA-256 并用目标 LSPHP 试加载，仅在站点发起追踪时启用。自定义目录可设置 `RACKREF_PHP_STORE_DIR`。非标准构建可使用 `tools/install-lsphp.sh` 和对应版本开发头文件在节点编译。
