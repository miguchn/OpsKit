# Nacos 3.3.1 离线依赖核验

2026-12-30 使用 OSV-Scanner 2.8.1 对两份 tar.gz 中的主 JAR、内嵌 JAR 与插件逐一清点。漏洞库来自 [OSV Maven 快照](https://osv-vulnerabilities.storage.googleapis.com/Maven/all.zip)，更新时间为 2026-12-30 00:34:07 UTC，SHA-256 为 `f77c10ca345c2a9f37415321fa27e6f818dae1dcc4063cb5add20dbc9a1a2195`。

| 归档 | JAR 文件 | 可识别 Maven 坐标和版本 | 匹配公告 |
| --- | ---: | ---: | ---: |
| [官方 3.3.1](https://github.com/alibaba/nacos/releases/tag/3.3.1) | 232 | 240 | 25（严重 6、高 10、中 7、低 2） |
| OpsKit 修订版 1 | 232 | 239 | 0 |

## 范围和复核

- 官方包 SHA-256 为 `e6fb1012f4ccc5822837fbdf3b9ccf295b9a947f092744b8f45158cb40c7762b`，修订包为 `7359d17b85238f31e955a4829095d54fcebb64f5e3d618496e728abe014aa867`。
- `*-inventory.tsv` 列出路径、坐标和 JAR 摘要。官方包中 138 条坐标取自 Maven 元数据，102 条通过 Maven Central 公开归档的 SHA-1 比对确定。修订包中 80 个替换 JAR 的 SHA-256 与构建锁文件一致，另在外层 JAR 同步升级 Spring Boot 类加载器。
- OpenTelemetry SDK Trace 新版本仍内嵌 JCTools 类，但未携带该内嵌库的独立 Maven 版本记录，故识别数少一项。聚合 JAR 内的多个坐标共用所在 JAR 的摘要。
- `advisories.tsv` 列出官方包命中公告和修订版采用的版本。严重性取 GitHub 公告分级。`*-osv-scanner.json` 是复核输入，`*-result.json` 是完整匹配输出，已将扫描源的本机路径缩短为文件名。

在 [OSV-Scanner 离线模式](https://google.github.io/osv-scanner/usage/offline-mode/) 下，将 Maven 快照保存至 `$OSV_SCANNER_LOCAL_DB_CACHE_DIRECTORY/osv-scalibr/Maven/all.zip`，在本目录执行以下命令。原包预期退出 1 表示有匹配，修订包预期退出 0。更新数据库后结果可能变化。

```bash
osv-scanner scan source --offline --all-vulns --all-packages --format=json --lockfile osv-scanner:upstream-osv-scanner.json
osv-scanner scan source --offline --all-vulns --all-packages --format=json --lockfile osv-scanner:opskit-osv-scanner.json
```

版本范围匹配无法证明漏洞在当前部署下可触发。零匹配仅覆盖本次识别出的 Maven 坐标和当日数据库，不覆盖未标版本的内嵌代码、前端、原生库、JRE、宿主机、实际配置或未知漏洞。修订版为 OpsKit 维护的组合，未取得 Nacos 官方兼容性认证。
