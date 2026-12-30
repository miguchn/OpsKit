# shellcheck shell=bash
source ./preflight.sh
[[ $EUID != 0 && -O . && $PWD =~ ^/[a-zA-Z0-9_./-]+$ ]] ||
    ops_error "请使用安装目录所属的普通账号，路径仅支持英文、数字、点、短横线、下划线"
base=$PWD/instance

topology() {
    local host port
    [[ $OPS_HOSTS =~ ^[0-9.]+(,[0-9.]+,[0-9.]+)?$ ]] || ops_error "需要一个或三个 IPv4 地址"
    IFS=, read -ra hosts <<< "$OPS_HOSTS"
    count=${#hosts[@]}
    for host in "${hosts[@]}"; do
        ops_ipv4 "$host" && [[ $host != 127.* || ( $count == 1 && $host == 127.0.0.1 ) ]] ||
            ops_error "无效的节点 IP $host"
    done
    if (( count == 3 )); then
        [[ ${hosts[0]} != "${hosts[1]}" && ${hosts[0]} != "${hosts[2]}" && ${hosts[1]} != "${hosts[2]}" ]] ||
            ops_error "节点地址不能重复"
    fi
    for port in "$OPS_BROKER_PORT" "$OPS_CONTROLLER_PORT"; do
        [[ $port =~ ^[1-9][0-9]{3,4}$ ]] && (( port >= 1024 && port <= 65535 )) ||
            ops_error "端口须为 1024–65535 之间的整数"
    done
    [[ $OPS_BROKER_PORT != "$OPS_CONTROLLER_PORT" ]] || ops_error "Broker 和 Controller 端口不能重复"
    brokers="${OPS_HOSTS//,/:$OPS_BROKER_PORT,}:$OPS_BROKER_PORT"
    controllers="${OPS_HOSTS//,/:$OPS_CONTROLLER_PORT,}:$OPS_CONTROLLER_PORT"
}

settings_line() {
    printf '%s %s %s %s %s %s\n' "$1" "$OPS_HOSTS" "$OPS_BROKER_PORT" "$OPS_CONTROLLER_PORT" \
        "$cluster_id" "$directory_ids"
}

read_settings() {
    local file=$1
    [[ -O $file && -f $file && ! -L $file ]] || ops_error "节点配置丢失或异常"
    read -r index OPS_HOSTS OPS_BROKER_PORT OPS_CONTROLLER_PORT cluster_id directory_ids < "$file"
    topology
    [[ $index =~ ^[123]$ && $index -le $count && $cluster_id =~ ^[a-zA-Z0-9_-]{22}$ ]] ||
        ops_error "节点或集群 ID 异常"
    local_ip=${hosts[index-1]}
    if (( count == 3 )); then
        [[ $directory_ids =~ ^[a-zA-Z0-9_-]{22}(,[a-zA-Z0-9_-]{22}){2}$ ]] || ops_error "目录 ID 异常"
        IFS=, read -ra ids <<< "$directory_ids"
        [[ ${ids[0]} != "${ids[1]}" && ${ids[0]} != "${ids[2]}" && ${ids[1]} != "${ids[2]}" ]] ||
            ops_error "目录 ID 重复"
    fi
}

runtime_env() {
    runtime=(env -i PATH="$PATH" HOME="$HOME" JAVA_HOME="$JAVA_DIR" LANG=C.UTF-8 LOG_DIR="$base/logs")
}

load_instance() {
    [[ -O instance && -d instance && ! -L instance && -s instance/ready ]] ||
        ops_error "实例未初始化完成，请核查安装记录"
    grep -F '  instance/settings' instance/ready | sha256sum --quiet -c - ||
        ops_error "节点身份配置已变更，请核查 instance/settings"
    grep -Fxq "log.dirs=$base/data" instance/server.properties ||
        ops_error "实例路径与原数据目录不符，请在原安装路径操作"
    read_settings instance/settings
}

lock_instance() {
    exec 9< .
    flock -n 9 || ops_error "本机已有操作正在进行"
    load_instance
}

load_java() {
    ops_local_ip "$local_ip" || ops_error "$local_ip 不属于本机"
    [[ -O instance/java.home && -f instance/java.home && ! -L instance/java.home ]] &&
        IFS= read -r JAVA_HOME < instance/java.home && [[ $JAVA_HOME == /* ]] ||
        ops_error "请核查 instance/java.home"
    check_java
    runtime_env
}

check_storage() {
    local meta=instance/data/meta.properties expected=$directory_ids
    [[ -d instance/data && ! -L instance/data && -s $meta && ! -L $meta ]] &&
        grep -Fxq "cluster.id=$cluster_id" "$meta" && grep -Fxq "node.id=$index" "$meta" ||
        ops_error "KRaft 数据目录或集群身份不符，禁止重新格式化"
    if (( count == 3 )); then expected=${ids[index-1]}; fi
    [[ $expected =~ ^[a-zA-Z0-9_-]{22}$ && $(sed -n 's/^directory\.id=//p' "$meta") == "$expected" ]] ||
        ops_error "KRaft 目录 ID 不符，禁止重新格式化"
}

# 按完整参数核对实例，不能用进程名或端口号猜测要停止的 JVM。
owned_process() {
    local pid=$1
    [[ $pid =~ ^[1-9][0-9]*$ && -O /proc/$pid && -r /proc/$pid/cmdline ]] &&
        grep -Fzxq 'kafka.Kafka' "/proc/$pid/cmdline" &&
        grep -Fzxq "$base/server.properties" "/proc/$pid/cmdline"
}

node_up() {
    local pid port listeners
    [[ -s instance/kafka.pid ]] && read -r pid < instance/kafka.pid && owned_process "$pid" || return 1
    for port in "$OPS_BROKER_PORT" "$OPS_CONTROLLER_PORT"; do
        listeners=$(ss -H -ltnp "sport = :$port") || return 1
        [[ $listeners == *"pid=$pid,"* ]] || return 1
    done
}

# KRaft 冷启动需要先凑齐多数派。整组停机也并发发出 TERM，避免最后一个节点单独等候仲裁。
cluster_action() {
    local script=$1 i job failed=0 user digest
    local -a jobs
    load_instance
    [[ $index == 1 && $count == 3 && -O instance/ssh.user && ! -L instance/ssh.user ]] ||
        ops_error "请在三机集群的原部署机使用 --cluster"
    exec 7< instance/ssh.user
    flock -n 7 || ops_error "集群操作正在进行"
    read -r user < instance/ssh.user
    [[ $user != root && $user =~ ^[a-zA-Z_][a-zA-Z0-9_-]*$ ]] || ops_error "SSH 账号异常"
    "./$script" 7<&- &
    jobs=("$!")
    for i in 1 2; do
        # 同地址、同路径可能已换成别的实例，远端先核对本集群及目标节点身份。
        digest=$(settings_line "$((i+1))" | sha256sum)
        _ops_ssh "$user" "${hosts[i]}" "cd '$PWD' &&
            echo '${digest%% *}  instance/settings' | sha256sum --quiet -c - && exec ./$script" </dev/null &
        jobs+=("$!")
    done
    for job in "${jobs[@]}"; do wait "$job" || failed=1; done
    (( failed == 0 )) || ops_error "集群 $script 未全部成功，请核查每台的 instance/logs/"
}
