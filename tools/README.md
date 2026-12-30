# 制包与版本核验

2026-12-30。本目录供维护者使用。部署机只需要成品和可信的校验值。构建请使用全新环境和独立输出目录，不要在部署后的目录上制包。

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

- [Nacos 3.3.1](https://github.com/alibaba/nacos/releases/tag/3.3.1) 和 [Eclipse Temurin 21.0.13.1+2](https://github.com/adoptium/temurin21-binaries/releases/tag/jdk-21.0.13.1+2) 使用 GitHub Release 的 SHA-256。该 JRE 含 [Adoptium 11 月安全更新](https://adoptium.net/news/2026/11/temurin-november-2026-cspu-java4shell)。两个架构的 JRE 归档按原始字节随包提供。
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

## 更新和发布

Redis 6.2.21 保留原始 ZIP，仓库中的 [Redis 脚本和模板](../components/redis/src/) 从该 ZIP 提取。两个新组件使用上面的制包流程。每个组件目录保留当前版本的一个 `*-offline.zip.sha256`，完整 ZIP 只在本地和 GitHub Releases 保存。版本标签使用文件名去掉 `-offline.zip` 的部分。已有版本不覆盖，内容变更使用新的版本或修订号。

1. 使用当前数据库复扫最终依赖，核对许可证和需分发的源码。可复核的输入、匹配项与范围见 [Nacos 扫描记录](../components/nacos/reports/README.md)。新依赖、加载器、JRE 和目标系统变更后均须重新验证。
2. 在全新目录解压并执行[部署测试](../tests/README.md)。把三个成品和对应校验文件放入各自的 `components/<组件>/`，同步更新首页的版本、直链和 [发布标题](publish.py)。运行 `python3 tools/publish.py` 进行本地检查，确认输出的标签与附件清单后提交。该命令不会联网或发布。
3. 使用有写权限的 GitHub CLI 账号。仅推送本次更新的轻量标签，确保它指向本地提交。发布命令创建对应 Release，上传 ZIP 和校验文件，匿名下载并逐一比对 SHA-256。已存在的 Release 只校验，不替换附件。网络中断后先核实有无残留草稿和缺失附件。
4. 直链校验通过后推送主分支。以下示例只更新 Redis，首次同时发布三个组件时将三个标签一起推送，发布命令省略 `--component redis`。

```bash
git push origin HEAD:refs/tags/redis-6.2.21 &&
python3 tools/publish.py --publish --component redis &&
git push origin HEAD:refs/heads/main
```
