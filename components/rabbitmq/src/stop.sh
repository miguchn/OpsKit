#!/bin/bash
set +x
set -euo pipefail
cd -P -- "$(dirname "$0")"
source ./common.sh
source ./rabbitmq.sh
if [[ $# == 1 && $1 == --cluster ]]; then
    cluster_action stop
    exit 0
fi
[[ $# == 0 ]] || ops_error "用法 ./stop.sh [--cluster]"
lock_instance
load_instance
if [[ -s instance/beam.pid ]]; then
    pid=$(cat instance/beam.pid)
    if [[ $pid =~ ^[1-9][0-9]+$ && -d /proc/$pid ]]; then
        owned_process "$pid" beam.smp || ops_error "进程不属于本实例，拒绝停止"
        kill -TERM "$pid"
        for _ in {1..120}; do
            owned_process "$pid" beam.smp || break
            sleep 1
        done
        ! owned_process "$pid" beam.smp || ops_error "正常停机超时，未强制终止"
    fi
fi
stop_epmd
! port_up "$OPS_AMQP_PORT" && ! port_up "$OPS_MGMT_PORT" && ! port_up 25672 ||
    ops_error "仍有端口占用，请核实进程和 PID 文件"
echo "$nodename 已停止"
