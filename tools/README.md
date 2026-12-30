# 制包与版本核验

2026-12-30。本目录供维护者使用。部署机需准备组件安装说明中的前置环境、成品和可信的校验值。构建请使用全新环境和独立输出目录，不要在部署后的目录上制包。

## 原始材料

在仓库根目录执行以下命令。需要 Bash、curl、shasum、Python 3.11+。先核对新增或更新的来源和摘要，再修改锁文件。

```bash
CACHE=/absolute/path/to/cache
NATIVE=/absolute/path/to/native
OUT=/absolute/path/to/output
bash tools/fetch.sh "$CACHE"
python3 tools/nacos_patch.py "$CACHE"
python3 tools/package.py nacos "$CACHE" --out "$OUT"
```

- [Nacos 3.3.1](https://github.com/alibaba/nacos/releases/tag/3.3.1) 使用 GitHub Release 的 SHA-256。OpsKit 外层离线包修订版 2 仅调整 Java 的获取方式、预检和实例配置，保留修订版 1 的服务端归档、依赖锁与报告。`fetch.sh` 不再下载 JRE，制包时仅写入一份服务端归档。各节点自行管理 64 位 Java 21 及安全补丁，详见 [Java 环境要求](../components/nacos/安装说明.md#java-环境)。
- 依赖从 Maven Central 下载，按 [nacos-deps.lock](nacos-deps.lock) 的 81 个 SHA-256 核验。缓存齐全后可用 `python3 tools/nacos_patch.py "$CACHE" --offline` 重建。脚本保留原应用代码、嵌套 JAR 的原始字节和许可证，替换依赖、同步 Boot 加载器和类路径索引。更新到 Derby 10.17 后需 Java 21。修订归档的校验值固定在 [package.py](package.py)，不同归档工具、压缩库或依赖版本生成的字节可能不同，须查明差异并重新核验后再发布。
- [Nginx 稳定版](https://nginx.org/en/download.html) 1.30.9 的发布签名已通过 `sqv` 和 [官方公钥](https://nginx.org/en/pgp_keys.html) 核验，签名指纹为 `43387825DDB1BB97EC36BA5D007C8D7C15D87369`。版本对照 [Nginx 安全公告](https://nginx.org/en/security_advisories.html)。[Keepalived 2.4.3](https://github.com/acassen/keepalived/tree/v2.4.3) 取自官方发布站，另与 [Alpine 打包记录](https://gitlab.alpinelinux.org/alpine/aports/-/blob/master/community/keepalived/APKBUILD) 中的 SHA-512 比对。
- [OpenSSL 3.5.10 LTS](https://github.com/openssl/openssl/releases/tag/openssl-3.5.10) 应用 [2026-12-29 公告](https://openssl-library.org/news/secadv/20261229.txt) 所列修复。补丁按 [native.sha256](native.sha256) 顺序来自 openssl-3.5 分支，包含 [1de0360](https://github.com/openssl/openssl/commit/1de0360563458bbcef1f0411bef00824f04601e1)、[9174ab1](https://github.com/openssl/openssl/commit/9174ab1d126ac2b10b38c9ca825fa7330f4250f1)、[26ab2fd](https://github.com/openssl/openssl/commit/26ab2fde0146d0322f46081d9473ea4a83b5bf51)、[f89bf3e](https://github.com/openssl/openssl/commit/f89bf3e87a0927178b054f1de40df9b84c83b2f2) 和 [03ac182](https://github.com/openssl/openssl/commit/03ac1828829ae7f5cc5a382cf91856ec474dd3b0)。其中一个提交同步调整上游测试。按版本号扫描时可能仍提示 3.5.10，请对照补丁和构建记录。后续优先迁到含这些修复的正式 LTS 补丁版并复测。
- 使用 [PCRE2 10.50](https://github.com/PCRE2Project/pcre2/releases/tag/pcre2-10.50)、Alpine 3.25 的 musl 1.2.6-r9 与 zlib 1.4-r0。已核对 [Alpine main](https://secdb.alpinelinux.org/v3.25/main.json) 和 [community](https://secdb.alpinelinux.org/v3.25/community.json) 的修复记录。该核对不能代替对静态二进制的全量安全评估。

## 双架构网关

在两个独立 Alpine 3.25 构建环境分别执行一次。使用签名软件源安装 `gcc musl-dev fortify-headers make patch perl pkgconf linux-headers zlib-static file bash`。将上面的缓存只读挂载到 `/cache`，仓库只读挂载到 `/repo`。每次使用全新的 `/build`、`/opt/tls` 和 `/out`，执行 `sh /repo/tools/build-native.sh`。

把两个环境的 `/out` 文件分别放入 `$NATIVE/aarch64/` 和 `$NATIVE/x86_64/`。每个目录应有 `nginx`、`keepalived`、`native.sha256`、`packages.txt`。在仓库根目录执行以下命令。

```bash
python3 tools/package.py nginx-keepalived "$CACHE" --native "$NATIVE" --out "$OUT"
```

构建检查 ELF 类型、架构和动态加载需求。保留编译器防护和静态 PIE，关闭不需要的 LVS、VRRP 认证扩展、iptables、nftables 和 systemd 集成。模板使用受控网络的单播 VRRP，需在网络侧限制来源。新增组件只打包白名单中的脚本、模板、文档及载荷，不会从运行实例收集配置。

## RabbitMQ 与双架构 Erlang

在联网构建机准备 Python 3.11+、curl 和支持 RPM 解包的 `bsdtar`。下载命令只获取缺少的原始文件，若已有文件与官方摘要不匹配将停止。缓存齐全后可离线完成编译和制包。以下命令均在仓库根目录执行。

```bash
CACHE=/absolute/path/to/cache
NATIVE=/absolute/path/to/new-crypto-output
OUT=/absolute/path/to/output
python3 tools/rabbitmq.py "$CACHE" --crypto
```

在独立的 Debian 13 ARM64 构建机上准备 Bash、GNU make、Perl、patch、gcc、binutils、libc6-dev、gcc-x86-64-linux-gnu、libc6-dev-amd64-cross 和 binutils-x86-64-linux-gnu。挂载只读源码及缓存，将库输出到新目录。脚本只从已校验的归档构建两份动态库，不安装到系统。保留两个架构的 `compiler.txt`、`glibc.txt` 以便复核。

```bash
bash tools/build-rabbitmq-crypto.sh "$CACHE" "$NATIVE"
```

回到制包机，把上一步的 LICENSE.txt、aarch64/ 和 x86_64/ 放入 `$NATIVE`。检查构建结果是否匹配独立记录的 [库摘要](rabbitmq-crypto.sha256)，如有差异先复核工具链、补丁和构建记录，勿直接替换锁。制包后从 ZIP 开始执行[隔离测试](../tests/README.md)。

```bash
python3 tools/package.py rabbitmq "$CACHE" --native "$NATIVE" --out "$OUT"
```

- 原始文件采用 [RabbitMQ 4.4.2 官方通用包](https://github.com/rabbitmq/rabbitmq-server/releases/tag/v4.4.2) 和 [RabbitMQ 团队发布的两个 EL9 Erlang/OTP 27.3.4.21 RPM](https://github.com/rabbitmq/erlang-rpm/releases/tag/v27.3.4.21)。[rabbitmq.sha256](rabbitmq.sha256) 记录各附件的 GitHub Release SHA-256。升级前对照 [RabbitMQ 与 OTP 兼容矩阵](https://www.rabbitmq.com/docs/which-erlang) 和对应版本的公告。
- 通用服务端压缩包按原字节保存，许可证在归档顶层的 `LICENSE*`。对应源码见 [RabbitMQ](https://github.com/rabbitmq/rabbitmq-server/tree/v4.4.2) 与 [Erlang/OTP](https://github.com/erlang/otp/tree/OTP-27.3.4.21)。离线包的 `licenses/Erlang_ASL2_LICENSE.txt` 取自原 RPM，`build/` 中保留输入摘要和转换脚本。
- [转换脚本](rabbitmq.py) 从 RPM 提取运行目录，核对 OTP 版本、ELF 架构和相对符号链接，保留上游二进制。修改 `erl`、`start`、`start_erl` 的解释器路径，并让前两者使用实例路径或原生动态定位，取消系统 Erlang 目录回退。两个运行目录分别封为 `payload/erlang-{x86_64,aarch64}.tar.gz`，部署时只解压本机架构。全程无需安装 RPM。
- 实测前应核对目标系统动态库。两套运行时需要 glibc 2.34、GLIBCXX_3.4.29、libtinfo.so.6、libz.so.1 和 libgcc_s.so.1。OTP 的 crypto.so 引用了 OPENSSL_3.4.0，因此在实例内附带私有 libcrypto.so.3，服务、预检和验收进程独立设置动态库搜索目录。启动前实际调用 Erlang crypto 并核对进程映射。系统无需升级 OpenSSL。
- [构建脚本](build-rabbitmq-crypto.sh) 使用 [native.sha256](native.sha256) 中的 OpenSSL 3.5.10 及上文列出的五个补丁，在内核版本解析相关的两个文件禁用内联，保持 glibc 符号要求不超过 2.34。库的版本字符串仍显示 3.5.10。源码与补丁锁、转换脚本及构建脚本随 ZIP 提供。

## Kafka KRaft

制包机使用 Python 3.11+、curl 和 JDK 21（`javac` 加入 `PATH`）。在仓库根目录使用以下命令。下载脚本获取 [Apache Kafka 4.4.0 通用发行包](https://downloads.apache.org/kafka/4.4.0/)和两份 Maven Central 依赖，分别核对 [SHA-512](kafka.sha512) 与[依赖锁](kafka-deps.lock)中的 SHA-256。若官方镜像轮换，可将 Apache 历史归档站的同名原件放入缓存，仍需通过相同校验。

```bash
CACHE=/absolute/path/to/cache
OUT=/absolute/path/to/output
python3 tools/kafka.py "$CACHE"
python3 tools/kafka.py "$CACHE" --inventory | diff - components/kafka/reports/inventory.tsv
python3 tools/package.py kafka "$CACHE" --out "$OUT"
```

制包阶段可离线执行。脚本替换 LZ4、Snappy 两份 JAR，保留其余上游文件，新增 `OPSKIT-CHANGES.txt`。按修订后的 JAR 清单逐个核对摘要，仅用其中的 `kafka-clients` 编译 [KafkaProbe.java](../components/kafka/src/KafkaProbe.java)，指定 `--release 17` 并关闭注解处理。ZIP 中保留源码、验收程序、依赖清单和许可，不带 JVM、编译器或构建机的 Java 路径。使用不同工具链时请复核产物差异。[构建记录](../components/kafka/reports/README.md) · [Linux 隔离验收](../tests/README.md)

## 更新和发布

Redis 6.2.21 保留原始 ZIP，仓库中的 [Redis 脚本和模板](../components/redis/src/) 从该 ZIP 提取。其余组件使用上面的制包流程。每个组件目录保留当前版本的一个 `*-offline.zip.sha256`，完整 ZIP 只在本地和 GitHub Releases 保存。版本标签使用文件名去掉 `-offline.zip` 的部分。已有版本不覆盖，内容变更使用新的版本或修订号。

1. 使用当前数据库复扫最终依赖，核对许可证和需分发的源码。可复核的输入、匹配项与范围见 [Nacos 扫描记录](../components/nacos/reports/README.md)、[RabbitMQ 核验记录](../components/rabbitmq/reports/README.md)和 [Kafka 扫描记录](../components/kafka/reports/README.md)。新依赖、加载器、JRE 和目标系统变更后均须重新验证。
2. 在全新目录解压并执行[部署测试](../tests/README.md)。把各成品和对应校验文件放入各自的 `components/<组件>/`，同步更新首页版本、ZIP 与校验文件的 Release 直链和[发布标题](publish.py)。运行 `python3 tools/publish.py` 进行本地检查，确认标签与附件清单后提交。该命令不会联网或发布。
3. 使用有写权限的 GitHub CLI 账号。仅推送本次更新的轻量标签，确保它指向本地提交。发布命令创建对应 Release，上传 ZIP 和校验文件，匿名下载并逐一比对 SHA-256。已存在的 Release 只校验，不替换附件。网络中断后先核实有无残留草稿和缺失附件。
4. 直链校验通过后推送主分支。以下示例只更新 Redis，同时发布多个组件时推送对应标签并逐个指定 `--component`。省略该选项会检查并尝试发布全部组件。

```bash
git push origin HEAD:refs/tags/redis-6.2.21 &&
python3 tools/publish.py --publish --component redis &&
git push origin HEAD:refs/heads/main
```
