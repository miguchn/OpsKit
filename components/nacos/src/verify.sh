#!/bin/bash
set +x
set -euo pipefail
cd -P -- "$(dirname "$0")"
source ./nacos.sh
read_ports service/conf/application.properties
wait_for_server
end=$((SECONDS+60))
until ready "http://127.0.0.1:$console_port/v3/console/health/readiness"; do
    (( SECONDS < end )) || fail "控制台未就绪，请查 service/logs/startup.log。"
    sleep 2
done
status=$(curl -q --noproxy '*' -s --max-time 5 -o /dev/null -w '%{http_code}' "$api/admin/core/namespace/list")
[[ $status == 403 || $status == 401 ]] || fail "未登录访问管理 API 未被拒绝，返回 $status。"
echo "本机 Nacos $main_port 和控制台 $console_port 已就绪，匿名管理请求已被拒绝。"
