#!/bin/bash

redis_path=$(cd "$(dirname "$0")" && pwd)


for v in `find $redis_path/data -type f -name *.pid` ;do kill -9 `cat $v`; rm -rf $v;done;
# kill -9 `cat $redis_path/data/redis.pid`
# rm -rf $redis_path/data/redis.pid
