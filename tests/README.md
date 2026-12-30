# 离线包验收记录

2026-12-30。网关、Nacos、RabbitMQ 和 Kafka 的部署入口均从已解压的 ZIP 启动，无需在线安装组件。测试使用一次性 Debian 13 Linux 虚拟机，集群通过独立网络、进程、挂载命名空间和临时 SSH 密钥隔离。网段、数据库、证书与账号均为本次实验创建，未连接生产环境。

| 交付物 | SHA-256 |
| --- | --- |
| redis-6.2.21-offline.zip | `fd7237a29de6a2c3ac24c37093769da22712f091df7eabc534513e83e94c7295` |
| nginx-1.30.9-keepalived-2.4.3-offline.zip | `fc11ac9eaa86c46947541b2bd51b6322690f771b96f21c1071301159238c9b86` |
| nacos-3.3.1-opskit2-offline.zip | `4d4f05dfef6eb748a75a29b530fd100c5f28e65f01df4c65f3e4f91ab5a7bfa6` |
| rabbitmq-4.4.2-erlang-27.3.4.21-offline.zip | `1edd580ac4a097420ad20098192182a772c778c3d80aab47eb1907d65addc1e8` |
| kafka-4.4.0-offline.zip | `c56e0a89cb35c3b7a7b2d0a8bb30912f83aa6d7a85efb4c4a3d2fbe5f005ee9b` |

## Kafka 4.4.0 KRaft

[验收输出摘录](kafka-20261230.txt) · [隔离测试脚本](kafka-lab.sh) · [构建和签名核验](../components/kafka/reports/README.md) · [安装与维护](../components/kafka/安装说明.md)

在 Debian 13 ARM64（Linux 6.12.122，5 核、7 GiB 内存）运行同一 ZIP。使用独立的网络、进程、主机名、挂载和存储目录，在无上联网桥中以普通账号运行。只有第一台解压 ZIP，远端通过真实 OpenSSH 接收文件，每台的 Java 安装目录均不同。

| 实验环境 | 单机 | 三机 |
| --- | --- | --- |
| aarch64，Temurin 21.0.13.1 | 通过 | 通过 |
| x86_64，Temurin 21.0.13.1，经 Rosetta | 通过 | 通过 |
| aarch64 两台、x86_64 一台，Temurin 21.0.13.1 | 不适用 | 通过 |
| aarch64，Temurin JRE 17.0.21.1，隐藏本机 JDK 并确认 PATH 无 javac | 通过 | 通过 |

- 单机以交互方式使用自定义端口 19092、19093，按 PATH 检测 Java。重启时故意传入失效的 JAVA_HOME，仍从之前检测的 Java 路径启动并读回原消息。已检查取消、重复地址、端口相同、修改包内文件、重复安装、PID 指向其他进程、移动目录、目录 ID 被改动和元数据丢失。存储异常时拒绝启动，数据未被重新格式化。
- 三机先验证第二台 JAVA_HOME 错误后仍检查第三台，再验证第三台 JAVA_HOME 指向的 Java 不存在、余量只有 1250 MiB、分区禁止执行和 Controller 端口冲突。五次均未生成实例或分发目录。恢复后关闭标准输入，在原目录执行一次 `./setup.sh --cluster`，自动完成远端安装、统一集群 ID、独立目录 ID、并行启动及消息验收。三台外部 JVM 路径和存储元数据均经独立检查。
- 安装验收通过 Kafka Admin API 校验全部 Broker ID、地址、日志目录及 KRaft 投票成员和 Leader。临时主题的三个分区分别由三台担任 Leader，ISR 全为 3/3。分别用 LZ4 和 Snappy，逐分区以 `acks=all` 写入，按分区、偏移和唯一内容读回，按主题 ID 删除。
- 单独在实验副本中损坏验收程序并更新测试用校验清单，验证首次消息验收失败时正常停机并保留连接文件。恢复原程序和原清单后，按原路径启动并通过消息验收，核对集群 ID 和人工追加的客户端设置未变。
- 另用上游 CLI 创建独立的持久主题，指定第三台为 Leader。正常停第三台后 Leader 切换，ISR 降为 2，读回第一条消息，再写入第二条并核对顺序。恢复第三台后确认 ISR 回到 3，整组停机冷启动后从第三台读回两条消息，并再次完成全量验收及正常停机。
- 早期构建的 x86_64 单机首测在只有回环、未配置本机名称的环境中，Log4j 报本机名解析错误，消息和重启测试通过。给测试命名空间补充本机回环记录后重跑通过。部署脚本不改系统 hosts。x86_64 使用真实 Linux x86_64 Java 和 uname 通过 Rosetta 执行，其余工具和内核为 ARM64。未验证原生 x86_64 物理服务器、真实跨机网络、非正常断电和性能容量。

