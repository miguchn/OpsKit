"""Build the Kafka variant from pinned Apache and Maven inputs. Only the build host needs javac."""
import argparse
import gzip
import hashlib
import io
import subprocess
import tarfile
import tempfile
from pathlib import Path

VERSION = '4.4.0'
ARCHIVE = f'kafka-{VERSION}-offline.zip'
LOCK = Path(__file__).with_suffix('.sha512')
DEPS = Path(__file__).with_name('kafka-deps.lock')
SHA512, NAME = LOCK.read_text().split()
PREFIX = NAME.removesuffix('.tgz') + '/'
PAYLOAD = NAME.removesuffix('.tgz') + '-opskit.tgz'
UPSTREAM = f'https://downloads.apache.org/kafka/{VERSION}/{NAME}'
CENTRAL = 'https://repo.maven.apache.org/maven2/'


def dependencies():
    for line in DEPS.read_text().splitlines():
        if line and not line.startswith('#'):
            group, artifact, old, new, digest = line.split()
            jar = f'{artifact}-{new}.jar'
            path = f"{group.replace('.', '/')}/{artifact}/{new}/{jar}"
            yield f'{artifact}-{old}.jar', jar, digest, CENTRAL + path


def verified(path, digest, algorithm='sha256'):
    data = path.read_bytes()
    if hashlib.new(algorithm, data).hexdigest() != digest:
        raise ValueError(f'{algorithm} mismatch: {path}')
    return data


def fetch(cache):
    cache.mkdir(parents=True, exist_ok=True)
    sources = [(NAME, SHA512, 'sha512', UPSTREAM)]
    sources.extend((jar, digest, 'sha256', url) for _, jar, digest, url in dependencies())
    with tempfile.TemporaryDirectory(dir=cache) as work:
        for name, digest, algorithm, url in sources:
            dest = cache / name
            if dest.exists():
                verified(dest, digest, algorithm)
            else:
                tmp = Path(work) / name
                subprocess.run(['curl', '-q', '-fsSL', '--retry', '3', '--proto', '=https',
                                '--proto-redir', '=https', '-o', tmp, url], check=True)
                verified(tmp, digest, algorithm)
                tmp.replace(dest)
            print('PASS', algorithm, dest)


def rebuild(cache):
    """Keep all upstream files except the two replaced codecs. Add a separate change notice."""
    data = verified(cache / NAME, SHA512, 'sha512')
    changes = {PREFIX + 'libs/' + old: (PREFIX + 'libs/' + jar, verified(cache / jar, digest))
               for old, jar, digest, _ in dependencies()}
    output = io.BytesIO()
    with tarfile.open(fileobj=io.BytesIO(data), mode='r|gz') as source, \
            gzip.GzipFile(filename='', fileobj=output, mode='wb', mtime=0, compresslevel=6) as gz, \
            tarfile.open(fileobj=gz, mode='w|') as dest:
        for entry in source:
            if entry.isdir():
                dest.addfile(entry)
                continue
            if not entry.isfile() or not entry.name.startswith(PREFIX) or '..' in entry.name.split('/'):
                raise ValueError(f'Unexpected archive entry: {entry.name}')
            if entry.name in changes:
                entry.name, replacement = changes.pop(entry.name)
                entry.size = len(replacement)
                entry.pax_headers.pop('path', None)
                dest.addfile(entry, io.BytesIO(replacement))
            else:
                dest.addfile(entry, source.extractfile(entry))
        if changes:
            raise ValueError(f'Unmatched dependencies: {list(changes)}')
        content = (b'OpsKit distribution of Apache Kafka 4.4.0. Original LICENSE and NOTICE retained.\n'
                   b'The following replacements supersede the codec versions listed in LICENSE.\n'
                   + DEPS.read_bytes())
        notice = tarfile.TarInfo(PREFIX + 'OPSKIT-CHANGES.txt')
        notice.size = len(content)
        dest.addfile(notice, io.BytesIO(content))
    return output.getvalue()


def inventory(data):
    jars = {}
    with tarfile.open(fileobj=io.BytesIO(data), mode='r|gz') as source:
        for entry in source:
            name = entry.name.removeprefix(PREFIX)
            if name.startswith('libs/') and name.endswith('.jar'):
                if name in jars:
                    raise ValueError(f'Duplicate JAR: {name}')
                jars[name] = hashlib.file_digest(source.extractfile(entry), 'sha256').hexdigest()
    return ('path\tsha256\n' + ''.join(f'{name}\t{jars[name]}\n' for name in sorted(jars))).encode()


def add_payload(files, cache, component):
    data = rebuild(cache)
    files['payload/' + PAYLOAD] = data
    files['build/kafka.sha512'] = LOCK.read_bytes()
    files['build/kafka-deps.lock'] = DEPS.read_bytes()
    manifest = inventory(data)
    if manifest != (component / 'reports/inventory.tsv').read_bytes():
        raise ValueError('Kafka JAR inventory mismatch')
    files['build/inventory.tsv'] = manifest
    with tempfile.TemporaryDirectory() as work:
        dest = Path(work)
        client = dest / f'kafka-clients-{VERSION}.jar'
        with tarfile.open(fileobj=io.BytesIO(data), mode='r:gz') as source:
            client.write_bytes(source.extractfile(PREFIX + 'libs/' + client.name).read())
        src = dest / 'KafkaProbe.java'
        src.write_bytes(files[src.name])
        subprocess.run(['javac', '--release', '17', '-encoding', 'UTF-8', '-proc:none',
                        '-cp', client, '-d', dest, src], check=True)
        probe, = dest.glob('*.class')
        files['probe/KafkaProbe.class'] = probe.read_bytes()


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('cache', type=Path)
    parser.add_argument('--inventory', action='store_true', help='Print the patched JAR inventory offline')
    args = parser.parse_args()
    if args.inventory:
        print(inventory(rebuild(args.cache)).decode(), end='')
    else:
        fetch(args.cache)
