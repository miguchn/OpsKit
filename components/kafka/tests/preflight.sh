#!/bin/bash
# 无网络和 Java 依赖。用模拟的 JVM 属性验证预检分支，实际部署见 tests/kafka-lab.sh。
set -euo pipefail
cd -P -- "$(dirname "$0")/../src"
source ../../../tools/common.sh
source ./kafka.sh
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
expect_failure() {
    local message=$1
    shift
    if ( "$@" ) > "$tmp/log" 2>&1 || ! grep -Fq "$message" "$tmp/log"; then
        cat "$tmp/log" >&2
        echo "未按预期拦截 $message" >&2
        exit 1
    fi
}

# Only for this test, allow use on macOS without GNU timeout.
timeout() { shift 3; "$@"; }
uname() { echo "$machine_test"; }
fake_java() {
    mkdir -p "$1/bin"
    cat > "$1/bin/java" <<JVM
#!/bin/bash
[[ \$1 == -XshowSettings:properties && \$2 == -version ]] || exit 1
echo "  java.home = $1
  java.specification.version = $2
  java.version = $2.0.1
  os.arch = $3
  sun.arch.data.model = $4" >&2
JVM
    chmod 700 "$1/bin/java"
}
machine_test=x86_64
java_search_path=$tmp/path/bin
fake_java "$tmp/path" 17 amd64 64
unset JAVA_HOME
check_java
[[ $JAVA_DIR == "$tmp/path" ]]
JAVA_HOME="$tmp/home dir"
fake_java "$JAVA_HOME" 21 x86_64 64
check_java
[[ $JAVA_DIR == "$JAVA_HOME" ]]
machine_test=aarch64
expect_failure '匹配的 64 位 Java' check_java
fake_java "$JAVA_HOME" 25 aarch64 64
check_java
fake_java "$JAVA_HOME" 21 arm64 32
expect_failure '32 位' check_java
fake_java "$JAVA_HOME" 11 aarch64 64
expect_failure '需要 Java 17+' check_java
echo 'exit 2' > "$JAVA_HOME/bin/java"
expect_failure '无法运行 Java' check_java
JAVA_HOME=$tmp/missing
expect_failure '找不到可执行的 Java' check_java
unset JAVA_HOME
java_search_path=$tmp/missing
expect_failure '找不到可执行的 Java' check_java

OPS_HOSTS=192.0.2.1,192.0.2.2,192.0.2.3
OPS_BROKER_PORT=9092 OPS_CONTROLLER_PORT=9093
topology
[[ $brokers == 192.0.2.1:9092,192.0.2.2:9092,192.0.2.3:9092 &&
   $controllers == 192.0.2.1:9093,192.0.2.2:9093,192.0.2.3:9093 ]]
OPS_HOSTS=192.0.2.1,192.0.2.2,192.0.2.1
expect_failure '不能重复' topology
OPS_HOSTS=192.0.2.1,127.0.0.1,192.0.2.3
expect_failure '无效的节点' topology
OPS_HOSTS=127.0.0.1
OPS_CONTROLLER_PORT=9092
expect_failure '端口不能重复' topology
OPS_CONTROLLER_PORT=65536
expect_failure '端口须为' topology
echo 'PASS Java 优先级、17/21/25、版本过低、位数、架构、缺失或不可执行、地址和端口'

df() { echo "test 2000000 0 $free_test 20% /"; }
free_test=$((1184*1024-1))
expect_failure '1184 MiB' check_space node . local
free_test=$((1184*1024))
check_space node . local
expect_failure '1344 MiB' check_space node . transfer
free_test=$((1344*1024))
check_space node . transfer
echo 'PASS 分发前预留离线包、展开及数据空间，分发后无需重复计算离线包'
