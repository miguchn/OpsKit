# Kafka 4.4.0 离线包核验

2026-12-30 核验 `kafka-4.4.0-offline.zip`，共 16 个文件、135,456,046 字节。ZIP SHA-256 为 `c56e0a89cb35c3b7a7b2d0a8bb30912f83aa6d7a85efb4c4a3d2fbe5f005ee9b`。

## 上游与修订

[Apache Kafka 4.4.0](https://downloads.apache.org/kafka/4.4.0/) 原件 `kafka_2.13-4.4.0.tgz` 的 SHA-256 为 `5d46df16e8dbd228fed83c3e6fc4306916cf3d9156184a7fc2462e9ad9711a7d`。已核对 [Apache 发布的 SHA-512](https://downloads.apache.org/kafka/4.4.0/kafka_2.13-4.4.0.tgz.sha512) 和仓库[摘要锁](../../../tools/kafka.sha512)。在 Debian 13 使用 `sqv`、Apache Kafka 的 [KEYS](https://downloads.apache.org/kafka/KEYS) 与[分离签名](https://downloads.apache.org/kafka/4.4.0/kafka_2.13-4.4.0.tgz.asc)验证原件，签名指纹为 `1817905E3B2708B11A24B88E9AFA6F66CC8C3534`。签名仅对应 Apache 发行原件。

OpsKit 依据[依赖锁](../../../tools/kafka-deps.lock)替换两份压缩库，修订归档 `payload/kafka_2.13-4.4.0-opskit.tgz` 的 SHA-256 为 `80d147a10c3d3df0c8aaf9128bbc5dfc81aa13b0779a91b18574a2afb2c6d1b3`。其余 224 个普通文件内容和权限、7 个目录权限与上游一致，保留 Apache 的 `LICENSE`、`NOTICE` 及 `licenses/`。新增 `OPSKIT-CHANGES.txt` 说明原许可清单中两项版本的变更。OpsKit 许可见 `licenses/OpsKit-MIT.txt`。

| 组件 | 原版本 | 实际分发版本 | 原版本匹配公告 |
| --- | --- | --- | --- |
| LZ4 | 1.11.2 | [1.11.4](https://repo.maven.apache.org/maven2/at/yawk/lz4/lz4-java/1.11.4/) | 1 高、1 中、1 低 |
| Snappy | 1.1.10.7 | [1.1.10.13](https://repo.maven.apache.org/maven2/org/xerial/snappy/snappy-java/1.1.10.13/) | 3 高、1 中 |

两份替换件均按 SHA-256 锁定，含 Linux x86_64 和 aarch64 原生库。部署验收以 LZ4 和 Snappy 分别压缩、写入和读回。另按 [Apache Kafka 安全公告 CVE-2026-114349](https://kafka.apache.org/community/cve-list/) 在各 Broker 设置 `max.decompressed.message.bytes=8388608`，将单条记录解压后大小限制为 8 MiB。请注意主题级配置可以覆盖该值。

## 扫描范围与复跑

OSV-Scanner 2.8.1 离线使用 [OSV Maven 快照](https://osv-vulnerabilities.storage.googleapis.com/Maven/all.zip)，更新时间为 2026-12-30 00:34:07 UTC，共 7,457 条记录，SHA-256 为 `f77c10ca345c2a9f37415321fa27e6f818dae1dcc4063cb5add20dbc9a1a2195`。上游 110 个去重坐标匹配 [7 条公告](advisories.tsv)，修订后同一快照下的 110 个坐标无匹配。

- [上游依赖](upstream-maven-inventory.tsv)和[修订依赖](opskit-maven-inventory.tsv)列出每个 JAR、来源依据和摘要。按内嵌 Maven 元数据、Maven Central 校验值或已核验的 Kafka 归档名称及版本识别。29 个 Kafka 模块按 Apache 发行归档识别。kafka-clients 中的 commons-net 元数据与独立库对应同一坐标，因此 110 个 JAR 有 111 条映射记录。
- [实际 JAR 清单](inventory.tsv)与修订依赖逐文件核对。扫描[原包输入](upstream-osv-scanner.json)和[修订包输入](opskit-osv-scanner.json)均按坐标去重。[原包结果](upstream-result.json)与[修订结果](opskit-result.json)保留匹配标识、版本范围与分级，省略公告长文，扫描路径缩短为文件名。

按 [OSV-Scanner 离线模式](https://google.github.io/osv-scanner/usage/offline-mode/) 将快照保存至 `$OSV_SCANNER_LOCAL_DB_CACHE_DIRECTORY/osv-scalibr/Maven/all.zip`，在本目录运行。首次命令在匹配公告时退出 1，请分别执行。

```bash
osv-scanner scan source --offline --all-vulns --all-packages --format=json --lockfile osv-scanner:upstream-osv-scanner.json
osv-scanner scan source --offline --all-vulns --all-packages --format=json --lockfile osv-scanner:opskit-osv-scanner.json
```

[验收程序](../src/KafkaProbe.java)使用 macOS arm64 上的 Temurin 21.0.13.1、`javac --release 17` 编译，class 的 SHA-256 为 `e2a9782e0db5ce4261f01908d99f0a0144c4d3d5b95ab683f468aadaa4ba7c05`。Python 3.14.3、同一缓存和编译工具链，在两个目录分别制包，ZIP 和校验文件逐字节一致。[制包命令](../../../tools/README.md#kafka-kraft) · [部署与验收](../../../tests/README.md)

版本匹配不能判定公告在具体部署中是否可触发。核验限于已识别的 Maven 坐标及当日快照，未覆盖全部内嵌代码、原生库、宿主机和外部 Java。版本及数据库变动后需要重新核验。此组合由 OpsKit 维护。
