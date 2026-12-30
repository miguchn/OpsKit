# RabbitMQ 4.4.2 离线包依赖核验

2026-12-30 复核 `rabbitmq-4.4.2-erlang-27.3.4.21-offline.zip`，SHA-256 为 `1edd580ac4a097420ad20098192182a772c778c3d80aab47eb1907d65addc1e8`。外层校验文件、包内 22 项摘要和构建输入锁一致。

[依赖清单](inventory.tsv) 记录服务端 81 份、命令行工具 7 份、两种架构各 21 份 Erlang 应用声明，以及 OTP 版本文件、libcrypto 和部分管理页面脚本。路径从 ZIP 内的 `rabbitmq/` 起算，`!/` 表示进入内层归档。每行 SHA-256 对应该行路径指向的文件，应用版本取自 `.app` 的 `vsn`。

| 核对范围 | 公开公告与结果 |
| --- | --- |
| RabbitMQ 4.4.2 和 OTP 27.3.4.21 | 对照 [RabbitMQ 的 165 条上游公告](https://github.com/rabbitmq/rabbitmq-server/security/advisories)和 [OTP 的 91 条上游公告](https://github.com/erlang/otp/security/advisories)，按分支和修复版本核对，未命中受影响版本。两种架构的 OTP 应用版本一致。 |
| Erlang 应用 | [OSV Hex 快照](https://osv-vulnerabilities.storage.googleapis.com/Hex/all.zip)共 573 条记录。按 107 个去重应用名匹配到 36 条同名记录，涉及 cowboy、cowlib、gun、jose、rabbit_common，随包版本均在受影响范围外。 |
| OpenSSL 3.5.10 | 两份 libcrypto 与 [构建结果锁](../../../tools/rabbitmq-crypto.sha256)一致。[上游 12 月 29 日公告](https://openssl-library.org/news/secadv/20261229.txt)涉及四项修复。四个修复补丁和一个测试补丁与[源码锁](../../../tools/native.sha256)一致，版本字符串仍为 3.5.10。 |
| 管理页面 | 按文件名识别 jQuery 3.5.1、Flot 0.8.1、Sammy 0.7.6、oidc-client-ts 3.0.1，对照 [GitHub npm 公告](https://github.com/advisories?query=ecosystem%3Anpm)，未匹配到受影响版本。 |

OSV Hex 快照更新时间为 2026-12-28 16:34:01 UTC，SHA-256 为 `f0ca29e41d7d96b71d0868096ac5f157264862964916b4eb076b584601cbdbc2`。

## 已知匹配和范围

[官方通用包](https://github.com/rabbitmq/rabbitmq-server/releases/tag/v4.4.2)的 `escript/rabbitmq-diagnostics` 与 `rabbitmqctl` 等命令共用一份归档。内嵌 Elixir 1.18.4 匹配四条中危公告，涉及不可信输入导致的资源消耗。分别为 [URI](https://github.com/elixir-lang/elixir/security/advisories/GHSA-327h-97cv-59xg)、[JSON](https://github.com/elixir-lang/elixir/security/advisories/GHSA-rp5q-xqhq-926h)、[List](https://github.com/elixir-lang/elixir/security/advisories/GHSA-jf5q-v438-665c) 和 [Version](https://github.com/elixir-lang/elixir/security/advisories/GHSA-w2h8-8x3g-278p)。建议仅用可信输入管理受信节点，跟进上游 CLI 更新并复测。

OpsKit 的安装、启停和验收脚本不调用这些管理命令。启动脚本直接启动服务端，停机时核对进程归属后发送 TERM，消息验收由 [Erlang 脚本](../src/probe.escript)完成。离线包保留了上游原始归档，因此仍包含这些管理命令。

本次核对限于清单可识别的版本及公开公告，未验证 CLI 调用路径能否触发这些问题，也未覆盖所有前端资产与宿主机系统库。不能据此认定服务端存在相同问题或整包没有风险。