### 复跑 Kafka

只在一次性 Debian 实验机以 root 执行隔离测试。需保留空闲的 UID/GID 45174，提供 `/srv`、`/proc`、网络及挂载命名空间、veth 和 bridge，并安装 Bash、GNU 常用工具、iproute2、util-linux、OpenSSH 客户端和服务端、openssl、unzip、python3 及外部 Java。以实验机上的绝对路径替换示例。默认从系统 PATH 查找 Java，指定 `LAB_JAVA_HOME` 可切换运行时。

```bash
zip=/share/kafka-4.4.0-offline.zip
LAB_JAVA_HOME=/opt/java-arm64 bash tests/kafka-lab.sh "$zip" all
LAB_JAVA_HOME=/opt/java-arm64 LAB_C_JAVA_HOME=/opt/java-x86_64 \
    LAB_C_UNAME=/opt/x86_64/uname bash tests/kafka-lab.sh "$zip" cluster
```

可指定 `single` 或 `cluster`，首次验收失败后的恢复测试单独指定 `recovery`。第二条命令用于已有 x86_64 运行支持及对应系统库的 ARM64 实验机，`LAB_C_*` 仅影响第三台。全组使用翻译环境时设置 `LAB_JAVA_HOME` 和 `LAB_UNAME`。

## RabbitMQ 4.4.2 与 Erlang/OTP 27.3.4.21

[双架构初验](rabbitmq-20261230.txt) · [发布包复验](rabbitmq-release-20261230.txt) · [隔离测试脚本](rabbitmq-lab.sh) · [安装与维护](../components/rabbitmq/安装说明.md)

发布包为 76,004,213 字节，23 个文件。重新获取 RabbitMQ 和两个 Erlang RPM 并核对上游摘要后，使用相同输入独立制包两次，ZIP 与外部校验文件逐字节一致。与双架构初验包（SHA-256 `f3d189701091489fa851e56ddb0f7337ff5e447130b48255b2de2208b19be911`）相比，仅新增 `licenses/OpsKit-MIT.txt` 并更新 `SHA256SUMS`，其余 21 个文件的内容和权限均未变化。

[两份私有 libcrypto](../tools/rabbitmq-crypto.sha256) 使用 Debian GCC 14.2.0-19 分别干净构建两次，逐字节一致。校验脚本核对服务端原始归档、Erlang 版本、ELF 架构、符号链接、许可证、执行权限、包内清单和仓库脚本。部署时用 `/proc/self/maps` 确认 Erlang 加载实例库。参与测试的账号均未预装 Erlang 和 RabbitMQ。

| 验收场景 | ARM64 Linux 初验与发布包复验 | x86_64 Linux 初验 |
| --- | --- | --- |
| 普通用户单机安装、真实 AMQP 收发、停机重启后消费持久消息 | 通过 | 通过 |
| 第三台端口被占用时阻止分发，释放后从原目录重试 | 通过 | 通过 |
| 三机 SSH 分发、指定三成员、三副本在线、逐节点发布确认与消费 ACK | 通过 | 通过 |
| 停第三台后仍能消费持久消息，重启该节点恢复三个在线副本 | 通过 | 通过 |
| 部署机整组停机、并行冷启动、再次验证消息及全部正常停机 | 通过 | 通过 |
| 取消、重复 IP、重复端口、包内文件改动、非默认端口、单独退出 Broker 后回收本实例的 EPMD | 通过 | 未单独执行 |

