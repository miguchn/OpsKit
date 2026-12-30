#!/usr/bin/env python3
"""Rebuild the OpsKit Nacos variant from a pinned upstream release and Maven artifacts.

Usage: python3 tools/nacos_patch.py CACHE [--offline]
CACHE contains nacos-server-3.3.1.tar.gz. Maven artifacts are cached in CACHE/maven2/.
The result, nacos-server-3.3.1-opskit.tar.gz, requires Java 21 (Derby 10.17).
"""
import argparse
import copy
import gzip
import hashlib
import io
import os
import re
import tarfile
import tempfile
import time
import urllib.request
import zipfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

SOURCE = "nacos-server-3.3.1.tar.gz"
SHA256 = "e6fb1012f4ccc5822837fbdf3b9ccf295b9a947f092744b8f45158cb40c7762b"
LOCK = Path(__file__).with_name("nacos-deps.lock")
LIB = "BOOT-INF/lib/"
CENTRAL = "https://repo.maven.apache.org/maven2/"


def check(condition, message):
    if not condition:
        raise ValueError(message)


def fetch(cache, dep, offline):
    group, artifact, old, new, sha = dep
    name = f"{artifact}-{new}.jar"
    path = f"{group.replace('.', '/')}/{artifact}/{new}/{name}"
    dest = cache / "maven2" / path
    if not dest.exists():
        check(not offline, f"Offline dependency missing: {path}")
        dest.parent.mkdir(parents=True, exist_ok=True)
        for attempt in range(3):
            try:
                with urllib.request.urlopen(CENTRAL + path, timeout=60) as response:
                    data = response.read()
                break
            except OSError:
                if attempt == 2:
                    raise
                time.sleep(2 ** attempt)
        check(hashlib.sha256(data).hexdigest() == sha, f"Download checksum failure: {path}")
        with dest.open("xb") as file:
            file.write(data)
    data = dest.read_bytes()
    check(hashlib.sha256(data).hexdigest() == sha, f"Cache checksum failure: {path}")
    return f"{artifact}-{old}.jar", (name, data)


def patch_server(original, changes, loader):
    """Preserve the raw bytes of each signed dependency and update both Boot indexes."""
    out = io.BytesIO()
    with zipfile.ZipFile(io.BytesIO(original)) as src, zipfile.ZipFile(io.BytesIO(loader)) as boot:
        entries = set(src.namelist())
        check(len(entries) == len(src.namelist()), "Duplicate entry in upstream JAR")
        check(not any(re.fullmatch(r"META-INF/[^/]+\.(RSA|DSA|EC)", n, re.I) for n in entries),
              "Refusing to modify a signed outer JAR")
        classes = lambda jar: {k for k in jar.namelist() if k.startswith("org/") and k.endswith(".class")}
        check(classes(src) == classes(boot), "Unexpected Spring Boot loader layout")
        mapping = {LIB + old: LIB + new for old, (new, _) in changes.items() if LIB + old in entries}
        with zipfile.ZipFile(out, "w") as dst:
            for info in src.infolist():
                name, item = info.filename, copy.copy(info)
                if name in mapping:
                    item.filename = mapping[name]
                    item.compress_type = zipfile.ZIP_STORED
                    data = changes.pop(name[len(LIB):])[1]
                elif name in ("BOOT-INF/classpath.idx", "BOOT-INF/layers.idx"):
                    data = src.read(info)
                    for old, new in mapping.items():
                        check(data.count(old.encode()) == 1, f"{name} missing {old}")
                        data = data.replace(old.encode(), new.encode())
                elif name.startswith("org/") and name.endswith(".class"):
                    data = boot.read(name)
                elif name == "META-INF/MANIFEST.MF":
                    data = src.read(info)
                    marker = b"Spring-Boot-Version: 4.0.9\r\n"
                    check(data.count(marker) == 1, "Unexpected Boot manifest")
                    data = data.replace(marker, b"Spring-Boot-Version: 4.0.10\r\nOpsKit-Revision: 1\r\n")
                else:
                    data = src.read(info)
                dst.writestr(item, data)
    with zipfile.ZipFile(out) as jar:
        files = [i for i in jar.infolist() if i.filename.startswith(LIB) and i.filename.endswith(".jar")]
        index = re.findall(r'^- "([^"]+)"$', jar.read("BOOT-INF/classpath.idx").decode(), re.M)
        check(sorted(index) == sorted(i.filename for i in files), "Broken classpath index")
        check(all(i.compress_type == zipfile.ZIP_STORED for i in files), "Compressed nested JAR")
        check(jar.testzip() is None, "Server JAR CRC failure")
    return out.getvalue()


def rebuild(source, output, changes):
    loader = changes.pop("spring-boot-loader-4.0.9.jar")[1]
    patched = False
    with tarfile.open(source, "r|gz") as upstream, \
            gzip.GzipFile(filename="", fileobj=output, mode="wb", mtime=0, compresslevel=6) as gz, \
            tarfile.open(fileobj=gz, mode="w|") as archive:
        for member in upstream:
            if not member.isfile():
                archive.addfile(member)
                continue
            data = upstream.extractfile(member).read()
            if member.name == "nacos/target/nacos-server.jar":
                data = patch_server(data, changes, loader)
                patched = True
            elif member.name.startswith("nacos/plugins/") and Path(member.name).name in changes:
                filename, data = changes.pop(Path(member.name).name)
                member.name = "nacos/plugins/" + filename
                member.pax_headers.pop("path", None)
            member.size = len(data)
            archive.addfile(member, io.BytesIO(data))
        check(patched and not changes, f"Incomplete dependency replacement: {list(changes)}")
        notice = b"OpsKit revision 1. Modified dependencies and Spring Boot loader. Requires Java 21.\n"
        data = notice + LOCK.read_bytes()
        member = tarfile.TarInfo("nacos/OPSKIT-CHANGES.txt")
        member.size = len(data)
        archive.addfile(member, io.BytesIO(data))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("cache", type=Path)
    parser.add_argument("--offline", action="store_true")
    args = parser.parse_args()
    source = args.cache / SOURCE
    check(hashlib.sha256(source.read_bytes()).hexdigest() == SHA256, f"Incorrect SHA-256: {source}")
    deps = [line.split() for line in LOCK.read_text().splitlines() if line and not line.startswith("#")]
    with ThreadPoolExecutor(4) as pool:
        changes = dict(pool.map(lambda dep: fetch(args.cache, dep, args.offline), deps))
    check(len(deps) == len(changes), "Duplicate artifact in lockfile")
    dest = args.cache / "nacos-server-3.3.1-opskit.tar.gz"
    with tempfile.NamedTemporaryFile(dir=args.cache, delete=False) as tmp:
        try:
            rebuild(source, tmp, changes)
            tmp.close()
            os.replace(tmp.name, dest)
        finally:
            Path(tmp.name).unlink(missing_ok=True)
    print(hashlib.sha256(dest.read_bytes()).hexdigest(), dest.name)


if __name__ == "__main__":
    main()
