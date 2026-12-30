#!/bin/bash
# 普通用户运行。使用最小归档和模拟网卡，不联网、不启动 Java，也不修改真实部署。
set -euo pipefail
(( EUID != 0 )) || { echo "请用普通用户运行。" >&2; exit 1; }
cd -P -- "$(dirname "$0")/../../.."
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
pkg="$work/pkg"
mkdir -p "$pkg/payload" "$work"/fixture/nacos/{target,conf}
cp components/nacos/src/* tools/common.sh "$pkg/"
cd -P "$work"
export FIXTURES="$PWD/fixture"
cat > fixture/java <<'JAVA'
#!/bin/bash
[[ $* == '-XshowSettings:properties -version' ]] || exit 2
dir=${0%/bin/java}
major=21 bits=64 arch=$(uname -m)
case ${dir##*/} in
    old) major=17 ;;
    newer) major=25 ;;
    other) arch=ppc64le ;;
    bits32) bits=32 ;;
    broken) exit 1 ;;
esac
printf '    java.home = %s\n    java.version = %s.0.1\n    java.specification.version = %s\n    os.arch = %s\n    sun.arch.data.model = %s\n' \
    "$dir" "$major" "$major" "$arch" "$bits" >&2
JAVA
cat > fixture/keytool <<'KEYTOOL'
#!/bin/bash
[[ $1 == -help ]] && exit 0
[[ $* != *-cacerts* && $* == *'-storepass:env OPSKIT_STORE_PASS'* && ${#OPSKIT_STORE_PASS} == 48 ]] || exit 1
[[ $3 == -keystore && $4 == service/conf/mysql-ca.jks ]] || exit 1
echo 'simulated JKS' > "$4"
KEYTOOL
for name in local node2 node3 old newer other bits32 broken nokey; do
    mkdir -p "fixture/$name/bin"
    install -m755 fixture/java "fixture/$name/bin/java"
    if [[ $name != nokey ]]; then install -m755 fixture/keytool "fixture/$name/bin/keytool"; fi
done
export JAVA_HOME="$FIXTURES/local"
export PATH="$FIXTURES/old/bin:$PATH"
echo mock > fixture/nacos/target/nacos-server.jar
echo mock > fixture/nacos/conf/nacos-logback.xml
printf '%s\n' 'nacos.server.main.port=8848' 'nacos.core.auth.enabled=false' 'keep.other.flag=true' \
    > fixture/nacos/conf/application.properties
tar -czf pkg/payload/nacos-server-3.3.1.tar.gz -C fixture nacos

cat >> pkg/common.sh <<'STUB'
ip() { echo "1: eth0 inet ${NODE:-10.0.0.1}/24"; }
ss() { if [[ ${BUSY:-} == 1 ]]; then echo busy; fi; }
flock() { return 1; }
if [[ $(uname -s) != Linux || ${BASH_VERSINFO[0]} -lt 4 ]]; then
    ops_verify() { OPS_ARCH=aarch64; }
fi
# 运行实际通过 SSH 传入的脚本，绝不连接测试地址。
_ops_ssh() {
    [[ $3 == 'bash -s' ]] || return 2
    echo "$2" >> java-checks
    case $2 in
        10.0.0.2) JAVA_HOME="$FIXTURES/${NODE2_JAVA:-node2}" bash -s ;;
        10.0.0.3) JAVA_HOME= PATH="$FIXTURES/node3/bin:$PATH" bash -s ;;
        *) return 2 ;;
    esac
}
ops_distribute() {
    local host dest
    shift
    for host in "$@"; do
        dest="../${PWD##*/}-$host"
        cp -R ../pkg "$dest"
        cp -R "nodes/$host" "$dest/input"
        NODE="$host" JAVA_HOME="$FIXTURES/node${host##*.}" "$dest/setup.sh" --prepare
    done
}
ops_remote() { return 0; }
STUB
# 在启动边界主动退出，验证前置步骤成功且服务未运行。
printf '#!/bin/bash\necho PREPARED\nexit 17\n' > pkg/start.sh
(cd pkg && sha256sum *.sh defaults.properties payload/* > SHA256SUMS)
assert_exit() {
    local name=$1 expected=$2 message=$3 inputs=$4 code=0
    if [[ ! -d $name ]]; then cp -R pkg "$name"; fi
    printf '%s' "$inputs" | "$name/setup.sh" > run.log 2>&1 || code=$?
    if [[ $code != "$expected" ]] || ! grep -qF "$message" run.log; then
        cat run.log >&2
        echo "失败 $name，实际退出码 $code" >&2
        exit 1
    fi
}

single=$'1\n\n\ny\n'
cluster=$'2\n18848\n18080\ny\n10.0.0.1,10.0.0.2,10.0.0.3\ndeploy\nmysql.example.test\n\n\ntest\nP!a#ss=1\\2\n'
assert_exit conflict 1 '冲突' $'1\n8848\n9849\n'
BUSY=1 assert_exit busy 1 '已被占用' "$single"
assert_exit duplicate 1 'IPv4 无效或重复' "${cluster/10.0.0.2/10.0.0.3}"
assert_exit isolated 1 '已取消' $'1\n\n\nn\n'
JAVA_HOME="$FIXTURES/missing" assert_exit missing 1 '找不到可执行的 Java' "$single"
JAVA_HOME="$FIXTURES/old" assert_exit old 1 '17.0.1' "$single"
JAVA_HOME="$FIXTURES/other" assert_exit other 1 '匹配的 64 位' "$single"
JAVA_HOME="$FIXTURES/bits32" assert_exit bits32 1 '匹配的 64 位' "$single"
JAVA_HOME="$FIXTURES/broken" assert_exit broken 1 '无法运行' "$single"
JAVA_HOME="$FIXTURES/newer" assert_exit newer 17 '另行核验' "$single"
JAVA_HOME= PATH="$FIXTURES/local/bin:$PATH" assert_exit bypath 17 PREPARED "$single"
[[ $(cat bypath/service/java.home) == "$FIXTURES/local" ]]
NODE2_JAVA=old assert_exit remote_bad 1 '10.0.0.2 预检失败' "$cluster"
[[ $(cat remote_bad/java-checks) == $'10.0.0.2\n10.0.0.3' ]]
[[ ! -e remote_bad/input && ! -e remote_bad/service && ! -e remote_bad/nodes && ! -e remote_bad-10.0.0.2 ]]
cp -R pkg ca
echo test-ca > ca/mysql-ca.pem
NODE2_JAVA=nokey assert_exit ca 1 'keytool' "$cluster"
[[ ! -e ca/input && ! -e ca/service ]]
assert_exit ca 17 PREPARED "$cluster"$'y\n'
for target in ca ca-10.0.0.2 ca-10.0.0.3; do
    [[ -s "$target/service/conf/mysql-ca.jks" ]]
    grep -Fq 'trustCertificateKeyStoreUrl=file:' "$target/service/conf/application.properties"
    grep -Fq 'fallbackToSystemTrustStore=false' "$target/service/conf/application.properties"
done
assert_exit single 17 PREPARED "$single"
assert_exit single 1 '拒绝重复部署' "$single"
[[ ! -e single/service/conf/cluster.conf && ! -e single/jre ]]
[[ $(cat single/service/java.home) == "$FIXTURES/local" ]]
assert_exit cluster 17 PREPARED "$cluster"
cfg=service/conf/application.properties
token='nacos.plugin.auth.nacos.token.secret.key='
key=$(grep -F "$token" "cluster/$cfg")
[[ $key != "$(grep -F "$token" "single/$cfg")" && ${#key} -eq ${#token}+64 ]]
for target in cluster cluster-10.0.0.2 cluster-10.0.0.3; do
    f="$target/$cfg"
    [[ ! -e "$target/service/conf/mysql-ca.jks" && ! -e "$target/jre" ]]
    ! grep -Fq 'trustCertificateKeyStore' "$f" || exit 1
    if [[ $target != cluster ]]; then
        [[ $(cat "$target/service/java.home") == "$FIXTURES/node${target##*.}" ]]
    fi
    grep -Fxq "$key" "$f"
    grep -Fxq 'keep.other.flag=true' "$f"
    grep -Fxq 'nacos.core.auth.enabled=true' "$f"
    grep -Fxq 'nacos.server.main.port=18848' "$f"
    [[ $(grep -c '^nacos.server.main.port=' "$f") == 1 ]]
    grep -Fq 'sslMode=VERIFY_IDENTITY' "$f"
    grep -Fxq 'nacos.plugin.datasource.db.password=P!a#ss=1\\2' "$f"
    ip=${target#cluster-}
    grep -Fxq "nacos.inetutils.ip-address=${ip/cluster/10.0.0.1}" "$f"
    cmp cluster/service/conf/cluster.conf "$target/service/conf/cluster.conf"
    [[ ! -e "$target/input/instance.properties" ]]
done
echo 'Nacos 系统 Java、逐台预检、安装拦截、单机与三机配置、MySQL 信任库测试通过。'
