![OpsKit · Linux 中间件离线部署，支持 x86_64 与 aarch64](docs/opskit.svg)

<p align="center">
  <a href="#离线包下载"><strong>下载</strong></a> &nbsp;·&nbsp;
  <a href="#快速部署">部署</a> &nbsp;·&nbsp;
  <a href="#集群准备">集群</a> &nbsp;·&nbsp;
  <a href="#验收与维护">维护</a> &nbsp;·&nbsp;
  <a href="LICENSE">MIT 许可</a>
</p>

**OpsKit** 是面向开发和运维人员的 Linux 离线部署工具集，用于在内网快速搭建中间件和基础服务。

每个组件独立打包，一份 ZIP 适配 `x86_64` 和 `aarch64`。在一台机器上运行 `./setup.sh`，按提示填写参数。部署集群时，脚本可通过 SSH 分发文件并生成各节点配置，目标服务器无需访问外网。

## 离线包下载

点击组件名查看安装要求。请下载 **ZIP** 和对应的 **SHA-256** 校验文件。GitHub 的 `Source code` 不含离线包。

| 组件与版本 | 部署模式 | 下载 |
| :--- | :--- | :--- |
| [**Redis**](components/redis/安装说明.md)<br>6.2.21 | 单机 · 单节点或六节点集群<br>三机 · 六节点集群 | [ZIP · 5.36 MiB](https://github.com/miguchn/OpsKit/releases/download/redis-6.2.21/redis-6.2.21-offline.zip)<br>[SHA&#8209;256](https://github.com/miguchn/OpsKit/releases/download/redis-6.2.21/redis-6.2.21-offline.zip.sha256) |
| [**Nginx + Keepalived**](components/nginx-keepalived/安装说明.md)<br>1.30.9 + 2.4.3 | 单机 · HTTP 反向代理<br>双机 · VIP 高可用 | [ZIP · 8.40 MiB](https://github.com/miguchn/OpsKit/releases/download/nginx-1.30.9-keepalived-2.4.3/nginx-1.30.9-keepalived-2.4.3-offline.zip)<br>[SHA&#8209;256](https://github.com/miguchn/OpsKit/releases/download/nginx-1.30.9-keepalived-2.4.3/nginx-1.30.9-keepalived-2.4.3-offline.zip.sha256) |
| [**Nacos**](components/nacos/安装说明.md)<br>3.3.1 · OpsKit 修订版 2 | 单机 · 内置 Derby<br>三机 · 共享 MySQL | [ZIP · 225.65 MiB](https://github.com/miguchn/OpsKit/releases/download/nacos-3.3.1-opskit2/nacos-3.3.1-opskit2-offline.zip)<br>[SHA&#8209;256](https://github.com/miguchn/OpsKit/releases/download/nacos-3.3.1-opskit2/nacos-3.3.1-opskit2-offline.zip.sha256) |
| [**RabbitMQ**](components/rabbitmq/安装说明.md)<br>4.4.2 · 内置 Erlang/OTP 27.3.4.21 | 单机 · 独立实例<br>三机 · 仲裁队列 | [ZIP · 72.48 MiB](https://github.com/miguchn/OpsKit/releases/download/rabbitmq-4.4.2-erlang-27.3.4.21/rabbitmq-4.4.2-erlang-27.3.4.21-offline.zip)<br>[SHA&#8209;256](https://github.com/miguchn/OpsKit/releases/download/rabbitmq-4.4.2-erlang-27.3.4.21/rabbitmq-4.4.2-erlang-27.3.4.21-offline.zip.sha256) |
| [**Kafka**](components/kafka/安装说明.md)<br>4.4.0 · KRaft | 单机 · 单副本<br>三机 · 三副本集群 | [ZIP · 129.18 MiB](https://github.com/miguchn/OpsKit/releases/download/kafka-4.4.0/kafka-4.4.0-offline.zip)<br>[SHA&#8209;256](https://github.com/miguchn/OpsKit/releases/download/kafka-4.4.0/kafka-4.4.0-offline.zip.sha256) |

[查看全部版本 ↗](https://github.com/miguchn/OpsKit/releases) · [下载前请阅读免责声明](#免责声明)

> [!IMPORTANT]
> **Redis** 仅支持 x86_64 的 CentOS、Ubuntu 和 aarch64 的银河麒麟。<br>
> **Nacos** 修订版 2 不含 JRE。每台服务器需预装 [64 位 Java 21 或更高版本](components/nacos/安装说明.md#java-环境)，推荐 Java 21 LTS。<br>
> **Kafka** 不含 JDK 或 JRE，每台服务器需预装 [64 位 Java 17 或更高版本](components/kafka/安装说明.md#准备)。OpsKit 已更新 LZ4 和 Snappy，详见[依赖核验](components/kafka/reports/README.md)。

## 快速部署

1. 在部署机上备齐 Bash 4+、`ip`、`sha256sum`、`unzip` 及组件依赖。多机部署请先看[集群准备](#集群准备)。
2. 将 ZIP 和校验文件传入部署机的**同一个新空目录**，通过可信渠道核对 SHA-256 摘要。
3. 进入该目录，展开下方的组件说明并执行命令。校验或解压失败时，后续命令会停止。

<details open>
<summary><strong>Redis</strong>　单节点或六节点集群</summary>

单节点启动时需要 `netstat`。默认配置监听所有网卡，请先限制访问来源，并在安装时设置密码。

```bash
sha256sum -c redis-6.2.21-offline.zip.sha256 &&
unzip redis-6.2.21-offline.zip &&
cd redis &&
./setup.sh
```

- **单节点**选 `1`，配置完成后执行 `./start.sh`。运行 `./redis-console`，输入 `PING` 应返回 `PONG`。
- **六节点集群**选 `2`（单机）或 `3`（三机），按提示确认创建。用 [`CLUSTER INFO`](components/redis/安装说明.md#验证与重启) 确认状态为 `ok`、节点数为 `6`、可用槽位为 `16384`。

日常停机请逐实例执行 `SHUTDOWN SAVE`。原包的 `stop.sh` 会强制结束进程。

</details>

<details>
<summary><strong>Nginx + Keepalived</strong>　单机反向代理或双机高可用</summary>

单机建议用普通账号。双机部署或监听低于 `1024` 的端口需使用 root。Nginx 和 Nacos 控制台默认都监听 `8080`，同机部署时请错开端口。

```bash
sha256sum -c nginx-1.30.9-keepalived-2.4.3-offline.zip.sha256 &&
unzip nginx-1.30.9-keepalived-2.4.3-offline.zip &&
cd nginx-keepalived &&
./setup.sh
```

- **单机**选 `1`，填写上游 HTTP 服务的 `IPv4:端口`，多个地址用英文逗号分隔。留空时只提供 `nginx ready` 测试页。运行 `./verify.sh` 检查本机进程和 HTTP 探针。
- **双机**选 `2`。自动分发后在部署机执行 `./verify.sh --pair`，确认只有一台持有 VIP。[手动分发](components/nginx-keepalived/安装说明.md#安装)时，先在两端分别执行 `./start.sh`，等待约 10 秒再运行 `./verify.sh`，持有标识应分别为 `1` 和 `0`。

配置上游后，请从客户端访问真实业务路径，确认代理转发正常。[双机切换演练与启停](components/nginx-keepalived/安装说明.md#验收与维护)

</details>

<details>
<summary><strong>Nacos</strong>　单机内置 Derby 或三机共享 MySQL</summary>

使用专用普通账号。首次部署前，服务和控制台端口只允许本机及集群节点访问。脚本先检查 `JAVA_HOME`，未设置时从 `PATH` 查找 Java。

```bash
sha256sum -c nacos-3.3.1-opskit2-offline.zip.sha256 &&
unzip nacos-3.3.1-opskit2-offline.zip &&
cd nacos
```

- **单机**直接运行 `./setup.sh`，选 `1` 使用内置 Derby。运行 `./verify.sh` 检查本机服务、控制台和管理接口鉴权。
- **三机**先用解压出的 `mysql-schema.sql` [初始化 MySQL 空库](components/nacos/安装说明.md#三机的额外准备)，再运行 `./setup.sh` 选 `2`，本机 IP 填在首位。脚本在分发前逐台检查 Java。部署后，确认三个成员均为 `UP`，并在各节点运行 `./verify.sh`。

管理员登录验证成功后，将部署机 `initial-password` 中的密码转存到受控密码库，及时轮换并删除临时明文。[账号与启停说明](components/nacos/安装说明.md#验收与启停)

</details>

<details>
<summary><strong>RabbitMQ</strong>　内置双架构 Erlang，单机或三机集群</summary>

使用专用普通账号。每台需要 glibc 2.34 或更新版本及[相应的系统库和工具](components/rabbitmq/安装说明.md#准备)，无需预装 Erlang。只在第一台解压并执行一次以下命令。

```bash
sha256sum -c rabbitmq-4.4.2-erlang-27.3.4.21-offline.zip.sha256 &&
unzip rabbitmq-4.4.2-erlang-27.3.4.21-offline.zip &&
cd rabbitmq &&
./setup.sh
```

- **单机**选 `1`，默认仅本机可连接。需要远程访问时填写本机受控内网 IPv4。
- **三机**选 `2`，填写三个内网 IPv4 和 SSH 账号，本机排第一。脚本逐台预检、分发、组建集群，并跨节点验证 AMQP 消息收发。

看到“部署和消息验收成功”后，从部署机的 `output/` 获取初始凭据和应用配置。控制台仅监听本机。运行 `./verify.sh --messages` 可复查仲裁队列副本、发布确认与消费 ACK。[账号与集群启停](components/rabbitmq/安装说明.md#连接与管理)

</details>

<details>
<summary><strong>Kafka</strong>　KRaft 单机或三机集群，逐台检查 Java</summary>

使用专用普通账号。各节点预装与本机架构匹配的 64 位 Java 17+。默认明文且未开启认证，请先隔离网络。只在第一台校验并解压。

```bash
sha256sum -c kafka-4.4.0-offline.zip.sha256 &&
unzip kafka-4.4.0-offline.zip &&
cd kafka &&
./setup.sh
```

- **单机**选 `1`，默认只监听本机。非交互安装可直接执行 `./setup.sh --single`。
- **三机**选 `2`，或按实际地址和账号执行 `./setup.sh --cluster 192.0.2.11,192.0.2.12,192.0.2.13 ops`。脚本逐台预检，经 SSH 分发、初始化并并行启动，自动检查 KRaft 仲裁、三副本同步及真实消息收发。

看到“部署和消息验收成功”后，从部署机 `output/client.properties` 获取连接信息。日常执行 `./verify.sh` 只读检查，`./verify.sh --messages` 增加临时主题读写和清理。[安装与整组启停](components/kafka/安装说明.md#验收与维护)

</details>

## 集群准备

自动分发时，各节点使用相同的绝对路径。核对 SSH 主机指纹，在远端只准备可写的父目录。例如安装到 `/opt/opskit/nacos`，远端只需准备 `/opt/opskit`，由脚本创建 `nacos`。

| 场景 | 运行 `./setup.sh` 前的准备 |
| :--- | :--- |
| [Redis 三机](components/redis/安装说明.md#三机快速部署) | 三台使用相同系统和架构。放通实例端口及总线端口（实例端口加 10000）。准备 SSH、`ssh-copy-id` 和 `scp`。自动授权会保留公钥，缺少 `~/.ssh/id_rsa` 时会创建无口令密钥。 |
| [网关双机](components/nginx-keepalived/安装说明.md#开始前) | 两机位于同一二层网络和 IPv4 子网，预留 VIP 和 VRID，允许两端双向收发 VRRP（IP 协议 112）。自动分发需已有 root SSH 密钥授权，也可[手动分发](components/nginx-keepalived/安装说明.md#安装)。 |
| [Nacos 三机](components/nacos/安装说明.md#三机的额外准备) | 配置普通账号 SSH 密钥登录，确保非交互式 SSH 能找到 Java。向共享 MySQL 8.x 空库导入一次包内的 `mysql-schema.sql`，配置可信 TLS 证书。使用内部 CA 时各节点还需 `keytool`，证书仅导入实例专用信任库。 |
| [RabbitMQ 三机](components/rabbitmq/安装说明.md#准备) | 配置普通账号 SSH 密钥登录，节点间双向放行 TCP 4369 和 25672。部署机需能访问各节点的 AMQP 端口，默认 5672。AMQP 与节点通信使用明文，请限制访问来源。 |
| [Kafka 三机](components/kafka/安装说明.md#三机额外准备) | 本机 IP 排第一，远端 SSH 非交互会话需能运行 Java。节点间双向放行 TCP 9092、9093。只向获准的客户端开放 9092，9093 仅供节点使用。默认明文且无认证，仅用于隔离网络。 |

## 验收与维护

- **已有实例**请按组件说明启停，避免覆盖解压或重复初始化。防火墙和开机自启由部署方管理。
- **验收记录**见[离线包测试结果](tests/README.md)、[Nacos 依赖锁](tools/nacos-deps.lock)、[Nacos 依赖核验](components/nacos/reports/README.md)、[RabbitMQ 依赖核验](components/rabbitmq/reports/README.md)和 [Kafka 签名及依赖核验](components/kafka/reports/README.md)。
- **修改脚本或制包**请参考[制包与发布指南](tools/README.md)。请勿提交实例配置、密钥、密码或业务数据。

克隆仓库后，在根目录使用 Python 3.11+ 检查下载链接格式、校验文件以及 Nacos、RabbitMQ、Kafka 的报告信息，无需下载 ZIP。

```bash
python3 tests/check.py --metadata-only
```

## 开源许可

OpsKit 自有代码、模板和文档采用 [MIT License](LICENSE)。分发副本或其中的实质性部分时，请保留版权和许可声明。

第三方软件及依赖沿用各自版本的许可。Redis 许可见 [`redis/COPYING`](components/redis/src/COPYING)，网关许可见包内 `nginx-keepalived/licenses/`，Nacos 许可和声明见服务端归档中的 `nacos/LICENSE` 与 `nacos/NOTICE`。

RabbitMQ 的许可在服务端归档顶层，Erlang、OpenSSL 和 OpsKit 的许可见包内 `rabbitmq/licenses/`。Kafka 的许可和声明见服务端归档中的 `LICENSE`、`NOTICE` 和 `licenses/`。

## 免责声明

OpsKit 离线包由项目维护者独立制作，部分组件经过重新编译或依赖调整，属于非官方发行包，适合开发测试、运维演练和学习交流。各组件著作权及商标权归相应权利人所有。请支持正版软件，遵守各组件的许可条款。如需商业授权或原厂支持，请通过官方渠道获取。

安装包和脚本按现状提供，不保证适用于所有环境或不存在安全漏洞。用于生产环境前，请在隔离环境中验证兼容性和安全性，备份数据并演练回滚。在适用法律允许的范围内，项目维护者不对使用本项目造成的数据丢失、服务中断等损失承担责任。
