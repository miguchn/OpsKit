#!/bin/bash
set +x
set -euo pipefail
cd -P -- "$(dirname "$0")"
java_search_path=$PATH
source ./common.sh
ops_verify
source ./kafka.sh
exec 8< setup.sh
flock -n 8 || ops_error "安装正在进行"
for item in instance output nodes; do
    [[ ! -e $item && ! -L $item ]] || ops_error "$item 已存在，拒绝重复初始化。已有实例请使用 ./start.sh"
done

# 先检查所有机器。即使第二台失败，仍报告第三台的结果。
preflight() {
    local host failed=0 parent=${PWD%/*}
    echo "预检 ${hosts[0]} ..."
    ( check_host "${hosts[0]}" "$PWD" local "${hosts[@]}" ) || failed=1
    if (( count == 3 )); then
        command -v ssh >/dev/null || ops_error "三机需要 OpenSSH 客户端"
        for host in "${hosts[@]:1}"; do
            if ops_local_ip "$host"; then ops_error "$host 也属于本机，请指定独立节点"; fi
            echo "预检 $host ..."
            if ! {
                printf 'set -euo pipefail\njava_search_path=$PATH\n'
                cat common.sh preflight.sh
                printf 'OPS_BROKER_PORT=%s OPS_CONTROLLER_PORT=%s check_host %s %s transfer %s\n' \
                    "$OPS_BROKER_PORT" "$OPS_CONTROLLER_PORT" "$host" "${parent:-/}" "${hosts[*]}"
            } | _ops_ssh "$ssh_user" "$host" "test ! -e '$PWD' && test ! -L '$PWD' && bash -s"; then
                echo "$host 预检未通过，请检查 SSH、远端目录和非交互式 Java 环境。" >&2
                failed=1
            fi
        done
    fi
    (( failed == 0 )) || ops_error "预检未通过，尚未分发或初始化"
}

unpack() {
    mkdir -m 700 instance
    mkdir instance/{server,logs,data}
    printf '%s\n' "$JAVA_DIR" > instance/java.home
    runtime_env
    tar -xzf payload/kafka_2.13-4.4.0-opskit.tgz --strip-components=1 --no-same-owner -C instance/server
    [[ -x instance/server/bin/kafka-storage.sh && -x instance/server/bin/kafka-server-start.sh ]] ||
        ops_error "Kafka 载荷异常"
}

storage() {
    timeout -k 5 90 "${runtime[@]}" "$base/server/bin/kafka-storage.sh" "$@"
}

# 每个存储目录仅在新建时调用一次 format。不要在重启时自动恢复丢失的元数据。
format_new() {
    local min_isr=1 initial= i
    local -a flags=(--standalone)
    if (( count == 3 )); then
        min_isr=2
        for i in 0 1 2; do
            initial+="${initial:+,}$((i+1))@${hosts[i]}:$OPS_CONTROLLER_PORT:${ids[i]}"
        done
        flags=(--initial-controllers "$initial")
    fi
    cat > instance/server.properties <<CONFIG
process.roles=broker,controller
node.id=$index
controller.quorum.bootstrap.servers=$controllers
listeners=PLAINTEXT://$local_ip:$OPS_BROKER_PORT,CONTROLLER://$local_ip:$OPS_CONTROLLER_PORT
advertised.listeners=PLAINTEXT://$local_ip:$OPS_BROKER_PORT,CONTROLLER://$local_ip:$OPS_CONTROLLER_PORT
inter.broker.listener.name=PLAINTEXT
controller.listener.names=CONTROLLER
listener.security.protocol.map=CONTROLLER:PLAINTEXT,PLAINTEXT:PLAINTEXT
log.dirs=$base/data
num.partitions=$count
default.replication.factor=$count
min.insync.replicas=$min_isr
offsets.topic.replication.factor=$count
transaction.state.log.replication.factor=$count
transaction.state.log.min.isr=$min_isr
share.coordinator.state.topic.replication.factor=$count
share.coordinator.state.topic.min.isr=$min_isr
max.decompressed.message.bytes=8388608
auto.create.topics.enable=false
CONFIG
    storage format --cluster-id "$cluster_id" "${flags[@]}" --config "$base/server.properties"
    if (( count == 1 )); then
        # --standalone 的目录 ID 由 Kafka 在 format 时生成，后续启动也要核对它。
        directory_ids=$(sed -n 's/^directory\.id=//p' instance/data/meta.properties)
        [[ $directory_ids =~ ^[a-zA-Z0-9_-]{22}$ ]] || ops_error "无法读取单机目录 ID"
        settings_line 1 > instance/settings
    fi
    check_storage
    sha256sum instance/settings instance/server.properties > instance/ready
    echo "节点 $index · $local_ip · KRaft 存储初始化成功"
}

if [[ $# == 1 && $1 == --prepare ]]; then
    [[ -O input && -d input && ! -L input ]] || ops_error "缺少分发配置"
    read_settings input/settings
    [[ $count == 3 && $index != 1 ]] || ops_error "远端节点配置异常"
    check_host "$local_ip" "$PWD" local
    unpack
    mv input/settings instance/
    rmdir input
    format_new
    exit 0
fi

[[ ! -e input && ! -L input ]] || ops_error "请在全新解压的目录执行 ./setup.sh"
OPS_BROKER_PORT=${OPS_BROKER_PORT:-9092}
OPS_CONTROLLER_PORT=${OPS_CONTROLLER_PORT:-9093}
ssh_user=
usage='用法 ./setup.sh 或 ./setup.sh --single [本机IPv4] 或 ./setup.sh --cluster 本机IP,节点2IP,节点3IP [SSH账号]'
case ${1:-} in
    --single) (( $# <= 2 )) || ops_error "$usage"; mode=1; OPS_HOSTS=${2:-127.0.0.1} ;;
    --cluster) (( $# == 2 || $# == 3 )) || ops_error "$usage"; mode=2; OPS_HOSTS=$2; ssh_user=${3:-} ;;
    '')
        (( $# == 0 )) || ops_error "$usage"
        echo 'Kafka 4.4.0 · KRaft · 1 单机 / 2 三机集群'
        read -rp '请选择 [1]：' mode
        mode=${mode:-1}
        case $mode in
            1) read -rp '本机 IPv4 [127.0.0.1]：' OPS_HOSTS; OPS_HOSTS=${OPS_HOSTS:-127.0.0.1} ;;
            2) read -rp '三个内网 IPv4，英文逗号分隔，本机排第一：' OPS_HOSTS
               read -rp "远端 SSH 账号 [$(id -un)]：" ssh_user ;;
            *) ops_error "请选择 1 或 2" ;;
        esac ;;
    *) ops_error "$usage" ;;
esac
topology
[[ $mode:$count == 1:1 || $mode:$count == 2:3 ]] || ops_error "$usage"
if (( count == 3 )); then
    ssh_user=${ssh_user:-$(id -un)}
    [[ $ssh_user != root && $ssh_user =~ ^[a-zA-Z_][a-zA-Z0-9_-]*$ ]] || ops_error "请使用普通 SSH 账号"
fi
echo "目标 $OPS_HOSTS · 目录 $PWD · Broker $OPS_BROKER_PORT · Controller $OPS_CONTROLLER_PORT"
echo "仅限已隔离的可信网络，PLAINTEXT 未启用认证和加密。不会修改防火墙。"
if (( $# == 0 )); then
    read -rp '确认新装并启动 [y/N]？' consent
    [[ $consent == [Yy] ]] || ops_error "已取消"
fi
preflight
check_java
chmod 700 .
unpack
cluster_id=$(storage random-uuid)
directory_ids=-
if (( count == 3 )); then
    for i in 0 1 2; do ids[i]=$(storage random-uuid); done
    directory_ids=$(IFS=,; echo "${ids[*]}")
fi
settings_line 1 > instance/settings
read_settings instance/settings
format_new
if (( count == 3 )); then
    mkdir nodes
    for i in 1 2; do
        mkdir "nodes/${hosts[i]}"
        settings_line "$((i+1))" > "nodes/${hosts[i]}/settings"
    done
    ops_distribute "$ssh_user" "${hosts[@]:1}"
    printf '%s\n' "$ssh_user" > instance/ssh.user
fi

# 在首次启动前写好连接信息。验收失败后可直接启停和复验，避免重装或覆盖人工调整。
mkdir output
printf 'bootstrap.servers=%s\nsecurity.protocol=PLAINTEXT\n' "$brokers" > output/client.properties

on_failure() {
    local rc=$?
    trap - EXIT
    set +e
    echo "验收未完成，尝试正常停止本次启动的节点。请保留目录并核查各端 instance/logs/。" >&2
    if (( count == 3 )); then ./stop.sh --cluster; else ./stop.sh; fi
    exit "$rc"
}
trap on_failure EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
if (( count == 3 )); then ./start.sh --cluster 8<&-; else ./start.sh 8<&-; fi
./verify.sh --messages
trap - EXIT
echo "部署和消息验收成功 · $brokers · 连接配置 output/client.properties"
echo '本机启停 ./start.sh 和 ./stop.sh · 验收 ./verify.sh --messages'
if (( count == 3 )); then echo '部署机整组启停 ./start.sh --cluster 和 ./stop.sh --cluster'; fi
