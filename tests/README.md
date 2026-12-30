# 离线包验收记录

2026-12-30。网关和 Nacos 两套部署入口均从已解压的 ZIP 启动，无需在线安装组件。测试使用一次性 Debian 13 Linux 虚拟机，集群通过独立网络、进程、挂载命名空间和临时 SSH 密钥隔离。网段、数据库、证书与账号均为本次实验创建，未连接生产环境。

| 交付物 | SHA-256 |
| --- | --- |
| redis-6.2.21-offline.zip | `fd7237a29de6a2c3ac24c37093769da22712f091df7eabc534513e83e94c7295` |
| nginx-1.30.9-keepalived-2.4.3-offline.zip | `fc11ac9eaa86c46947541b2bd51b6322690f771b96f21c1071301159238c9b86` |
| nacos-3.3.1-opskit2-offline.zip | `4d4f05dfef6eb748a75a29b530fd100c5f28e65f01df4c65f3e4f91ab5a7bfa6` |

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

从仓库根目录运行，使用 Python 3.11+。新克隆仓库可直接执行 `python3 tests/check.py --metadata-only` 核对校验文件、README 直链格式和 Nacos 报告。完整检查需要先从[首页](../README.md)下载三个 ZIP，分别放到各自的 `components/<组件>/` 校验文件旁边。

```bash
python3 tests/check.py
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
