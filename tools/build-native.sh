#!/bin/sh
# 在独立 Alpine 3.25 构建根中运行。/cache 为只读源，/out 为产物。
set -eu
cd "$(dirname "$0")"
lock=$PWD/native.sha256
(cd /cache && sha256sum -c "$lock")
arch=$(uname -m)
case "$arch" in aarch64|x86_64) ;; *) exit 2 ;; esac
export SOURCE_DATE_EPOCH=1798588800 TZ=UTC LC_ALL=C
export CFLAGS="-O2 -fstack-protector-strong -D_FORTIFY_SOURCE=2 -fPIE"
export LDFLAGS="-static-pie -Wl,-z,relro,-z,now,-z,noexecstack"
export PKG_CONFIG_PATH=/opt/tls/lib/pkgconfig
jobs=${JOBS:-4}
mkdir -p /build /out
cd /build
if [ ! -e openssl-3.5.10/patched ]; then
    tar xzf /cache/openssl-3.5.10.tar.gz
    (
        cd openssl-3.5.10
        for p in $(awk '/\.patch$/ {print $2}' "$lock"); do patch -p1 -F 0 < "/cache/$p"; done
        touch patched
    )
fi
if [ ! -f /opt/tls/lib/libssl.a ]; then
    (
        cd openssl-3.5.10
        ./Configure "linux-$arch" no-shared no-tests no-legacy no-module no-dso no-engine \
            no-autoload-config --prefix=/opt/tls --libdir=lib
        make -j"$jobs" build_libs
        make install_dev
    )
fi
if [ ! -e /out/nginx ]; then
    tar xzf /cache/pcre2-10.50.tar.gz
    tar xzf /cache/nginx-1.30.9.tar.gz
    (
        cd nginx-1.30.9
        ./configure --prefix=/opt/nginx --with-http_ssl_module --with-http_v2_module \
            --with-stream --with-stream_ssl_module --with-stream_ssl_preread_module \
            --with-http_stub_status_module --with-pcre=../pcre2-10.50 \
            --with-cc-opt="$CFLAGS -I/opt/tls/include" --with-ld-opt="$LDFLAGS -L/opt/tls/lib"
        make -j"$jobs"
        strip -o /out/nginx objs/nginx
    )
fi
tar xzf /cache/keepalived-2.4.3.tar.gz
(
    cd keepalived-2.4.3
    CPPFLAGS="-I/opt/tls/include" LDFLAGS="$LDFLAGS -L/opt/tls/lib" \
        ./configure --prefix=/opt/keepalived --disable-lvs \
        --disable-vrrp-auth --disable-iptables \
        --disable-nftables --disable-systemd
    make -j"$jobs"
    strip -o /out/keepalived keepalived/keepalived
)
cd /out
for exe in nginx keepalived; do
    file "$exe"
    if readelf -l "$exe" | grep -q INTERP || readelf -d "$exe" | grep -q NEEDED; then
        echo "$exe unexpectedly requires a dynamic loader or shared library" >&2
        exit 1
    fi
done
./nginx -V
./keepalived -v
apk --no-network --repositories-file /dev/null info -v | sort > packages.txt
sha256sum nginx keepalived > native.sha256
