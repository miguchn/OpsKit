#!/bin/bash
set +x
set -euo pipefail
cd -P -- "$(dirname "$0")"
source ./nacos.sh
lock_service
if [[ ! -f service/opskit.pid ]]; then echo "无本实例 PID 文件。"; exit 0; fi
read -r pid < service/opskit.pid
[[ $pid =~ ^[1-9][0-9]*$ ]] || fail "PID 文件异常。"
if [[ -e /proc/$pid ]]; then
    our_process "$pid" || fail "PID $pid 与本实例不匹配，拒绝发出停止信号。"
    kill -TERM "$pid"
    for _ in {1..60}; do
        our_process "$pid" || break
        sleep 1
    done
    if our_process "$pid"; then fail "等待正常停机超时，请查日志。"; fi
fi
rm -- service/opskit.pid
echo "本实例已停止。"
