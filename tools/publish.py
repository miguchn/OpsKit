#!/usr/bin/env python3
"""校验离线包。显式指定 --publish 才向已推送的版本标签发布附件。"""
import argparse
import hashlib
import os
from pathlib import Path
import subprocess
import sys

REPO = 'miguchn/OpsKit'
TITLES = {
    'redis': 'Redis 6.2.21',
    'nginx-keepalived': 'Nginx 1.30.9 + Keepalived 2.4.3',
    'nacos': 'Nacos 3.3.1 · OpsKit 修订版 2（需系统 Java 21+）',
    'rabbitmq': 'RabbitMQ 4.4.2 + Erlang/OTP 27.3.4.21（单机及三机集群）',
    'kafka': 'Kafka 4.4.0 · KRaft 单机及三机集群（需系统 Java 17+）',
}


def output(*cmd):
    return subprocess.check_output(cmd, text=True).strip()


def verify_download(tag, path):
    url = f'https://github.com/{REPO}/releases/download/{tag}/{path.name}'
    with path.open('rb') as local:
        expected = hashlib.file_digest(local, 'sha256').digest()
    with subprocess.Popen(['curl', '-q', '-fsSL', '--proto', '=https', '--connect-timeout', '20',
                           '--max-time', '1800', url], stdout=subprocess.PIPE) as curl:
        actual = hashlib.file_digest(curl.stdout, 'sha256').digest()
        if curl.wait() or expected != actual:
            raise SystemExit(f'下载或校验失败，请检查对应 Release 和网络后重试。{url}')
    print('PASS', url, flush=True)


def release_notes(component, tag, archive, checksum):
    digest = checksum.read_text().split()[0]
    root = f'https://github.com/{REPO}/blob/{tag}'
    if component == 'rabbitmq':
        return (
            '同一份 ZIP 支持 Linux x86_64 和 aarch64，内置 Erlang/OTP。'
            '各节点需 glibc 2.34 及以上，使用专用普通账号。\n\n'
            '下载下方 ZIP 和 .sha256 到新目录，只在第一台执行以下命令。\n\n'
            f'```bash\nsha256sum -c {checksum.name} &&\nunzip {archive.name} &&\n'
            'cd rabbitmq &&\n./setup.sh\n```\n\n'
            '- 单机选 `1`，默认仅本机可连接。\n'
            '- 三机选 `2`，提前配置 SSH 密钥登录并核验主机指纹。'
            '脚本自动分发、组建集群并验证 AMQP 跨节点收发。\n\n'
            f'[安装与维护]({root}/components/rabbitmq/安装说明.md) · [验收记录]({root}/tests/README.md)\n\n'
            f'SHA-256 `{digest}`\n\n'
            '适用于隔离测试网。控制台仅监听本机，AMQP 和节点通信为明文。'
            '上游管理命令内嵌的 Elixir 1.18.4 涉及 4 条中危公告，OpsKit 脚本不调用这些管理命令。'
            f'[依赖核验与使用建议]({root}/components/rabbitmq/reports/README.md)'
        )
    if component == 'kafka':
        return (
            '一份 ZIP 支持 Linux x86_64 和 aarch64。每台机器同时运行 Broker 和 Controller，'
            '无需 ZooKeeper。不含 JDK 或 JRE，脚本逐台检查系统 64 位 Java 17+。\n\n'
            '下载 ZIP 和 .sha256 到新目录，使用专用普通账号，只在第一台执行以下命令。\n\n'
            f'```bash\nsha256sum -c {checksum.name} &&\nunzip {archive.name} &&\n'
            'cd kafka &&\n./setup.sh\n```\n\n'
            '- 单机选 `1`，默认仅本机可连接。\n'
            '- 三机选 `2`，先配置 SSH 密钥并核对主机指纹。本机 IP 排第一，自动分发并验证 KRaft 仲裁、'
            '三副本和压缩消息读写。连接信息见 `output/client.properties`。\n\n'
            f'[安装与维护]({root}/components/kafka/安装说明.md) · [验收记录]({root}/tests/README.md)\n\n'
            f'SHA-256 `{digest}`\n\n'
            'OpsKit 将压缩库更新为 LZ4 1.11.4、Snappy 1.1.10.13，单条记录解压上限为 8 MiB。'
            '通信为明文且未开启认证，仅限隔离网络。'
            f'[依赖与构建核验]({root}/components/kafka/reports/README.md)'
        )
    requirement = '每台服务器需预装 64 位 Java 21 或更高版本，建议 Java 21 LTS。部署脚本会逐台检查。' if component == 'nacos' else ''
    return (f'Linux x86_64 / aarch64 离线部署。{requirement}下载 `{archive.name}` 和同名校验文件，'
            f'校验通过后解压并运行 `./setup.sh`。\n\n'
            f'[安装说明]({root}/components/{component}/安装说明.md)'
            f'\n\nSHA-256 `{digest}`')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--publish', action='store_true', help='创建 Release 并回读公开下载链接')
    parser.add_argument('--component', choices=TITLES, help='仅发布指定组件，默认全部')
    args = parser.parse_args()
    os.chdir(Path(__file__).resolve().parents[1])
    subprocess.run([sys.executable, 'tests/check.py'], check=True)
    if args.publish:
        if output('git', 'status', '--porcelain'):
            raise SystemExit('先提交并核对工作区，再发布。')
        if output('gh', 'api', f'repos/{REPO}', '--jq', '.permissions.push') != 'true':
            raise SystemExit(f'当前 gh 账号缺少 {REPO} 写权限。')
        commit = output('git', 'rev-parse', 'HEAD')
        existing = output('gh', 'api', f'repos/{REPO}/releases', '--paginate',
                          '--jq', '.[].tag_name').splitlines()

    for component, title in TITLES.items():
        if args.component and component != args.component:
            continue
        checksum, = (Path('components') / component).glob('*.zip.sha256')
        archive = checksum.with_suffix('')
        tag = archive.name.removesuffix('-offline.zip')
        print(tag, archive, checksum, flush=True)
        if not args.publish:
            continue
        ref = output('gh', 'api', f'repos/{REPO}/git/ref/tags/{tag}', '--jq', '.object.sha')
        if ref != commit:
            raise SystemExit(f'远端轻量标签 {tag} 未指向本地 HEAD，停止发布。')
        if tag not in existing:
            notes = release_notes(component, tag, archive, checksum)
            subprocess.run(['gh', 'release', 'create', tag, str(archive), str(checksum),
                            '--repo', REPO, '--verify-tag', '--title', title, '--notes', notes],
                           check=True)
        for asset in (checksum, archive):
            verify_download(tag, asset)


if __name__ == '__main__':
    main()
