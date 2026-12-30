#!/bin/bash
set -e
redis_path=$(cd "$(dirname "$0")" && pwd)
local_ip=server_ip
count=0
while IFS=: read -r host port role; do
  [[ "$host" == "$local_ip" ]] || continue
  "$redis_path/bin/redis-server" "$redis_path/data/$port/redis.conf" </dev/null
  ((count+=1))
done < "$redis_path/cluster_info"
(( count > 0 )) || { echo "清单中没有本机节点 $local_ip" >&2; exit 1; }
