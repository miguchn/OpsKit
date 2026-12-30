#!/bin/bash
# 普通用户运行。使用最小归档和模拟网卡，不联网、不启动 Java，也不修改真实部署。
set -euo pipefail
(( EUID != 0 )) || { echo "请用普通用户运行。" >&2; exit 1; }
cd -P -- "$(dirname "$0")/../../.."
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
pkg="$work/pkg"
mkdir -p "$pkg/payload" "$work"/fixture/{jre/bin,nacos/{target,conf}}
cp components/nacos/src/* tools/common.sh "$pkg/"
cd "$work"
cat > fixture/jre/bin/java <<'JAVA'
#!/bin/bash
echo 'openjdk version "21.0.13.1"'
JAVA
chmod +x fixture/jre/bin/java
echo mock > fixture/nacos/target/nacos-server.jar
echo mock > fixture/nacos/conf/nacos-logback.xml
printf '%s\n' 'nacos.server.main.port=8848' 'nacos.core.auth.enabled=false' 'keep.other.flag=true' \
    > fixture/nacos/conf/application.properties
tar -czf pkg/payload/nacos-server-3.3.1.tar.gz -C fixture nacos
for arch in x86_64 aarch64; do tar -czf "pkg/payload/jre-$arch.tar.gz" -C fixture jre; done

cat >> pkg/common.sh <<'STUB'
ip() { echo "1: eth0 inet ${NODE:-10.0.0.1}/24"; }
ss() { if [[ ${BUSY:-} == 1 ]]; then echo busy; fi; }
flock() { return 1; }
if [[ $(uname -s) != Linux || ${BASH_VERSINFO[0]} -lt 4 ]]; then
    ops_verify() { OPS_ARCH=aarch64; }
fi
ops_distribute() {
    local host
    shift
    for host in "$@"; do
        cp -R ../pkg "../$host"
        cp -R "nodes/$host" "../$host/input"
        NODE="$host" "../$host/setup.sh" --prepare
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
assert_exit single 17 PREPARED "$single"
assert_exit single 1 '拒绝重复部署' "$single"
[[ ! -e single/service/conf/cluster.conf ]]
assert_exit cluster 17 PREPARED "$cluster"
cfg=service/conf/application.properties
token='nacos.plugin.auth.nacos.token.secret.key='
key=$(grep -F "$token" "cluster/$cfg")
[[ $key != "$(grep -F "$token" "single/$cfg")" && ${#key} -eq ${#token}+64 ]]
for target in cluster 10.0.0.2 10.0.0.3; do
    f="$target/$cfg"
    grep -Fxq "$key" "$f"
    grep -Fxq 'keep.other.flag=true' "$f"
    grep -Fxq 'nacos.core.auth.enabled=true' "$f"
    grep -Fxq 'nacos.server.main.port=18848' "$f"
    [[ $(grep -c '^nacos.server.main.port=' "$f") == 1 ]]
    grep -Fq 'sslMode=VERIFY_IDENTITY' "$f"
    grep -Fxq 'nacos.plugin.datasource.db.password=P!a#ss=1\\2' "$f"
    grep -Fxq "nacos.inetutils.ip-address=${target/cluster/10.0.0.1}" "$f"
    cmp cluster/service/conf/cluster.conf "$target/service/conf/cluster.conf"
    [[ ! -e "$target/input/instance.properties" ]]
done
echo 'Nacos 安装拦截、单机配置和三机配置测试通过。'
