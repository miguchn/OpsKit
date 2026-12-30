# OpsKit

**标准化中间件离线部署仓库**

OpsKit 把安装和验证中间件所需的文件整理成独立的离线包。将对应版本的压缩包拷入内网，解压后按提示填写 IP、端口等参数，运行安装脚本即可完成部署。目标服务器无需访问外网，也无需接入额外的管理平台。

## 可用组件

在下表下载所需组件的 **ZIP 和 SHA-256 校验文件**，将两者放入同一目录后带入内网。各组件均支持 Linux x86_64 和 aarch64。Nacos 需每台服务器预装 64 位 Java 21 或更高版本，建议使用 Java 21 LTS。

| 组件 | 版本 | 部署方式 | GitHub Releases | 文档 |
| --- | --- | --- | --- | --- |
| Redis | 6.2.21 | 单节点、单机六节点、三机六节点 | [下载 ZIP](https://github.com/miguchn/OpsKit/releases/download/redis-6.2.21/redis-6.2.21-offline.zip) · [SHA-256](https://github.com/miguchn/OpsKit/releases/download/redis-6.2.21/redis-6.2.21-offline.zip.sha256) | [安装说明](components/redis/安装说明.md) |
| Nginx + Keepalived | 1.30.9 + 2.4.3 | 单机反向代理、双机单播 VRRP 与 VIP | [下载 ZIP](https://github.com/miguchn/OpsKit/releases/download/nginx-1.30.9-keepalived-2.4.3/nginx-1.30.9-keepalived-2.4.3-offline.zip) · [SHA-256](https://github.com/miguchn/OpsKit/releases/download/nginx-1.30.9-keepalived-2.4.3/nginx-1.30.9-keepalived-2.4.3-offline.zip.sha256) | [安装说明](components/nginx-keepalived/安装说明.md) |
| Nacos | 3.3.1 OpsKit 修订版 2 | 单机内置 Derby、三机共享 MySQL | [下载 ZIP](https://github.com/miguchn/OpsKit/releases/download/nacos-3.3.1-opskit2/nacos-3.3.1-opskit2-offline.zip) · [SHA-256](https://github.com/miguchn/OpsKit/releases/download/nacos-3.3.1-opskit2/nacos-3.3.1-opskit2-offline.zip.sha256) | [安装说明](components/nacos/安装说明.md) · [依赖核验](components/nacos/reports/README.md) |

完整离线包按组件独立发布到 [GitHub Releases](https://github.com/miguchn/OpsKit/releases)。克隆仓库或下载 GitHub 自动生成的 `Source code` 仅获取脚本、模板、校验值和维护资料。Nacos 离线包约 226 MiB，已移除两套内置 JRE，保留完整服务端和[全部原有依赖](tools/nacos-deps.lock)。

## 快速开始

以 Redis 为例，先按安装说明核对操作系统、CPU 架构和系统工具。在内网服务器的空目录中放好两个下载文件，执行以下命令。校验通过后才会解压和启动安装脚本。

```bash
sha256sum -c redis-6.2.21-offline.zip.sha256 &&
unzip redis-6.2.21-offline.zip &&
cd redis &&
./setup.sh
```

选择三机集群时，在其中一台服务器上输入三台主机的 IP，按提示完成 SSH 授权和分发。脚本会启动六个实例、创建三主三从集群，并检查六个节点的状态和全部 16384 个槽位。已有数据的实例请按组件说明重启，避免重复初始化。

### Nginx 双机与 Nacos 三机

在部署机按组件说明校验、解压后运行 `./setup.sh`。这两个组件复用已有的 SSH 公钥授权和已核验的主机指纹，不修改用户的 SSH 配置。各节点使用相同的绝对安装路径。远端仅准备好可写父目录，不要预建安装目录。脚本会通过 SSH 传输清单中的文件和该节点配置，逐机校验并准备，全部就绪后再启动。各节点独立检测架构。

Nacos 优先读取各节点部署账号的 `JAVA_HOME`，未设置时从该账号的 `PATH` 查找 Java。三机部署会在分发前通过 SSH 逐台检查可执行性、主版本、位数及 CPU 架构。使用内部 MySQL CA 时还会检查 `keytool`。任一节点未通过则停止并提示原因，不修改系统 Java 环境或全局证书库。详见 [Java 环境要求](components/nacos/安装说明.md#java-环境)。

双机网关须预留 VIP 和 VRID，允许两端收发 IP 协议 112。Nacos 集群须预先导入空库表结构并准备可信的 MySQL TLS 证书。两者默认 HTTP 端口均为 8080，同机运行请调整其中一个。已有实例用 `./start.sh`、`./verify.sh` 和 `./stop.sh` 管理。安装过程不会替你修改防火墙或配置开机自启。

参阅[构建与安全核验](tools/README.md)和[验收记录](tests/README.md)。分发时请以独立可信渠道提供的校验值为准。

## 离线包规范

优先复用官方安装包或经校验的官方源码，以及成熟的 Ansible 或 Shell 脚本。每个组件按版本独立打包，目标是把以下内容一次带入内网：

- **软件与依赖**：包含组件软件和配套依赖，在安装说明中列出各节点需要预装的系统工具及运行环境。
- **配置模板**：提供可调整的配置，将 IP、端口、密码等环境参数留到部署时填写。
- **安装脚本**：通过一个入口完成配置和部署，例如 `./install.sh` 或 `./setup.sh`。
- **验证脚本**：检查服务是否可用、集群是否完整，并给出可复查的结果。

当前 Redis 包使用 Shell，集群验证已集成在 `setup.sh` 中，单节点可通过 `redis-console` 执行 `PING` 验证。三机自动分发需要内网 SSH 连通。具体依赖、测试范围和校验值见组件安装说明。

## 使用与分发

请勿提交部署后生成的配置、密钥或数据目录。第三方软件遵循各自的许可证，Redis 许可证见压缩包内的 `redis/COPYING`。网关的许可证在 `licenses/`，Nacos 的许可证随服务端归档保留。
