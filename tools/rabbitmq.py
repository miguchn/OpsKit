"""Fetch verified RabbitMQ artifacts or build relocatable OTP payloads without installing RPMs."""
import argparse
import gzip
import hashlib
import io
from pathlib import Path
import stat
import subprocess
import tarfile
import tempfile

VERSION = '4.4.2'
OTP = '27.3.4.21'
ARCHIVE = f'rabbitmq-{VERSION}-erlang-{OTP}-offline.zip'
SERVER = f'rabbitmq-server-generic-unix-{VERSION}.tar.xz'
LOCK = Path(__file__).with_suffix('.sha256')
RPM = {arch: f'erlang-{OTP}-1.el9.{arch}.rpm' for arch in ('x86_64', 'aarch64')}
ORIGINS = {
    SERVER: f'https://github.com/rabbitmq/rabbitmq-server/releases/download/v{VERSION}',
    **{name: f'https://github.com/rabbitmq/erlang-rpm/releases/download/v{OTP}' for name in RPM.values()},
}


def sources(cache, download=False, crypto=False):
    entries = [line.split() for line in LOCK.read_text().splitlines()]
    if len(entries) != len(ORIGINS) or {name for _, name in entries} != ORIGINS.keys():
        raise ValueError('Unexpected RabbitMQ inputs')
    origins = dict(ORIGINS)
    if crypto:
        for line in LOCK.with_name('native.sha256').read_text().splitlines():
            digest, name = line.split()
            if name.startswith('openssl-') or name.endswith('.patch'):
                origins[name] = ('https://github.com/openssl/openssl/commit' if name.endswith('.patch')
                                 else 'https://github.com/openssl/openssl/releases/download/openssl-3.5.10')
                entries.append([digest, name])
    for digest, name in entries:
        path = cache / name
        if download and not path.exists():
            with tempfile.TemporaryDirectory(dir=cache) as staging:
                temp = Path(staging) / name
                subprocess.run(['curl', '-fsSL', '--retry', '3', '--proto', '=https',
                                '--proto-redir', '=https', f'{origins[name]}/{name}', '-o', temp],
                               check=True)
                verify(temp, digest)
                temp.rename(path)
        verify(path, digest)


def verify(path, digest):
    with path.open('rb') as stream:
        if hashlib.file_digest(stream, 'sha256').hexdigest() != digest:
            raise ValueError(f'Unexpected SHA-256: {path}')


def relocate(root):
    # Keep the upstream dynamic locator, but never fall back to a host Erlang.
    for name in ('erl', 'start', 'start_erl'):
        path = (root / 'bin' / name).resolve(strict=True)
        path.relative_to(root)
        text = path.read_text()
        if not text.startswith('#!/usr/bin/sh\n'):
            raise ValueError(f'Unexpected OTP launcher: {name}')
        text = text.replace('#!/usr/bin/sh\n', '#!/bin/sh\n# OpsKit: instance-local OTP, portable shell.\n', 1)
        if name != 'start_erl':
            start = text.index('if [ -z "$ERL_ROOTDIR" ]')
            end = text.index('\nfi\n', start) + 4
            text = text[:start] + 'ROOTDIR="${ERL_ROOTDIR:-${dyn_rootdir:?Cannot locate OTP}}"\n' + text[end:]
        path.write_text(text)


def otp_payload(rpm, machine):
    output = io.BytesIO()
    with tempfile.TemporaryDirectory() as tmp:
        subprocess.run(['bsdtar', '-xf', rpm, '-C', tmp, '--no-same-owner',
                        './usr/lib64/erlang', './usr/share/doc/erlang'], check=True)
        license_text = (Path(tmp) / 'usr/share/doc/erlang/Erlang_ASL2_LICENSE.txt').read_bytes()
        root = (Path(tmp) / 'usr/lib64/erlang').resolve(strict=True)
        if (root / 'releases/27/OTP_VERSION').read_text().strip() != OTP:
            raise ValueError(f'Unexpected Erlang version in {rpm}')
        relocate(root)
        with gzip.GzipFile(fileobj=output, mode='wb', mtime=0, compresslevel=6) as gz, \
                tarfile.open(fileobj=gz, mode='w', format=tarfile.GNU_FORMAT) as tar:
            for path in sorted(root.rglob('*')):
                info = tar.gettarinfo(str(path), arcname=path.relative_to(root).as_posix())
                info.uid = info.gid = info.mtime = 0
                info.uname = info.gname = ''
                if info.issym():
                    if Path(info.linkname).is_absolute() or not path.resolve(strict=True).is_relative_to(root):
                        raise ValueError(f'Non-relocatable OTP link: {path}')
                    tar.addfile(info)
                elif info.isdir():
                    info.mode = 0o755
                    tar.addfile(info)
                elif info.isreg():
                    data = path.read_bytes()
                    if data.startswith(b'\x7fELF') or path.name == 'beam.smp':
                        if data[:6] != b'\x7fELF\x02\x01' or int.from_bytes(data[18:20], 'little') != machine:
                            raise ValueError(f'Unexpected ELF architecture: {path}')
                    info.mode = 0o755 if info.mode & stat.S_IXUSR else 0o644
                    tar.addfile(info, io.BytesIO(data))
                else:
                    raise ValueError(f'Unexpected OTP archive entry: {path}')
    return output.getvalue(), license_text


def add_payloads(files, cache, machines, native):
    sources(cache)
    files[f'payload/{SERVER}'] = (cache / SERVER).read_bytes()
    files['build/rabbitmq.sha256'] = LOCK.read_bytes()
    files['build/rabbitmq.py'] = Path(__file__).read_bytes()
    for build in ['build-rabbitmq-crypto.sh', 'native.sha256', 'rabbitmq-crypto.sha256']:
        files['build/' + build] = LOCK.with_name(build).read_bytes()
    for line in files['build/rabbitmq-crypto.sha256'].decode().splitlines():
        digest, path = line.split()
        verify(native / path, digest)
        data = (native / path).read_bytes()
        if path == 'LICENSE.txt':
            files['licenses/OpenSSL-LICENSE.txt'] = data
        else:
            arch, filename = path.split('/')
            if filename != 'libcrypto.so.3' or data[:6] != b'\x7fELF\x02\x01' or \
                    int.from_bytes(data[18:20], 'little') != machines[arch]:
                raise ValueError(f'Wrong libcrypto: {path}')
            files['payload/' + path] = data
    for arch, name in RPM.items():
        data, license_text = otp_payload(cache / name, machines[arch])
        files[f'payload/erlang-{arch}.tar.gz'] = data
        if files.setdefault('licenses/Erlang_ASL2_LICENSE.txt', license_text) != license_text:
            raise ValueError('Erlang licenses differ across architectures')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description='Download and verify RabbitMQ and two Erlang RPMs')
    parser.add_argument('cache', type=Path)
    parser.add_argument('--crypto', action='store_true', help='also fetch OpenSSL sources and patches')
    args = parser.parse_args()
    args.cache.mkdir(parents=True, exist_ok=True)
    sources(args.cache, download=True, crypto=args.crypto)
    print('PASS RabbitMQ and Erlang SHA-256')
