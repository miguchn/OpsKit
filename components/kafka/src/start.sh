#!/bin/bash
set +x
set -euo pipefail
cd -P -- "$(dirname "$0")"
source ./common.sh
source ./kafka.sh
if [[ $# == 1 && $1 == --cluster ]]; then
    cluster_action start.sh
    exec ./verify.sh
fi
[[ $# == 0 ]] || ops_error "用法 ./start.sh [--cluster]"
lock_instance
sha256sum --quiet -c instance/ready || ops_error "实例配置与初始化时不一致，已停止启动"
check_storage
if [[ -s instance/kafka.pid ]]; then
    read -r pid < instance/kafka.pid
    [[ $pid =~ ^[1-9][0-9]*$ && ! -d /proc/$pid ]] || ops_error "已有运行中的 PID 或 PID 文件异常"
fi
load_java
check_ports
log=$base/logs/startup.log
echo "正在启动节点 $index · $local_ip"
nohup "${runtime[@]}" KAFKA_HEAP_OPTS="-Xms256m -Xmx1g" \
    "$base/server/bin/kafka-server-start.sh" "$base/server.properties" \
    </dev/null >> "$log" 2>&1 9<&- &
pid=$!
printf '%s\n' "$pid" > instance/kafka.pid
for _ in {1..180}; do
    kill -0 "$pid" 2>/dev/null || break
    if node_up; then
        echo "通过 $local_ip · Kafka 进程、Broker 和 Controller 监听"
        exit 0
    fi
    sleep 1
done
if owned_process "$pid"; then kill -TERM "$pid"; fi
ops_error "$local_ip 启动失败，请检查 $log"
