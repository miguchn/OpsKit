"""Read-only checks of GitHub Release links, checksums and offline archives."""
import argparse
import csv
import hashlib
import io
import json
import re
import stat
import subprocess
import tarfile
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
DOWNLOAD = 'https://github.com/miguchn/OpsKit/releases/download'
ENTRYPOINTS = {'setup.sh', 'start.sh', 'stop.sh', 'verify.sh', 'health.sh', 'redis-console'}


def check_kafka(z, prefix, files):
    lock = (ROOT / 'tools/kafka.sha512').read_bytes()
    deps = (ROOT / 'tools/kafka-deps.lock').read_bytes()
    _, name = lock.decode().split()
    payload = name.removesuffix('.tgz') + '-opskit.tgz'
    assert z.read(prefix + 'build/kafka.sha512') == lock
    assert z.read(prefix + 'build/kafka-deps.lock') == deps
    assert z.read(prefix + 'licenses/OpsKit-MIT.txt') == (ROOT / 'LICENSE').read_bytes()
    assert files == {'INSTALL.md', 'SHA256SUMS', 'common.sh', 'setup.sh', 'start.sh', 'stop.sh',
                     'verify.sh', 'kafka.sh', 'preflight.sh', 'KafkaProbe.java', 'probe/KafkaProbe.class',
                     'build/kafka.sha512', 'build/kafka-deps.lock', 'build/inventory.tsv',
                     'licenses/OpsKit-MIT.txt', 'payload/' + payload}
    probe = z.read(prefix + 'probe/KafkaProbe.class')
    assert probe[:4] == bytes.fromhex('cafebabe') and int.from_bytes(probe[6:8], 'big') == 61
    data = z.read(prefix + 'payload/' + payload)
    assert hashlib.sha256(data).hexdigest() in (ROOT / 'components/kafka/reports/README.md').read_text()
    inventory = z.read(prefix + 'build/inventory.tsv')
    assert inventory == (ROOT / 'components/kafka/reports/inventory.tsv').read_bytes()
    jars = {}
    root = name.removesuffix('.tgz') + '/'
    with tarfile.open(fileobj=io.BytesIO(data), mode='r:gz') as tar:
        assert len(tar.getnames()) == len(set(tar.getnames()))
        for entry in tar:
            assert entry.isdir() or entry.isfile()
            assert '..' not in entry.name.split('/') and not entry.name.startswith('/')
            if entry.isdir():
                continue
            assert entry.name.startswith(root)
            path = entry.name.removeprefix(root)
            assert path.split('/')[0] not in {'jdk', 'jre'} and not path.endswith(('/java', '/javac', '/libjvm.so'))
            if path.startswith('libs/') and path.endswith('.jar'):
                jars[path] = hashlib.file_digest(tar.extractfile(entry), 'sha256').hexdigest()
        for script in ['kafka-storage', 'kafka-server-start', 'kafka-run-class']:
            assert tar.getmember(root + 'bin/' + script + '.sh').mode & 0o111
        for filename in ['LICENSE', 'NOTICE', 'config/tools-log4j2.yaml']:
            assert tar.getmember(root + filename).size
        assert tar.extractfile(root + 'OPSKIT-CHANGES.txt').read().endswith(deps)
        for line in deps.decode().splitlines():
            if not line or line.startswith('#'):
                continue
            _, artifact, old, new, digest = line.split()
            assert f'libs/{artifact}-{old}.jar' not in jars
            path = f'libs/{artifact}-{new}.jar'
            assert jars[path] == digest
            with zipfile.ZipFile(io.BytesIO(tar.extractfile(root + path).read())) as jar:
                assert jar.testzip() is None
                machines = set()
                for native in jar.namelist():
                    if '/linux/' in native.lower() and native.endswith('.so'):
                        header = jar.read(native)[:20]
                        if header[:6] == b'\x7fELF\x02\x01':
                            machines.add(int.from_bytes(header[18:20], 'little'))
                assert {62, 183} <= machines
    assert len(jars) == 110 and jars == dict(line.split() for line in inventory.decode().splitlines()[1:])


