#!/bin/bash
set +x
set -e
umask 077
unset REDISCLI_AUTH
cd "$(dirname "$0")"
redis_path=$PWD
redis_data=$PWD/data
system_path=$(dirname "$PWD")
source bin/method.sh
die() { echo "$*" >&2; exit 1; }

# 新装入口，已有数据（包括隐藏文件）一律保留。
[[ ! -L data && -d data && -r data && -x data ]] || die "请检查 data 目录"
first=$(find data -mindepth 1 -print -quit)
[[ -z "$first" ]] || die "data 非空，拒绝重复安装。启动已有实例请用 ./start.sh"

source /etc/os-release
case "$(uname -m):$ID" in
  x86_64:centos|x86_64:ubuntu) package=version/x86_64/centos ;;
  aarch64:kylin|aarch64:kylinlinux) package=version/6.2.21/aarch64 ;;
  *) die "不支持的平台 $(uname -m) $ID" ;;
esac
server=$("$package/redis-server" --version)
client=$("$package/redis-cli" --version)
[[ "$server" == *" v=6.2.21 "* && "$client" == "redis-cli 6.2.21" ]] ||
  die "Redis 服务端和客户端必须都是 6.2.21"
install -m 755 "$package"/redis-{server,cli} bin/
system_ip=$(ip -o -4 addr show scope global | awk 'NR==1 {split($4,x,"/"); print x[1]}')

redis_cli() {
  if [[ -n "$redis_password" ]]; then
    REDISCLI_AUTH="$redis_password" bin/redis-cli "$@"
  else
    bin/redis-cli "$@"
  fi
}

