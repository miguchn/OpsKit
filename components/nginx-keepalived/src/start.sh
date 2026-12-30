#!/bin/bash
set -euo pipefail
source "$(dirname -- "$0")/gateway.sh"
load_instance
lock_instance
if [[ $mode == ha ]]; then
    caps=$(awk '/^CapEff:/ { print $2 }' /proc/self/status)
    [[ $caps =~ ^[0-9A-Fa-f]+$ ]] && (( (16#$caps & 0x3000) == 0x3000 )) ||
        fail "VRRP 需要 CAP_NET_ADMIN 和 CAP_NET_RAW"
    ops_local_ip "$node" || fail "本机已无绑定地址 $node"
    if ! running keepalived && { running vrrp || ops_local_ip "$vip"; }; then
        fail "VRRP 进程或 VIP 已存在，请先核查"
    fi
fi
test_config
if ! running nginx; then
    "${NGINX[@]}" 9>&-
fi
for _ in {1..20}; do
    if running nginx && ./health.sh "$port"; then break; fi
    sleep 0.25
done
running nginx && ./health.sh "$port" || fail "Nginx 未就绪，请查看 instance/logs/error.log"
if [[ $mode == ha ]]; then
    if ! running keepalived; then
        "${KA[@]}" 9>&-
    fi
    for _ in {1..20}; do
        if running keepalived && running vrrp; then break; fi
        sleep 0.25
    done
    running keepalived && running vrrp || fail "Keepalived 未启动，请查看系统日志"
    echo "Keepalived 已启动，等待 VIP 选举。"
fi
echo "本机 Nginx 已启动，HTTP 探针正常。"