def check_kafka_reports(reports):
    files = dict(line.split() for line in (reports / 'inventory.tsv').read_text().splitlines()[1:])
    with (reports / 'opskit-maven-inventory.tsv').open() as stream:
        rows = list(csv.DictReader(stream, delimiter='\t'))
    assert len(files) == 110 and {r['path'] for r in rows} == files.keys()
    assert all(files[r['path']] == r['sha256'] for r in rows)
    coords = {(r['groupId'] + ':' + r['artifactId'], r['version']) for r in rows}
    assert len(coords) == 110
    for name in ['opskit-osv-scanner.json', 'opskit-result.json']:
        data = json.loads((reports / name).read_text())
        packages = [p for source in data['results'] for p in source['packages']]
        assert {(p['package']['name'], p['package']['version']) for p in packages} == coords
        assert not any(p.get('vulnerabilities') for p in packages)


def check_rabbitmq(z, prefix, files, hashes):
    inputs = ROOT / 'tools/rabbitmq.sha256'
    locked = {name: digest for digest, name in map(str.split, inputs.read_text().splitlines())}
    server = 'rabbitmq-server-generic-unix-4.4.2.tar.xz'
    assert hashes['payload/' + server] == locked[server]
    assert z.read(prefix + 'build/rabbitmq.sha256') == inputs.read_bytes()
    assert z.read(prefix + 'build/rabbitmq.py') == (ROOT / 'tools/rabbitmq.py').read_bytes()
    assert z.read(prefix + 'licenses/OpsKit-MIT.txt') == (ROOT / 'LICENSE').read_bytes()
    assert b'Apache License' in z.read(prefix + 'licenses/Erlang_ASL2_LICENSE.txt')
    assert {name for name in files if name.startswith('payload/')} == {
        'payload/' + server, 'payload/erlang-x86_64.tar.gz', 'payload/erlang-aarch64.tar.gz',
        'payload/x86_64/libcrypto.so.3', 'payload/aarch64/libcrypto.so.3'}
    for name in ['native.sha256', 'build-rabbitmq-crypto.sh', 'rabbitmq-crypto.sha256']:
        assert z.read(prefix + 'build/' + name) == (ROOT / 'tools' / name).read_bytes()
    for line in (ROOT / 'tools/rabbitmq-crypto.sha256').read_text().splitlines():
        digest, name = line.split()
        file = 'licenses/OpenSSL-LICENSE.txt' if name == 'LICENSE.txt' else 'payload/' + name
        assert hashes[file] == digest
    for arch, machine in [('x86_64', 62), ('aarch64', 183)]:
        data = z.read(prefix + f'payload/erlang-{arch}.tar.gz')
        with tarfile.open(fileobj=io.BytesIO(data), mode='r:gz') as tar:
            for entry in tar:
                assert not entry.name.startswith('/') and '..' not in entry.name.split('/')
                assert entry.isdir() or entry.isfile() or entry.issym()
                if entry.issym():
                    assert re.fullmatch(r'\.\./erts-[0-9.]+/bin/[a-z_]+', entry.linkname)
                    assert tar.getmember(entry.linkname[3:]).isfile()
            assert tar.extractfile('releases/27/OTP_VERSION').read().strip() == b'27.3.4.21'
            assert b'/usr/lib64/erlang' not in tar.extractfile('bin/erl').read()
            beam, = (m for m in tar if m.name.endswith('/bin/beam.smp'))
            assert beam.mode & 0o111
            hdr = tar.extractfile(beam).read(20)
            assert hdr[:6] == b'\x7fELF\x02\x01' and int.from_bytes(hdr[18:20], 'little') == machine


