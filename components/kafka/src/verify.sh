#!/bin/bash
set +x
set -euo pipefail
cd -P -- "$(dirname "$0")"
source ./common.sh
source ./kafka.sh
action=check
if (( $# )); then
    [[ $# == 1 && $1 == --messages ]] || ops_error "用法 ./verify.sh [--messages]"
    action=messages
fi
lock_instance
check_storage
node_up || ops_error "请检查本机 Kafka 进程及两处监听"
load_java
timeout -k 10 190 "${runtime[@]}" "$JAVA_DIR/bin/java" -Xmx192m -Dfile.encoding=UTF-8 \
    "-Dlog4j2.configurationFile=$base/server/config/tools-log4j2.yaml" \
    -cp "$PWD/probe:$base/server/libs/*" KafkaProbe "$cluster_id" "$brokers" "$action" ||
    ops_error "Kafka 验收失败，请检查各端 instance/logs/ 和节点间网络"
