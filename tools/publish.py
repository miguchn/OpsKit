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
}


def output(*cmd):
    return subprocess.check_output(cmd, text=True).strip()


def verify_download(tag, path):
    url = f'https://github.com/{REPO}/releases/download/{tag}/{path.name}'
    with path.open('rb') as local:
        expected = hashlib.file_digest(local, 'sha256').digest()
    with subprocess.Popen(['curl', '-fsSL', '--proto', '=https', '--connect-timeout', '20',
                           '--max-time', '1800', url], stdout=subprocess.PIPE) as curl:
        actual = hashlib.file_digest(curl.stdout, 'sha256').digest()
        if curl.wait() or expected != actual:
            raise SystemExit(f'下载或校验失败，请检查对应 Release 和网络后重试。{url}')
    print('PASS', url, flush=True)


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
            digest = checksum.read_text().split()[0]
            requirement = '每台服务器需预装 64 位 Java 21 或更高版本，建议 Java 21 LTS。部署脚本会逐台检查。' if component == 'nacos' else ''
            notes = (f'Linux x86_64 / aarch64 离线部署。{requirement}下载 `{archive.name}` 和同名校验文件，'
                     f'校验通过后解压并运行 `./setup.sh`。\n\n'
                     f'[安装说明](https://github.com/{REPO}/blob/{tag}/components/{component}/安装说明.md)'
                     f'\n\nSHA-256 `{digest}`')
            subprocess.run(['gh', 'release', 'create', tag, str(archive), str(checksum),
                            '--repo', REPO, '--verify-tag', '--title', title, '--notes', notes],
                           check=True)
        for asset in (checksum, archive):
            verify_download(tag, asset)


if __name__ == '__main__':
    main()