def check_archive(component, path, digest):
    with path.open('rb') as stream:
        assert hashlib.file_digest(stream, 'sha256').hexdigest() == digest, path
    prefix = component.name + '/'
    src = component / 'src'
    with zipfile.ZipFile(path) as z:
        names = z.namelist()
        assert len(names) == len(set(names)) and all(name.startswith(prefix) for name in names)
        files = {name[len(prefix):] for name in names}
        if component.name == 'redis':
            # The original Redis package has no internal manifest.
            binaries = {f'version/{arch}/redis-{exe}' for exe in ('cli', 'server')
                        for arch in ('6.2.21/aarch64', 'x86_64/centos')}
            assert binaries | {'redis-console', 'setup.sh', 'start.sh', 'stop.sh'} <= files
            for name in files:
                if name.endswith(('.conf', '.sh')) or name == 'redis-console':
                    assert (src / name).is_file(), name
            hashes = {}
        else:
            lines = z.read(prefix + 'SHA256SUMS').decode().splitlines()
            hashes = {name: value for value, name in (line.split() for line in lines)}
            assert len(lines) == len(hashes) and set(hashes) == files - {'SHA256SUMS'}
            assert z.read(prefix + 'common.sh') == (ROOT / 'tools/common.sh').read_bytes()
            assert z.read(prefix + 'INSTALL.md') == (component / '安装说明.md').read_bytes()
        if component.name == 'nacos':
            # Revision 2 reuses the entire revision 1 server payload and its dependency lock.
            server = 'payload/nacos-server-3.3.1.tar.gz'
            assert {name for name in files if name.startswith('payload/')} == {server}
            assert hashes[server] == '7359d17b85238f31e955a4829095d54fcebb64f5e3d618496e728abe014aa867'
            assert z.read(prefix + 'nacos-deps.lock') == (ROOT / 'tools/nacos-deps.lock').read_bytes()
            assert 'java.sh' in files and not (z.getinfo(prefix + 'java.sh').external_attr >> 16) & 0o111
        if component.name == 'rabbitmq':
            check_rabbitmq(z, prefix, files, hashes)
        if component.name == 'kafka':
            check_kafka(z, prefix, files)
        for name in sorted(files):
            assert '..' not in name and not name.startswith('/'), name
            info = z.getinfo(prefix + name)
            if info.is_dir():
                continue
            mode = info.external_attr >> 16
            assert stat.S_ISREG(mode) and not mode & 0o022, name
            if name in ENTRYPOINTS or name.endswith(('/nginx', '/keepalived', '/redis-cli', '/redis-server')):
                assert mode & 0o111 and info.file_size, name
            with z.open(info) as stream:
                actual = hashlib.file_digest(stream, 'sha256').hexdigest()
            if name in hashes:
                assert actual == hashes[name], name
            if name.endswith('.sh') or name == 'redis-console':
                subprocess.run(['bash', '-n'], input=z.read(info), check=True)
        for file in src.rglob('*'):
            if file.is_file():
                assert z.read(prefix + file.relative_to(src).as_posix()) == file.read_bytes(), file
        print('PASS ZIP', path.name, len(files), digest)


if not __debug__:
    raise SystemExit('Checks require Python without -O')
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--metadata-only', action='store_true', help='check Git files without downloading the ZIPs')
args = parser.parse_args()
readme = (ROOT / 'README.md').read_text()
for folder in ('redis', 'nginx-keepalived', 'nacos', 'rabbitmq', 'kafka'):
    component = ROOT / 'components' / folder
    checksum, = component.glob('*.zip.sha256')
    digest, filename = checksum.read_text().split()
    assert re.fullmatch('[0-9a-f]{64}', digest) and checksum.name == filename + '.sha256', checksum
    assert filename.endswith('-offline.zip') and (component / 'src/setup.sh').is_file(), folder
    tag = filename.removesuffix('-offline.zip')
    for asset in (filename, checksum.name):
        url = f'{DOWNLOAD}/{tag}/{asset}'
        assert f']({url})' in readme, url
    if folder == 'kafka':
        check_kafka_reports(component / 'reports')
    if folder in {'rabbitmq', 'kafka'}:
        assert digest in (component / 'reports/README.md').read_text()
        assert digest in (ROOT / 'tests/README.md').read_text()
        assert (component / 'reports/inventory.tsv').is_file()
    if folder == 'nacos':
        results = json.loads((component / 'reports/opskit-result.json').read_text())
        packages = [pkg for src in results['results'] for pkg in src['packages']]
        assert len(packages) == 239 and not any(pkg.get('vulnerabilities') for pkg in packages)
    print('PASS metadata', tag)
    if not args.metadata_only:
        check_archive(component, component / filename, digest)
