#!/bin/bash
# 仅在隔离测试网络用普通账号执行，需 unzip、curl、openssl。
set -euo pipefail
umask 077
[[ $EUID != 0 && $# == 1 && $1 == /* && -f $1 ]]
work=$(mktemp -d)
base=$work/nginx-keepalived
cleanup() {
    if [[ -f $base/instance/run/nginx.pid ]]; then "$base/stop.sh" || return 1; fi
    rm -rf -- "$work"
}
trap cleanup EXIT
unzip -q "$1" -d "$work"
cd "$base"
cp templates/proxy.conf "$work/save"
echo '# altered' >> templates/proxy.conf
if ./setup.sh </dev/null > "$work/check" 2>&1; then exit 1; fi
grep -q '校验失败' "$work/check"
cp "$work/save" templates/proxy.conf
printf '1\n18080\n\ny\n' | ./setup.sh
[[ $(curl -qfsS --noproxy '*' http://127.0.0.1:18080/) == 'nginx ready' ]]
if ./setup.sh </dev/null; then exit 1; fi
./stop.sh
# 给单机测试页添加一次性回环 TLS 监听，实际完成 TLS 握手及证书校验。
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=localhost \
    -addext 'subjectAltName=IP:127.0.0.1' -keyout instance/conf/test.key \
    -out instance/conf/test.pem 2>/dev/null
sed -i '/listen 0.0.0.0:/a\        listen 127.0.0.1:18443 ssl;\n        ssl_certificate test.pem;\n        ssl_certificate_key test.key;' instance/conf/nginx.conf
./start.sh
./verify.sh
[[ $(curl -qfsS --noproxy '*' --tlsv1.3 --cacert instance/conf/test.pem https://127.0.0.1:18443/) == 'nginx ready' ]]
./stop.sh
echo 'PASS integrity, HTTP, restart, TLS 1.3, stop'
