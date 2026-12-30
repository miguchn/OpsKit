#!/usr/bin/env python3
"""Pack only explicit, immutable inputs. Build outputs are never read from a deployment."""
import argparse
import hashlib
import re
import stat
import struct
import tarfile
import tempfile
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
TOOLS = ROOT / "tools"
NACOS = "nacos-3.3.1-opskit1-offline.zip"
GATEWAY = "nginx-1.30.9-keepalived-2.4.3-offline.zip"
MACHINES = {"x86_64": 62, "aarch64": 183}
JRE = {
    "aarch64": ("aarch64", "52bc58323d9266538a6361a3cf8365fc1186dd9510d7f33f623681c4aabb7e72"),
    "x86_64": ("x64", "18f44fab9065217f3ba61d0eef8a7b5f3c3713aa7293001b0d4ac10ede3850f0"),
}
REVISION = "7359d17b85238f31e955a4829095d54fcebb64f5e3d618496e728abe014aa867"


def sha(data):
    return hashlib.sha256(data).hexdigest()


def verified(path, digest):
    data = path.read_bytes()
    if sha(data) != digest:
        raise ValueError(f"Unexpected digest: {path}")
    return data


def member(archive, name):
    with tarfile.open(archive, 'r:gz') as src:
        return src.extractfile(name).read()


def nacos(files, cache, component):
    archive = cache / 'nacos-server-3.3.1-opskit.tar.gz'
    files['payload/nacos-server-3.3.1.tar.gz'] = verified(archive, REVISION)
    files['mysql-schema.sql'] = member(archive, 'nacos/conf/mysql-schema.sql')
    for arch, (vendor, digest) in JRE.items():
        jre = cache / f'OpenJDK21U-jre_{vendor}_linux_hotspot_21.0.13.1_2.tar.gz'
        files[f'payload/jre-{arch}.tar.gz'] = verified(jre, digest)
    files['nacos-deps.lock'] = (TOOLS / 'nacos-deps.lock').read_bytes()
    if not member(archive, 'nacos/OPSKIT-CHANGES.txt').endswith(files['nacos-deps.lock']):
        raise ValueError('Nacos dependency manifest mismatch')
    for name in ['README.md', 'advisories.tsv', 'opskit-inventory.tsv']:
        files['reports/' + name] = (component / 'reports' / name).read_bytes()


def gateway(files, cache, native):
    for arch, machine in MACHINES.items():
        folder = native / arch
        manifest = (folder / 'native.sha256').read_text()
        for name in ['nginx', 'keepalived']:
            digest = re.search(r'^([a-f0-9]{64})  ' + name + '$', manifest, re.M)
            data = verified(folder / name, digest.group(1))
            if data[:6] != b'\x7fELF\x02\x01' or struct.unpack_from('<H', data, 18)[0] != machine:
                raise ValueError(f'Wrong architecture: {folder / name}')
            files[f'payload/{arch}/{name}'] = data
        files[f'build/{arch}.txt'] = (folder / 'packages.txt').read_bytes()
    for line in (TOOLS / 'native.sha256').read_text().splitlines():
        digest, name = line.split()
        data = verified(cache / name, digest)
        if name.startswith("keepalived-"):
            files['build/' + name] = data
    for filename in ['build-native.sh', 'native.sha256']:
        files['build/' + filename] = (TOOLS / filename).read_bytes()
    for pkg, license_file in [('nginx-1.30.9', 'LICENSE'), ('keepalived-2.4.3', 'COPYING'),
                              ('openssl-3.5.10', 'LICENSE.txt'), ('pcre2-10.50', 'LICENCE.md')]:
        files['licenses/' + pkg + '.txt'] = member(cache / (pkg + '.tar.gz'), pkg + '/' + license_file)
    for name in ['musl-COPYRIGHT', 'zlib-LICENSE']:
        files['licenses/' + name] = (TOOLS / 'licenses' / name).read_bytes()


def package(opts):
    is_nacos = opts.component == 'nacos'
    component = ROOT / 'components' / opts.component
    names = ['setup.sh', 'start.sh', 'stop.sh', 'verify.sh']
    if is_nacos:
        names += ['nacos.sh', 'defaults.properties']
    else:
        names += ['gateway.sh', 'health.sh', 'templates/keepalived.conf',
                  'templates/nginx.conf', 'templates/proxy.conf']
    files = {name: (component / 'src' / name).read_bytes() for name in names}
    files['common.sh'] = (TOOLS / 'common.sh').read_bytes()
    files['INSTALL.md'] = (component / '安装说明.md').read_bytes()
    if is_nacos:
        nacos(files, opts.cache, component)
    else:
        if not opts.native:
            raise ValueError("Provide --native with aarch64 and x86_64 outputs")
        gateway(files, opts.cache, opts.native)
    files['SHA256SUMS'] = ''.join(f'{sha(files[name])}  {name}\n' for name in sorted(files)).encode()
    dest = (opts.out or component) / (NACOS if is_nacos else GATEWAY)
    dest.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=dest.parent) as work:
        tmp = Path(work) / dest.name
        with zipfile.ZipFile(tmp, 'w') as z:
            for name, data in sorted(files.items()):
                info = zipfile.ZipInfo(f'{opts.component}/{name}', (2026, 12, 30, 0, 0, 0))
                info.create_system = 3
                runnable = name in {'setup.sh', 'start.sh', 'stop.sh', 'verify.sh', 'health.sh'} or \
                    name.endswith(('/nginx', '/keepalived'))
                info.external_attr = (stat.S_IFREG | (0o755 if runnable else 0o644)) << 16
                if not name.endswith('.tar.gz'):
                    info.compress_type = zipfile.ZIP_DEFLATED
                z.writestr(info, data)
        with zipfile.ZipFile(tmp) as z:
            if z.testzip() or len(z.infolist()) != len(files):
                raise ValueError('ZIP verification failed')
        checksum = f'{sha(tmp.read_bytes())}  {dest.name}\n'
        tmp.replace(dest)
        dest.with_suffix('.zip.sha256').write_text(checksum)
    print(checksum, end='')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('component', choices=['nacos', 'nginx-keepalived'])
    parser.add_argument('cache', type=Path)
    parser.add_argument('--native', type=Path)
    parser.add_argument('--out', type=Path)
    package(parser.parse_args())
