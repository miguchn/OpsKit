![OpsKit · Linux 中间件离线部署，支持 x86_64 与 aarch64](docs/opskit.svg)

<p align="center">
  <a href="#离线包下载"><strong>下载</strong></a> &nbsp;·&nbsp;
  <a href="#快速部署">部署</a> &nbsp;·&nbsp;
  <a href="#集群准备">集群</a> &nbsp;·&nbsp;
  <a href="#验收与维护">验收</a> &nbsp;·&nbsp;
  <a href="https://github.com/miguchn/OpsKit/releases">全部版本 ↗</a>
</p>

**OpsKit** 将 Redis、Nginx + Keepalived 和 Nacos 分别打成离线包。把需要的包带入内网，运行 `./setup.sh`，按提示填写参数即可。多机部署可从一台服务器通过 SSH 分发，目标服务器无需访问外网。

## 离线包下载

下载前请阅读[免责声明](#免责声明)。按需下载 **ZIP 和 SHA-256 校验文件**，点击组件名查看安装说明。GitHub 自动生成的 `Source code` 不含安装包。

| 组件与版本 | 部署模式 | 离线包 | 校验文件 |
| :--- | :--- | :--- | :--- |
| [**Redis**](components/redis/安装说明.md)<br>`6.2.21` | 单节点 · 单机六节点 · 三机六节点 | [ZIP · 5.36 MiB](https://github.com/miguchn/OpsKit/releases/download/redis-6.2.21/redis-6.2.21-offline.zip) | [SHA-256](https://github.com/miguchn/OpsKit/releases/download/redis-6.2.21/redis-6.2.21-offline.zip.sha256) |
| [**Nginx + Keepalived**](components/nginx-keepalived/安装说明.md)<br>`1.30.9` + `2.4.3` | 单机反向代理 · 双机 VIP 高可用 | [ZIP · 8.40 MiB](https://github.com/miguchn/OpsKit/releases/download/nginx-1.30.9-keepalived-2.4.3/nginx-1.30.9-keepalived-2.4.3-offline.zip) | [SHA-256](https://github.com/miguchn/OpsKit/releases/download/nginx-1.30.9-keepalived-2.4.3/nginx-1.30.9-keepalived-2.4.3-offline.zip.sha256) |
| [**Nacos**](components/nacos/安装说明.md)<br>`3.3.1` 修订版 2 | 单机内置 Derby · 三机共享 MySQL | [ZIP · 225.65 MiB](https://github.com/miguchn/OpsKit/releases/download/nacos-3.3.1-opskit2/nacos-3.3.1-opskit2-offline.zip) | [SHA-256](https://github.com/miguchn/OpsKit/releases/download/nacos-3.3.1-opskit2/nacos-3.3.1-opskit2-offline.zip.sha256) |

> [!IMPORTANT]
> **Nacos 需要 64 位 Java 21 或更高版本**，推荐在各节点预装 Java 21 LTS。修订版 2 已移除内置 JRE，保留完整服务端依赖。分发前会逐台检查 Java，任一节点未通过即停止。[查看 Java 环境要求](components/nacos/安装说明.md#java-环境)

## 快速部署

先核对系统和工具要求，将两个文件放入部署机的**新空目录**。通过可信渠道核对摘要后，展开对应组件并执行命令。校验失败时命令会停止。

<details open>
<summary><strong>Redis</strong>　单节点或六节点集群</summary>

适用平台为 x86_64 的 CentOS / Ubuntu 和 aarch64 的银河麒麟。

```bash
sha256sum -c redis-6.2.21-offline.zip.sha256 &&
unzip redis-6.2.21-offline.zip &&
cd redis &&
./setup.sh
```

选择 `1` 配置单节点，再运行 `./start.sh`。选择 `2` 或 `3` 部署六节点集群，按提示确认创建。请设置密码并限制访问来源。

[Redis 安装说明 →](components/redis/安装说明.md)

</details>

<details>
<summary><strong>Nginx + Keepalived</strong>　单机反向代理或双机高可用</summary>

单机默认端口为 `8080`，优先用普通账号。双机或监听低于 1024 的端口需使用 root。

```bash
sha256sum -c nginx-1.30.9-keepalived-2.4.3-offline.zip.sha256 &&
unzip nginx-1.30.9-keepalived-2.4.3-offline.zip &&
cd nginx-keepalived &&
./setup.sh
```

选择 `1` 只启动 Nginx。选择 `2` 进行双机部署，按提示输入对端 IP、VIP、VRID 和上游地址。

[网关安装说明 →](components/nginx-keepalived/安装说明.md)

</details>

<details>
<summary><strong>Nacos</strong>　单机内置 Derby 或三机共享 MySQL</summary>

使用专用普通账号。脚本优先读取每台机器的 `JAVA_HOME`，未设置时从该账号的 `PATH` 查找 Java。远端账号需在非交互式 SSH 会话中找到 Java。

```bash
sha256sum -c nacos-3.3.1-opskit2-offline.zip.sha256 &&
unzip nacos-3.3.1-opskit2-offline.zip &&
cd nacos &&
./setup.sh
```

选择 `1` 进行单机试用，选择 `2` 部署三机集群。首次启动前隔离服务和控制台端口。管理员验证成功后，及时转存并轮换部署机 `initial-password` 中的密码。

[Nacos 安装说明 →](components/nacos/安装说明.md) · [依赖核验 →](components/nacos/reports/README.md)

</details>

> [!TIP]
> Nginx 和 Nacos 控制台默认都使用 `8080`。同机运行时，请在安装过程中调整其中一个端口。

## 集群准备

各节点使用相同的绝对安装路径。自动分发前，在远端准备好可写的父目录，保留最后一级安装目录供脚本创建。

| 场景 | 部署前确认 |
| :--- | :--- |
| **Redis 三机** | 三台机器使用相同系统和架构。准备 SSH、`ssh-copy-id` 和 `scp`，放通实例端口和对应的集群总线端口。 |
| **网关双机** | 两机位于同一二层网络和 IPv4 子网，预留 VIP 与 VRID，允许两端收发 IP 协议 112。自动分发需现有 root SSH 密钥授权，也可[手动分发](components/nginx-keepalived/安装说明.md#安装)。 |
| **Nacos 三机** | 准备普通账号 SSH 密钥授权，向全新 MySQL 库导入一次 `mysql-schema.sql`，配置可信 TLS 证书。使用内部 CA 时，各节点还需 `keytool`。 |

网关和 Nacos 复用已核验的 SSH 主机指纹。脚本不会修改系统防火墙或配置开机自启。Nacos 的 MySQL 内部 CA 仅导入实例专用信任库。

## 验收与维护

| 组件 | 如何确认部署成功 |
| :--- | :--- |
| **Redis** | 单节点用 `./redis-console` 连接，执行 `PING` 应返回 `PONG`。集群检查 6 个节点及全部 16384 个槽位。 |
| **Nginx + Keepalived** | 运行 `./verify.sh`。双机自动分发后在部署机运行 `./verify.sh --pair`，确认只有一台持有 VIP，再从客户端验证实际业务路径。 |
| **Nacos** | 各节点运行 `./verify.sh`。三机部署完成时应确认三个指定成员均为 `UP`。 |

已有实例请按安装说明启停，避免覆盖解压或重新初始化。Redis 日常停机请逐实例执行 `SHUTDOWN SAVE`，原包的 `stop.sh` 会强制结束进程。

## 免责声明

OpsKit 旨在帮助大家快速搭建中间件环境，用于开发测试、运维演练和学习交流。离线安装包由 OpsKit 维护者独立制作，部分组件经过重新编译或依赖调整，属于非官方发行包。

**请支持正版软件，尊重开源许可。** 各组件的著作权和商标权归相应权利人所有。使用、修改或再分发时，请遵守各组件对应版本的许可条款。如需商业授权或原厂支持，请通过官方渠道获取。

**请在部署前评估风险。** 安装包和脚本按现状提供，不保证适用于所有环境或不存在安全漏洞。用于生产环境前，请先在隔离环境中完成兼容性测试和安全评估，备份数据并验证回滚方案。在适用法律允许的范围内，项目维护者不对使用本项目造成的数据丢失、服务中断等损失承担责任。

许可文件可在 Redis 包的 `redis/COPYING`、网关包的 `nginx-keepalived/licenses/` 以及 Nacos 服务端归档的 `nacos/LICENSE` 和 `nacos/NOTICE` 中查阅。

---

**维护者资料**　[制包与发布](tools/README.md) · [验收记录](tests/README.md) · [Nacos 依赖锁](tools/nacos-deps.lock) · [安全核验范围](components/nacos/reports/README.md)

请勿提交部署后生成的配置、密钥或数据。
