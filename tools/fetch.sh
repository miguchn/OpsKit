#!/bin/bash
# 在可联网构建机运行。缓存中若同名文件校验失败，直接报错并保留现场。
set -euo pipefail
cd -P -- "$(dirname "$0")"
: "${1:?请指定绝对缓存路径}"
[[ $1 == /* ]] || exit 2
mkdir -p "$1"
cache=$1
stage=$(mktemp -d "$cache/.fetch.XXXXXXXX")
trap 'rm -rf -- "$stage"' EXIT
fetch() {
    local sha=$1 filename=$2 url=$3 path
    path=$cache/$filename
    if [[ ! -e $path ]]; then
        curl -fsSL --retry 3 --proto '=https' --proto-redir '=https' "$url" -o "$stage/$filename"
        (cd "$stage" && printf '%s  %s\n' "$sha" "$filename" | shasum -a 256 -c -)
        mv "$stage/$filename" "$path"
    else
        (cd "$cache" && printf '%s  %s\n' "$sha" "$filename" | shasum -a 256 -c -)
    fi
}
while read -r sha name; do
    case "$name" in
        nginx-*) origin=https://nginx.org/download ;;
        keepalived-*) origin=https://www.keepalived.org/software ;;
        openssl-*) origin=https://github.com/openssl/openssl/releases/download/openssl-3.5.10 ;;
        pcre2-*) origin=https://github.com/PCRE2Project/pcre2/releases/download/pcre2-10.50 ;;
        *.patch) origin=https://github.com/openssl/openssl/commit ;;
        *) exit 1 ;;
    esac
    fetch "$sha" "$name" "$origin/$name"
done < native.sha256
fetch e6fb1012f4ccc5822837fbdf3b9ccf295b9a947f092744b8f45158cb40c7762b nacos-server-3.3.1.tar.gz \
    https://github.com/alibaba/nacos/releases/download/3.3.1/nacos-server-3.3.1.tar.gz
origin=https://github.com/adoptium/temurin21-binaries/releases/download/jdk-21.0.13.1%2B2
for arch in x64 aarch64; do
    case $arch in
        x64) sha=18f44fab9065217f3ba61d0eef8a7b5f3c3713aa7293001b0d4ac10ede3850f0 ;;
        aarch64) sha=52bc58323d9266538a6361a3cf8365fc1186dd9510d7f33f623681c4aabb7e72 ;;
    esac
    name=OpenJDK21U-jre_${arch}_linux_hotspot_21.0.13.1_2.tar.gz
    fetch "$sha" "$name" "$origin/$name"
done
