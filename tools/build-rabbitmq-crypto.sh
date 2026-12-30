#!/bin/bash
# 在一次性 Debian 13 ARM64 构建机中运行。输入为已锁定的 OpenSSL 源码及补丁。
set -euo pipefail
export LC_ALL=C SOURCE_DATE_EPOCH=1798588800 TZ=UTC
lock=$(realpath "$(dirname "$0")/native.sha256")
cache=$(realpath "${1:?请指定源码缓存目录}")
out=$(realpath -m "${2:?请指定新的输出目录}")
mkdir -p "$out"
work=$(mktemp -d "$out/work.XXXXXXXX")
awk '/openssl-.*\.tar\.gz$|\.patch$/ {print}' "$lock" > "$work/crypto.sha256"
(cd "$cache" && sha256sum -c "$work/crypto.sha256")
tar -xzf "$cache/openssl-3.5.10.tar.gz" -C "$work"
src="$work/openssl-3.5.10"
cd "$src"
while read -r _ name; do
    if [[ $name == *.patch ]]; then patch -p1 -F 0 < "$cache/$name"; fi
done < "$work/crypto.sha256"
cp LICENSE.txt "$out/"
export CFLAGS="-O2 -fPIC -fstack-protector-strong -D_FORTIFY_SOURCE=2"
export LDFLAGS="-Wl,-z,relro,-z,now,-z,noexecstack"
for arch in aarch64 x86_64; do
    prefix="$arch-linux-gnu-"
    mkdir "$work/$arch" "$out/$arch"
    cd "$work/$arch"
    # Erlang crypto.so links ENGINE_* symbols, so retain those APIs.
    "$src/Configure" "linux-$arch" --cross-compile-prefix="$prefix" shared \
        no-tests no-legacy no-module no-autoload-config --prefix=/opt/opskit/openssl --libdir=lib
    make -j"${JOBS:-5}" build_generated
    # Keep atoi as a libc call in the two kernel-version parsers. Recent glibc
    # headers otherwise inline it as __isoc23_strtol, requiring glibc 2.38.
    make -j2 CFLAGS="$CFLAGS -fno-inline" engines/libcrypto-shlib-e_afalg.o \
        providers/implementations/rands/seeding/libdefault-lib-rand_unix.o
    make -j"${JOBS:-5}" libcrypto.so.3
    "${prefix}strip" --strip-unneeded -o "$out/$arch/libcrypto.so.3" libcrypto.so.3
    cd "$out/$arch"
    "${prefix}gcc" -v 2> compiler.txt
    sha256sum libcrypto.so.3 > crypto.sha256
    readelf -W -d libcrypto.so.3 | grep -E 'SONAME|NEEDED'
    readelf -W -V libcrypto.so.3 | grep -oE 'GLIBC_[0-9.]+' | sort -Vu > glibc.txt
    [[ $(tail -1 glibc.txt) == GLIBC_2.34 ]] || { echo 'Recheck glibc baseline' >&2; exit 1; }
    cat crypto.sha256 glibc.txt
done
