#!/bin/bash
set +x
set -euo pipefail
cd -P -- "$(dirname "$0")"
source ./nacos.sh
lock_service
[[ -f service/.prepared ]] || fail "请先完成 setup.sh。"
if [[ -e service/opskit.pid ]]; then
    read -r pid < service/opskit.pid
    [[ $pid =~ ^[1-9][0-9]*$ ]] || fail "PID 文件异常。"
    [[ ! -e /proc/$pid ]] || fail "PID $pid 仍存在，拒绝重复启动。"
fi
source ./java.sh
[[ -f service/java.home && ! -L service/java.home && -O service/java.home ]] &&
    IFS= read -r JAVA_HOME <service/java.home && [[ $JAVA_HOME == /* ]] ||
    fail "请检查本实例 service/java.home 中的 Java 安装目录。"
check_java no
read_ports service/conf/application.properties
check_available
if [[ -s service/conf/cluster.conf ]]; then
    opts=(-Xms1g -Xmx2g -Dnacos.standalone=false)
else
    opts=(-Xms512m -Xmx512m -Dnacos.standalone=true)
fi

# 按上游启动参数直接启动 JVM，保存本次启动的精确 PID，避免通过扫描 Java 进程停机。
cd "$NACOS_DIR"
mkdir -p logs
nohup env -i PATH=/usr/bin:/bin HOME="$HOME" LANG=C.UTF-8 JAVA_HOME="$JAVA_DIR" \
    "$JAVA_DIR/bin/java" "${opts[@]}" -Dfile.encoding=UTF-8 \
    --add-opens=java.base/java.lang=ALL-UNNAMED \
    --add-opens=java.base/java.lang.reflect=ALL-UNNAMED \
    --add-opens=java.base/java.util=ALL-UNNAMED \
    -Dnacos.deployment.type=merged "-Dnacos.home=$NACOS_DIR" \
    "-Dloader.path=$NACOS_DIR/plugins,$NACOS_DIR/plugins/health,$NACOS_DIR/plugins/cmdb,$NACOS_DIR/plugins/selector" \
    -jar "$NACOS_DIR/target/nacos-server.jar" \
    "--spring.config.additional-location=file:$NACOS_DIR/conf/" \
    "--logging.config=$NACOS_DIR/conf/nacos-logback.xml" \
    --server.max-http-request-header-size=524288 nacos.nacos \
    9>&- </dev/null >>logs/startup.log 2>&1 &
pid=$!
printf '%s\n' "$pid" > opskit.pid
for _ in {1..50}; do
    if our_process "$pid"; then
        echo "Nacos 正在启动，PID $pid。可运行 ./verify.sh 检查。"
        exit 0
    fi
    sleep 0.1
done
fail "JVM 未能启动，请查 service/logs/startup.log。"
