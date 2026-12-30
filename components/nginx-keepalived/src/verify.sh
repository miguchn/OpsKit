#!/bin/bash
set -euo pipefail
source "$(dirname -- "$0")/gateway.sh"
load_instance
[[ $# == 0 || ( $# == 1 && $1 == --pair && $mode == ha ) ]] || fail "用法：./verify.sh [--pair]"
running nginx && ./health.sh "$port" || fail "本机 Nginx 进程或 HTTP 探针异常"
echo "Nginx :$port 本机探针返回 HTTP 200 和 ok"
if [[ $mode == ha ]]; then
    running keepalived && running vrrp || fail "Keepalived 进程异常"
    ops_local_ip "$node" || fail "$node 不在本机"
    ./health.sh "$port" "$vip" || fail "VIP $vip:$port 未就绪或不可达"
    owns=0
    if ops_local_ip "$vip"; then owns=1; fi
    echo "节点 ${node}，VIP $vip:$port 可用，持有标识=$owns"
    if [[ ${1:-} == --pair ]]; then
        remote=$(ops_remote root "$peer" ./verify.sh)
        printf '%s\n' "$remote"
        grep -Fxq "节点 ${peer}，VIP $vip:$port 可用，持有标识=$((1-owns))" <<< "$remote" ||
            fail "VIP 归属异常，可能双主或无主，请检查协议 112、网段和 VRID"
        echo "双机均通过检查，只有一个节点持有 VIP。"
    fi
fi