echo "1. Redis 单节点部署"
echo "2. Redis 6 个节点 1 台服务器集群部署"
echo "3. Redis 6 个节点 3 台服务器集群部署"
read -rp "请选择部署的模式：" option
case "$option" in
  1) read -rp "请输入 Redis 端口（默认6379）：" ports
     ports=${ports:-6379}; expected=1 ;;
  2) read -rp "请确认服务器 IP 是否为 $system_ip (Y/y)：" answer
     if [[ "$answer" != [Yy] ]]; then
       read -rp "请输入服务器 IP：" system_ip
     fi
     check_ipaddr "$system_ip"
     redis_ip_list=("$system_ip")
     read -rp "请输入六个端口（默认6379,6380,6381,6382,6383,6384）：" ports
     ports=${ports:-6379,6380,6381,6382,6383,6384}; expected=6 ;;
  3) read -rp "请输入三台服务器 IP，逗号隔开（本机 $system_ip）：" hosts
     IFS=, read -ra redis_ip_list <<< "$hosts"
     [[ ${#redis_ip_list[@]} == 3 && ",$hosts," == *",$system_ip,"* && -n "$system_ip" ]] ||
       die "请输入包含本机地址的三个 IP"
     seen=,
     for host in "${redis_ip_list[@]}"; do
       check_ipaddr "$host"
       [[ "$seen" != *",$host,"* ]] || die "IP 重复"
       seen+="$host,"
     done
     read -rp "请输入每台服务器的两个端口（默认6380,6381）：" ports
     ports=${ports:-6380,6381}; expected=2 ;;
  *) die "请选择 1、2 或 3" ;;
esac
IFS=, read -ra redis_port_list <<< "$ports"
[[ ${#redis_port_list[@]} == "$expected" && "$ports" != *, ]] || die "端口数量错误"
seen=,
for port in "${redis_port_list[@]}"; do
  [[ $port =~ ^[1-9][0-9]{0,4}$ && "$seen" != *",$port,"* ]] || die "端口无效或重复"
  (( port <= 65535 && (option == 1 || port <= 55535) )) || die "端口超出范围"
  seen+="$port,"
done
IFS= read -rs -p "请输入 Redis 密码（默认不设置）：" redis_password
echo
# 用 Bash 内建 printf 写入，密码不进入 sed 或 redis-cli 参数。
write_config() {
  local template=$1 target=$2 dir=$3 port=$4 escaped
  sed -e "s?redis_dir?$dir?g" -e "s?redis_port?$port?g" "$template" > "$target"
  chmod 600 "$target"
  if [[ -n "$redis_password" ]]; then
    escaped=${redis_password//\\/\\\\}
    escaped=${escaped//\"/\\\"}
    printf '\nrequirepass "%s"\n' "$escaped" >> "$target"
    if [[ "$option" != 1 ]]; then
      printf 'masterauth "%s"\n' "$escaped" >> "$target"
    fi
  fi
}
if [[ "$option" == 1 ]]; then
  mkdir data/.initialized
  write_config bin/redis.conf config/redis.conf "$redis_data" "$ports"
  install -m 755 bin/start_single.sh start.sh
  exit 0
fi

: > cluster_info
for port in "${redis_port_list[@]}"; do
  mkdir "data/$port"
  write_config bin/redis_cluster.conf "data/$port/redis.conf" "$redis_data/$port" "$port"
  for host in "${redis_ip_list[@]}"; do
    role=
    if [[ "$option" == 3 ]]; then
      role=:slave
      if [[ "$port" == "${redis_port_list[0]}" ]]; then role=:master; fi
    fi
    echo "$host:$port$role" >> cluster_info
  done
done
make_start() {
  sed "s/server_ip/$1/g" bin/start_cluster.sh > "$2/start.sh"
  chmod 755 "$2/start.sh"
}
make_start "$system_ip" .
if [[ "$option" == 2 ]]; then
  read -rp "是否现在创建 Redis 集群 (Y/y)：" create_cluster
  if [[ "$create_cluster" == [Yy] ]]; then
    ./start.sh
    sleep 5
    mapfile -t nodes < cluster_info
    redis_cli --cluster create "${nodes[@]}" --cluster-replicas 1
  fi
else
  for host in "${redis_ip_list[@]}"; do
    dest="code/$host/redis"
    mkdir -p "code/$host"
    mkdir "$dest" || die "已有分发目录 $dest，请检查后再部署"
    cp -r bin data stop.sh cluster_info "$dest/"
    make_start "$host" "$dest"
  done

  read -rp "是否进行 SSH 授权并分发文件 (Y/y)：" pull_cluster
  if [[ "$pull_cluster" != [Yy] ]]; then
    echo "将 code 下各 IP 对应的 redis 目录复制到远端 $system_path，勿覆盖已有目录。各机执行 ./start.sh。"
    exit 0
  fi
  [[ $(basename "$PWD") == redis ]] || die "自动分发要求目录名为 redis"
  if [[ ! -f ~/.ssh/id_rsa ]]; then
    mkdir -p ~/.ssh
    ssh-keygen -q -t rsa -N '' -f ~/.ssh/id_rsa
  fi
  read -rp "请输入服务器用户：" user
  for host in "${redis_ip_list[@]}"; do
    [[ "$host" != "$system_ip" ]] || continue
    remote="$user@$host"
    ssh-copy-id -i ~/.ssh/id_rsa.pub "$remote"
    # 原子创建新目录，防止 scp 合并覆盖远端已有安装。
    printf -v quoted_path '%q' "$redis_path"
    ssh "$remote" "mkdir -m 700 -- $quoted_path" || die "$host 无法新建部署目录，停止分发"
    scp -rq "code/$host/redis" "$remote:$system_path/"
  done
  read -rp "是否现在创建 Redis 集群 (Y/y)：" create_cluster
  if [[ "$create_cluster" == [Yy] ]]; then
    for host in "${redis_ip_list[@]}"; do
      if [[ "$host" == "$system_ip" ]]; then
        ./start.sh
      else
        ssh "$user@$host" "$quoted_path/start.sh"
      fi
      sleep 1
    done
    masters=()
    for host in "${redis_ip_list[@]}"; do masters+=("$host:${redis_port_list[0]}"); done
    redis_cli --cluster create "${masters[@]}" --cluster-replicas 0
    for n in 0 1 2; do
      sleep 1
      id=$(redis_cli -h "${redis_ip_list[n]}" -p "${redis_port_list[0]}" cluster myid)
      [[ $id =~ ^[0-9a-f]{40}$ ]] || die "无法取得主节点 ID"
      replica="${redis_ip_list[(n+1)%3]}:${redis_port_list[1]}"
      redis_cli --cluster add-node "$replica" "${masters[n]}" --cluster-slave --cluster-master-id "$id"
    done
  fi
fi
if [[ "$create_cluster" == [Yy] ]]; then
  for attempt in {1..30}; do
    ready=0
    while IFS=: read -r host port role; do
      info=$(redis_cli -h "$host" -p "$port" cluster info </dev/null) || continue
      if [[ "$info" == *"cluster_state:ok"* && "$info" == *"cluster_slots_ok:16384"* && "$info" == *"cluster_known_nodes:6"* && "$info" == *"cluster_size:3"* ]]; then
        ((ready+=1))
      fi
    done < cluster_info
    if (( ready == 6 )); then
      echo "集群已就绪，6 个节点正常，16384 个槽位全部可用。"
      exit 0
    fi
    sleep 1
  done
  die "集群尚未全部就绪，请检查节点状态，勿重复安装"
fi