- ARM64 使用 Apple Virtualization 上的 Debian 13，x86_64 使用 QEMU TCG 和 Debian 13 amd64 内核，两者内核版本均为 6.12.122，glibc 2.41。三台成员在每种架构各自的实验机内运行，独立的网络、进程、主机名、挂载和数据目录，通过无上联的网桥连接。只在第一台解压 ZIP，使用真实 OpenSSH 会话分发，远端不预置安装目录。各节点 hosts 仅有本机回环地址。
- 安装验收使用包内 Erlang AMQP 客户端。独立测试程序用 Python 标准库访问回环管理接口，核对管理和应用账号、控制台绑定、配置权限与连接信息，再创建持久队列并检查停机前后的消息和副本。没有把 HTTP 端口可达当作消息成功。
- 初版在精简 amd64 环境中对本机 HTTP 执行检查时，OTP 客户端因加载不存在的系统 CA 中断。已明确限制为固定的回环 HTTP 且不跟随重定向，避免隐式读取证书目录。在未补装 CA 的原环境用成品复测通过。
- 验收覆盖隔离部署与功能，尚未验证物理多机、混合架构集群、目标发行版、网络分区、性能及长期稳定性。glibc 2.34 为依赖符号下限，本次实测为 2.41。

### 复跑 RabbitMQ

仅在可丢弃的 Debian Linux 实验机以 root 运行测试脚本。安装脚本与服务始终使用命名空间内的普通账号。需预留 UID/GID 45173，具备 network、mount、PID、UTS namespace 与 veth、bridge、procfs、sysfs 支持，安装 `iproute2 util-linux openssh-server openssh-client openssl curl python3 unzip xz-utils` 和基础 GNU 工具。使用绝对路径，ZIP 放在实验机上。

```bash
zip=/share/rabbitmq-4.4.2-erlang-27.3.4.21-offline.zip
bash tests/rabbitmq-lab.sh "$zip" all
bash tests/rabbitmq-lab.sh "$zip" extra
```

`all` 依次运行单机和三机测试，也可单独指定 `single` 或 `cluster`。`extra` 为额外的异常场景及自定义端口测试。

## Nacos 修订版 2

- 新包共 16 个文件，236,609,114 字节。与修订版 1（ZIP 摘要 `8e8d7c51d4ea8c31ee5697987405ec210c53e10bbdfa69be3135e557088a31cb`）对照，仅移除两个 JRE、新增 `java.sh`，修改了部署脚本、安装说明和校验清单。服务端归档 SHA-256 为 `7359d17b85238f31e955a4829095d54fcebb64f5e3d618496e728abe014aa867`，归档、依赖锁、建表脚本和报告均与原包逐字节一致。
- 离线模拟验证 `JAVA_HOME` 优先级、从 `PATH` 查找、版本过低、Java 缺失或不能执行、非本机架构、32 位运行时、较高版本提示、缺少 `keytool`、各机使用不同 Java 路径、内部 CA 与默认信任库两种配置。第二台不合格时仍检查第三台，确认未创建服务或分发配置。模拟版本仅用于验证脚本分支。
- [修订版 2 验收摘录](nacos-opskit2-20261230.txt)记录了 Debian 13 ARM64 上预装 Temurin 21.0.13.1+2 的单机和三机测试。单机完成配置读写、服务注册和发现、注销及重启。重启时特意传入无效的 `JAVA_HOME`，仍沿用实例记录的路径，等待鉴权缓存更新后用原密码登录并读回配置。
- 通过真实 SSH 使第三台的 `JAVA_HOME` 暂时不可用，确认部署机未生成实例文件且两台远端均未创建安装目录。修复该节点的 Java 路径后，在同一目录重试成功。三台均为 UP，MySQL 8.4.13 确认三个不同 IP 的 TLS 会话，已验证跨节点鉴权、配置共享和落库、正常停机。三台各自生成仅供本实例使用的信任库，系统 Java 的 `cacerts` 校验值保持不变。
- 使用同一个 ZIP 在 ARM64 Linux 上通过 Rosetta 运行 x86_64 版 `uname` 和外部 Temurin 21.0.13.1。单机登录、配置读写、注册发现和注销、重启、停机均通过。由于 `/proc/<pid>/exe` 指向翻译器，测试通过进程参数复核了 Java 绝对路径。此次未使用原生 x86_64 服务器。

## 网关和 Nacos 修订版 1 的集成记录

网关及 Nacos 修订版 1 集成测试见[控制台输出摘录](acceptance-20261230.txt)。当时 Nacos 集成测试使用的 ZIP 摘要为 `b8230224c42196834bbd0be472e33f6e9bbbd13dc0382112ed234a705b0e2f92`。改用 Releases 后重新生成 ZIP，逐项比对确认仅 `INSTALL.md` 与 `SHA256SUMS` 改变，运行文件与权限相同。Redis 沿用原包，本次检查归档和源码一致性，既有部署验证范围见 [Redis 安装说明](../components/redis/安装说明.md)。

