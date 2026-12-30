#!/bin/bash
set -euo pipefail
source "$(dirname -- "$0")/gateway.sh"
load_instance
lock_instance
stop_service() {
    local name=$1 signal=$2 pid
    if ! running "$name"; then return 0; fi
    pid=$service_pid
    kill -s "$signal" "$pid"
    for _ in {1..160}; do
        if [[ ! -e /proc/$pid/exe ]]; then return 0; fi
        sleep 0.25
    done
    fail "$name 尚未退出，请检查进程 ${pid}。未强制结束进程。"
}
if [[ $mode == ha ]]; then
    stop_service keepalived TERM
    if running vrrp || ops_local_ip "$vip"; then fail "VRRP 或 VIP 未释放，请检查网络状态"; fi
fi
stop_service nginx QUIT
echo "本机服务已停止。"
