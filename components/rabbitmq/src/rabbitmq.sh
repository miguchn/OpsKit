# shellcheck shell=bash
source ./preflight.sh
[[ $EUID != 0 && -O . && $PWD =~ ^/[a-zA-Z0-9_./-]+$ ]] ||
    ops_error "请用安装目录的普通账号运行，路径仅支持英文、数字、下划线、点和短横线"
base=$PWD/instance
lock_instance() {
    exec 9< .
    flock -n 9 || ops_error "另一个本机操作正在进行"
}

read_settings() {
    local file=$1 host
    [[ -f $file && ! -L $file && -O $file ]] || ops_error "缺少节点配置 $file"
    read -r index OPS_HOSTS OPS_AMQP_PORT OPS_MGMT_PORT < "$file"
    [[ $index =~ ^[123]$ && $OPS_HOSTS =~ ^[0-9.]+(,[0-9.]+,[0-9.]+)?$ ]] ||
        ops_error "节点配置异常"
    IFS=, read -ra hosts <<< "$OPS_HOSTS"
    for host in "${hosts[@]}"; do ops_ipv4 "$host" || ops_error "节点地址异常"; done
    validate_ports
    local_ip=${hosts[index-1]:-}
    ops_local_ip "$local_ip" || ops_error "节点地址与本机不符"
    nodename=rabbit@ops$index
}

validate_ports() {
    local p
    for p in "$OPS_AMQP_PORT" "$OPS_MGMT_PORT"; do
        [[ $p =~ ^[1-9][0-9]{3,4}$ ]] && (( p >= 1024 && p <= 65535 && p != 4369 && p != 25672 )) ||
            ops_error "端口须在 1024–65535 之间，避开 4369 和 25672"
    done
    [[ $OPS_AMQP_PORT != "$OPS_MGMT_PORT" ]] || ops_error "消息和管理端口重复"
}

load_instance() {
    [[ -d instance && ! -L instance && -O instance && -f instance/ready ]] ||
        ops_error "实例未初始化完成，请核查安装记录"
    read_settings instance/settings
    erlroot=$base/erlang
    [[ -x $erlroot/bin/erl && -s $erlroot/openssl/libcrypto.so.3 && -x $base/server/sbin/rabbitmq-server &&
       -s $base/home/.erlang.cookie && -s $base/conf/rabbitmq.conf ]] ||
        ops_error "实例文件不完整，禁止直接重新初始化"
    # No environment inherited from an existing system RabbitMQ/Erlang installation.
    runtime=(env -i HOME="$base/home" PATH="$erlroot/bin:$PATH" LANG=C.UTF-8
        ERL_ROOTDIR="$erlroot" LD_LIBRARY_PATH="$erlroot/openssl" ERL_CRASH_DUMP=/dev/null ERL_INETRC="$base/conf/inetrc"
        ERL_EPMD_ADDRESS="$local_ip" ERL_EPMD_PORT=4369
        RABBITMQ_NODENAME="$nodename" RABBITMQ_USE_LONGNAME=false
        RABBITMQ_CONFIG_FILE="$base/conf/rabbitmq.conf"
        RABBITMQ_ENABLED_PLUGINS_FILE="$base/conf/enabled_plugins"
        RABBITMQ_MNESIA_BASE="$base/data" RABBITMQ_LOG_BASE="$base/logs"
        RABBITMQ_PID_FILE="$base/beam.pid" RABBITMQ_DIST_PORT=25672
        RABBITMQ_SERVER_ADDITIONAL_ERL_ARGS="+S 4:4 +A 8 -start_epmd false"
        RABBITMQ_CTL_ERL_ARGS="+S 2:2 +A 2")
}

# Bind each PID to this installation, including its executable and private runtime root.
owned_process() {
    local pid=$1 name=$2 bin
    [[ $pid =~ ^[1-9][0-9]+$ && -O /proc/$pid && -r /proc/$pid/environ ]] || return 1
    for bin in "$erlroot"/erts-*/bin/"$name"; do
        [[ /proc/$pid/exe -ef $bin ]] && grep -Fzxq "ERL_ROOTDIR=$erlroot" "/proc/$pid/environ" && return 0
    done
    return 1
}

port_up() {
    [[ -n $(ss -H -ltn "sport = :$1") ]]
}

node_up() {
    local pid reply
    [[ -s instance/beam.pid && -s instance/epmd.pid ]] || return 1
    owned_process "$(cat instance/epmd.pid)" epmd && port_up 4369 || return 1
    read -r pid < instance/beam.pid || [[ -n $pid ]] || return 1
    owned_process "$pid" beam.smp && port_up "$OPS_AMQP_PORT" && port_up 25672 &&
        reply=$(curl -q -s --noproxy '*' --max-time 3 -o /dev/null -w '%{http_code}' \
            "http://127.0.0.1:$OPS_MGMT_PORT/api/overview") && [[ $reply == 401 ]]
}

stop_epmd() {
    local pid
    [[ -f instance/epmd.pid ]] || return 0
    pid=$(cat instance/epmd.pid)
    if owned_process "$pid" epmd; then
        "${runtime[@]}" "$erlroot/bin/epmd" -kill >/dev/null ||
            ops_error "EPMD 仍有节点注册，已保留进程"
        for _ in {1..100}; do
            port_up 4369 || break
            sleep .1
        done
        ! port_up 4369 || ops_error "EPMD 退出超时"
    fi
}

messages() {
    [[ $index == 1 && -f output/credentials && ! -L output/credentials ]] ||
        ops_error "请在部署机保留或安全更新 output/credentials 后执行消息验收"
    timeout -k 10 200 "${runtime[@]}" ERL_LIBS="$base/server/plugins" \
        OPS_HOSTS="$OPS_HOSTS" OPS_AMQP_PORT="$OPS_AMQP_PORT" OPS_MGMT_PORT="$OPS_MGMT_PORT" \
        escript probe.escript || ops_error "未通过消息验收，详情见 instance/logs"
}

# With Khepri a cold cluster may need a majority before the first node is ready.
# Start all members concurrently, but shut them down in reverse order.
cluster_action() {
    local action=$1 user host pid failed=0
    local -a jobs=()
    load_instance
    [[ $index == 1 && ${#hosts[@]} == 3 && -f instance/ssh.user ]] ||
        ops_error "仅三机集群的原部署机支持 --cluster"
    read -r user < instance/ssh.user
    [[ $user != root && $user =~ ^[a-zA-Z_][a-zA-Z0-9_-]*$ ]] || ops_error "SSH 账号异常"
    exec 7< instance/ssh.user
    flock -n 7 || ops_error "另一个集群操作正在进行"
    if [[ $action == stop ]]; then
        for host in "${hosts[2]}" "${hosts[1]}"; do
            ops_remote "$user" "$host" ./stop.sh || ops_error "$host 停机失败，已中止后续停机"
        done
        ./stop.sh
    else
        ./start.sh 7<&- &
        jobs+=("$!")
        for host in "${hosts[@]:1}"; do
            ops_remote "$user" "$host" ./start.sh &
            jobs+=("$!")
        done
        for pid in "${jobs[@]}"; do wait "$pid" || failed=1; done
        (( failed == 0 )) || ops_error "部分节点未启动成功，请分机核查"
        echo "三台均已启动。可执行 ./verify.sh --messages 验证集群及消息收发"
    fi
}
