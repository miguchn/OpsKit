#!/bin/bash
set +x
set -euo pipefail
cd -P -- "$(dirname "$0")"
source ./common.sh
source ./kafka.sh
if [[ $# == 1 && $1 == --cluster ]]; then
    cluster_action stop.sh
    exit 0
fi
[[ $# == 0 ]] || ops_error "用法 ./stop.sh [--cluster]"
lock_instance
if [[ -s instance/kafka.pid ]]; then
    read -r pid < instance/kafka.pid
    [[ $pid =~ ^[1-9][0-9]*$ ]] || ops_error "PID 文件异常"
    if [[ -d /proc/$pid ]]; then
        owned_process "$pid" || ops_error "PID 不属于本实例，拒绝停止"
        kill -TERM "$pid"
        for _ in {1..150}; do
            owned_process "$pid" || break
            sleep 1
        done
        ! owned_process "$pid" || ops_error "正常停机超时，未强制终止"
    fi
    unlink instance/kafka.pid
fi
check_ports
echo "节点 $index · $local_ip 已停止"
