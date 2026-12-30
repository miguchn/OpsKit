#!/bin/bash
set +x
set -euo pipefail
cd -P -- "$(dirname "$0")"
source ./common.sh
source ./rabbitmq.sh
if [[ $# == 1 && $1 == --cluster ]]; then
    cluster_action start
    exit 0
fi
[[ $# == 0 ]] || ops_error "用法 ./start.sh [--cluster]"
lock_instance
load_instance
if [[ -f instance/beam.pid ]] && owned_process "$(cat instance/beam.pid)" beam.smp; then
    ops_error "本实例正在运行，请使用 ./verify.sh"
fi
# Reclaim only this instance's orphaned EPMD after an earlier broker exit.
stop_epmd
check_ports
log=$base/logs/startup.log
echo "启动 $nodename ($local_ip)"
# Keep EPMD within the same runtime, with a known PID. Never take over a system EPMD.
nohup "${runtime[@]}" "$erlroot/bin/epmd" -address "$local_ip" -port 4369 \
    >> "$log" 2>&1 </dev/null 9<&- &
epmd=$!
echo "$epmd" > instance/epmd.pid
for _ in {1..100}; do
    kill -0 "$epmd" 2>/dev/null || break
    port_up 4369 && break
    sleep .1
done
owned_process "$epmd" epmd && port_up 4369 || ops_error "EPMD 启动失败，检查 $log"
nohup "${runtime[@]}" RUNNING_UNDER_SYSTEMD=true "$base/server/sbin/rabbitmq-server" \
    >> "$log" 2>&1 </dev/null 9<&- &
broker=$!
for _ in {1..240}; do
    kill -0 "$broker" 2>/dev/null || break
    if node_up; then
        echo "通过 $nodename · 实例进程、AMQP 监听、管理端鉴权保护"
        exit 0
    fi
    sleep 1
done
if owned_process "$broker" beam.smp; then
    kill -TERM "$broker"
    for _ in {1..60}; do kill -0 "$broker" 2>/dev/null || break; sleep 1; done
fi
stop_epmd
ops_error "节点未就绪，请检查 $log 及 instance/logs 下的服务日志"
