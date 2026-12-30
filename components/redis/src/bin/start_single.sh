#!/bin/bash

redis_path=$(cd "$(dirname "$0")" && pwd)
redis_port=$(netstat -nutlp|awk '{print $4}'|awk -F ":" '{print $2}'|grep ^$(grep '^port ' $redis_path/config/redis.conf |awk '{print $2}'))

if [[ -z $redis_port ]];then
	$redis_path/bin/redis-server $redis_path/config/redis.conf
else
	echo "端口已被使用！"
fi
