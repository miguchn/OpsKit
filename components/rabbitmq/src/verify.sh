#!/bin/bash
set +x
set -euo pipefail
cd -P -- "$(dirname "$0")"
source ./common.sh
source ./rabbitmq.sh
lock_instance
load_instance
node_up || ops_error "本机进程、端口或管理鉴权未就绪"
echo "通过 $nodename · 进程及监听正常，管理接口拒绝匿名访问"
case ${1:-} in
    --messages) messages ;;
    '') ;;
    *) ops_error "用法 ./verify.sh [--messages]" ;;
esac