- 检查三个 ZIP 的 SHA-256、文件权限、脚本语法及仓库源文件一致性。网关和 Nacos 另检查包内逐文件摘要。修改网关模板后，安装被校验步骤拒绝。
- Nginx 与 Keepalived 的四个程序均为静态 PIE，ELF 对应指定 CPU，无动态加载器或共享库依赖。ARM64 单机使用普通账号，HTTP 探测、重复初始化拦截、停止和重启通过。额外用临时证书配置本机监听，完成 TLS 1.3 握手与证书验证。交付模板仍为 HTTP。
- ARM64 和 x86_64 分别完成双机实验。ARM64 使用虚拟化，x86_64 使用 QEMU TCG 和 Debian 13 amd64 内核，两者均为 Linux 6.12.122。通过真实 SSH 分发，分别识别两端网卡。两端访问 VIP 都得到主节点上游响应。仅退出主 Nginx、保持其 VRRP 进程运行后，备节点接管 VIP。恢复主节点后抢占成功。每一步都核对唯一持有者和代理响应，最后确认两端停机、释放端口及 VIP。
- Nacos 单机分别使用 ARM64 和 x86_64 Temurin 运行时，验证登录、配置发布、服务注册、查询和注销，重启后用原密码登录并读回原配置，再次验证注册发现。x86_64 的 Java 和架构识别程序通过 Rosetta 在 ARM64 Linux 中执行。ARM64 测试中曾在 HTTP 就绪后立即登录返回 403，等待 6 秒后用原密码重试成功。端口就绪不等于鉴权缓存已同步，不要因此重新初始化。
- Nacos 三个 ARM64 节点加独立 MySQL 8.4.13.1 测试实例。空库只导入一次脚本，应用账号仅授予该库读写权限。真实 SSH 分发和启动后，三节点均为 UP。MySQL 强制 TLS 并确认来自三个 IP 的会话。三台均拒绝匿名管理请求，使用同一个登录令牌可跨节点读取发布的测试配置，已确认数据写入 MySQL。逐节点正常停机。
- Nacos 的测试控制程序通过 MariaDB 客户端经本地套接字准备 MySQL。应用实际通过包内 MySQL JDBC 驱动访问数据库，并使用本次测试 CA 验证服务端身份。

## 复跑

从仓库根目录运行，使用 Python 3.11+。新克隆仓库可直接执行 `python3 tests/check.py --metadata-only` 核对校验文件、README 链接、Nacos 扫描结果、RabbitMQ 和 Kafka 报告中的包摘要。完整检查需要从[首页](../README.md)下载五个已发布 ZIP，分别放到各自的 `components/<组件>/` 校验文件旁边。

```bash
python3 tests/check.py
bash components/kafka/tests/preflight.sh
bash components/nacos/tests/config.sh
```

`config.sh` 以普通用户运行，使用模拟 Java、SSH 和服务端归档验证配置渲染、端口冲突、重复 IP、隔离确认、凭据生成、TLS 参数及密码特殊字符。以下集成测试只在隔离的临时 Linux 实验环境执行，ZIP 参数需为绝对路径。

| 文件 | 运行条件 |
| --- | --- |
| [gateway-single.sh](gateway-single.sh) | 普通账号，已隔离网络，预留端口 18080、18443，需 OpenSSL 命令 |
| [gateway-ha.sh](gateway-ha.sh) | 实验环境 root，支持 unshare、veth、OpenSSH 服务端、Python 3、GNU 工具及网络命名空间 |
| [nacos-single.sh](nacos-single.sh) | 普通账号，已隔离网络并配置本地 IPv4，需架构匹配的 64 位 Java 21、Python 3 和足够的临时目录空间 |
| [nacos-cluster.sh](nacos-cluster.sh) | 实验环境 root，系统路径需提供 Java 21 及配套 keytool，额外需要 bridge、mariadb 命令和预先解包至 `/opt/ops-test/db/usr` 的 MySQL 8.4 服务端。此次使用 8 GiB 内存、14 GiB 虚拟磁盘 |

集群实验把所有节点运行在同一虚拟机中。物理机性能、目标发行版、网络设备对 VRRP 和免费 ARP 的放行、机房级断网、长期稳定性、高负载以及现有业务客户端兼容性仍需在目标环境验收。安全核验范围见[构建说明](../tools/README.md)与[Nacos 依赖报告](../components/nacos/reports/README.md)。
