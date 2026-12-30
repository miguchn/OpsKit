#!/bin/bash
# 同一探针供 Keepalived 和安装验收使用。绕过用户 curl 配置及环境代理，严格匹配状态码和响应体。
set -eu
export PATH=/usr/bin:/bin
response=$(curl -q -fs --noproxy '*' --max-time 1 -w '%{http_code}' \
    "http://${2:-127.0.0.1}:$1/__opskit_health")
[[ $response == ok200 ]]
