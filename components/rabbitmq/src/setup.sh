#!/bin/bash
set +x
set -euo pipefail
cd -P -- "$(dirname "$0")"
source ./common.sh
ops_verify
source ./rabbitmq.sh
exec 8< setup.sh
flock -n 8 || ops_error "安装正在进行"
for item in instance output nodes; do
    [[ ! -e $item && ! -L $item ]] || ops_error "$item 已存在，拒绝重复初始化。已有实例请使用 ./start.sh"
done

prepare() {
    local i addr secret
    [[ -d input && -O input && ! -L input && -f input/cookie && ! -L input/cookie ]] ||
        ops_error "缺少可信节点配置"
    read_settings input/settings
    if [[ $remote == yes ]]; then
        (( index > 1 && ${#hosts[@]} == 3 )) || ops_error "远端成员配置异常"
        check_host "$local_ip" .
    fi
    secret=$(cat input/cookie)
    [[ $secret =~ ^[a-f0-9]{48}$ ]] || ops_error "集群 Cookie 格式不正确"
    mkdir -m 700 instance
    mkdir instance/{erlang,server,conf,home,logs,data}
    mv input/settings instance/settings
    mv input/cookie instance/home/.erlang.cookie
    chmod 400 instance/home/.erlang.cookie
    rmdir input
    tar -xzf "payload/erlang-$OPS_ARCH.tar.gz" --no-same-owner -C instance/erlang
    mkdir instance/erlang/openssl
    cp "payload/$OPS_ARCH/libcrypto.so.3" instance/erlang/openssl/
    tar -xJf payload/rabbitmq-server-generic-unix-4.4.2.tar.xz --no-same-owner \
        --strip-components=1 -C instance/server
    [[ -x instance/server/sbin/rabbitmq-server ]] || ops_error "服务端载荷异常"
    timeout 45 env -i PATH="$base/erlang/bin:$PATH" HOME="$base/home" ERL_ROOTDIR="$base/erlang" \
        LD_LIBRARY_PATH="$base/erlang/openssl" ERL_CRASH_DUMP=/dev/null erl +S 2:2 -noshell -eval \
        '<<"27">> = list_to_binary(erlang:system_info(otp_release)), _ = crypto:strong_rand_bytes(8),
         {ok, Maps} = file:read_file("/proc/self/maps"),
         true = binary:match(Maps, list_to_binary(os:getenv("LD_LIBRARY_PATH") ++ "/libcrypto.so.3")) =/= nomatch, halt().' ||
        ops_error "内置 Erlang 或 crypto 无法运行，请检查系统库及目录执行权限"
    echo '[rabbitmq_management].' > instance/conf/enabled_plugins
    {
        echo '{lookup, [file, native]}.'
        for i in "${!hosts[@]}"; do
            addr=${hosts[i]}
            printf '{host, {%s}, ["ops%d"]}.\n' "${addr//./,}" "$((i+1))"
        done
    } > instance/conf/inetrc
    {
        echo "listeners.tcp.1 = $local_ip:$OPS_AMQP_PORT"
        echo 'management.tcp.ip = 127.0.0.1'
        echo "management.tcp.port = $OPS_MGMT_PORT"
        echo "distribution.listener.interface = $local_ip"
        echo 'log.console = true'
        echo 'log.console.level = info'
        echo 'log.file = false'
        if (( ${#hosts[@]} == 3 )); then
            echo 'default_queue_type = quorum'
            # Only the seed starts alone. Later fresh nodes discover already running peers.
            if (( index > 1 )); then
                echo 'cluster_formation.peer_discovery_backend = classic_config'
                for ((i=1; i<=index; i++)); do
                    echo "cluster_formation.classic_config.nodes.$i = rabbit@ops$i"
                done
            fi
        fi
    } > instance/conf/rabbitmq.conf
    echo "$local_ip · $OPS_ARCH · 内置 Erlang/OTP 27.3.4.21 与实例专用 libcrypto 加载通过"
    if (( index != 1 )); then touch instance/ready; fi
}

write_input() {
    mkdir -m 700 "$1"
    printf '%s %s %s %s\n' "$2" "$OPS_HOSTS" "$OPS_AMQP_PORT" "$OPS_MGMT_PORT" > "$1/settings"
    printf '%s\n' "$cookie" > "$1/cookie"
}

bootstrap() {
    local admin app ah ph generated
    # Generate both independent secrets and RabbitMQ salted password hashes privately.
    generated=$(timeout 45 env -i PATH="$base/erlang/bin:$PATH" HOME="$base/home" \
        ERL_ROOTDIR="$base/erlang" LD_LIBRARY_PATH="$base/erlang/openssl" ERL_CRASH_DUMP=/dev/null \
        erl +S 2:2 -noshell -eval '
        Pair = fun() ->
            P = binary:encode_hex(crypto:strong_rand_bytes(24)),
            S = crypto:strong_rand_bytes(4),
            H = crypto:hash(sha256, <<S/binary,P/binary>>),
            [P, " ", base64:encode(<<S/binary,H/binary>>)]
        end,
        io:put_chars([Pair(), " ", Pair(), "\n"]), halt().') || ops_error "创建初始凭据失败"
    read -r admin ah app ph <<< "$generated"
    [[ $admin =~ ^[A-F0-9]{48}$ && $app =~ ^[A-F0-9]{48}$ && $admin != "$app" &&
       $ah =~ ^[a-zA-Z0-9+/]{48}$ && $ph =~ ^[a-zA-Z0-9+/]{48}$ ]] || ops_error "初始化数据异常"
    mkdir -m 700 output
    cat > output/credentials <<CREDS
ADMIN_USER=opsadmin
ADMIN_PASSWORD=$admin
APP_USER=opsapp
APP_PASSWORD=$app
VHOST=opskit
CREDS
    cat > instance/conf/bootstrap.json <<DEFS
{"users":[
 {"name":"opsadmin","password_hash":"$ah","hashing_algorithm":"rabbit_password_hashing_sha256","tags":["administrator"]},
 {"name":"opsapp","password_hash":"$ph","hashing_algorithm":"rabbit_password_hashing_sha256","tags":[]}],
 "vhosts":[{"name":"opskit"}],
 "permissions":[
 {"user":"opsadmin","vhost":"opskit","configure":".*","read":".*","write":".*"},
 {"user":"opsapp","vhost":"opskit","configure":".*","read":".*","write":".*"}]}
DEFS
    # Import only on the first boot of the seed, never overwrite a later password change.
    printf 'definitions.import_backend = local_filesystem\ndefinitions.local.path = %s/conf/bootstrap.json\n' \
        "$base" >> instance/conf/rabbitmq.conf
    touch instance/ready
}

preflight() {
    local host
    check_host "${hosts[0]}" .
    for host in "${remotes[@]}"; do
        if ops_local_ip "$host"; then ops_error "$host 也属于本机，请指定独立节点"; fi
        echo "预检 $host ..."
        { printf 'set -euo pipefail\n'; cat common.sh preflight.sh; } |
            _ops_ssh "$ssh_user" "$host" "test ! -e '$PWD' && test ! -L '$PWD' &&
                bash -c 'source /dev/stdin; OPS_AMQP_PORT=$OPS_AMQP_PORT; OPS_MGMT_PORT=$OPS_MGMT_PORT; check_host $host ${PWD%/*}'" ||
            ops_error "$host 预检失败，请检查 SSH、端口及新建路径。尚未分发"
    done
}

remote=no
if [[ $# == 1 && $1 == --prepare ]]; then
    remote=yes
    chmod 700 .
    prepare
    exit 0
fi
[[ $# == 0 && ! -e input && ! -L input ]] || ops_error "请在新解压的目录执行 ./setup.sh"
OPS_AMQP_PORT=${OPS_AMQP_PORT:-5672}
OPS_MGMT_PORT=${OPS_MGMT_PORT:-15672}
validate_ports
remotes=()
echo 'RabbitMQ 4.4.2 · 内置 Erlang · 1 单机 / 2 三机集群'
read -rp '请选择 [1]：' mode
case ${mode:-1} in
    1)
        read -rp 'AMQP 监听的本机 IPv4 [127.0.0.1]：' addr
        hosts=("${addr:-127.0.0.1}")
        ;;
    2)
        read -rp '三个内网 IPv4，英文逗号分隔，本机排第一：' addresses
        [[ $addresses =~ ^[0-9.]+,[0-9.]+,[0-9.]+$ ]] || ops_error "请输入三个 IPv4 地址"
        IFS=, read -ra hosts <<< "$addresses"
        for host in "${hosts[@]}"; do
            ops_ipv4 "$host" && [[ $host != 127.* ]] || ops_error "无效的节点 IP"
        done
        [[ ${hosts[0]} != "${hosts[1]}" && ${hosts[0]} != "${hosts[2]}" && ${hosts[1]} != "${hosts[2]}" ]] ||
            ops_error "节点不能重复"
        remotes=("${hosts[@]:1}")
        read -rp "远端 SSH 账号 [$(id -un)]：" ssh_user
        ssh_user=${ssh_user:-$(id -un)}
        [[ $ssh_user != root && $ssh_user =~ ^[a-zA-Z_][a-zA-Z0-9_-]*$ ]] || ops_error "请使用普通账号"
        ;;
    *) ops_error "请选择 1 或 2" ;;
esac
OPS_HOSTS=$(IFS=,; echo "${hosts[*]}")
echo "目标 $OPS_HOSTS · 安装目录 $PWD · AMQP $OPS_AMQP_PORT · 管理仅本机 $OPS_MGMT_PORT"
echo "请确认已隔离网络，AMQP 为明文，4369/25672 仅限集群内部。不会修改防火墙。"
read -rp '确认新装并启动 [y/N]？' consent
[[ $consent == [Yy] ]] || ops_error "已取消"
preflight
chmod 700 .
cookie=$(od -An -N24 -v -tx1 /dev/urandom | tr -d '[:space:]')
write_input input 1
prepare
if (( ${#remotes[@]} )); then
    mkdir nodes
    for i in 1 2; do write_input "nodes/${hosts[i]}" "$((i+1))"; done
    ops_distribute "$ssh_user" "${remotes[@]}"
    for host in "${remotes[@]}"; do
        unlink "nodes/$host/cookie"
        unlink "nodes/$host/settings"
        rmdir "nodes/$host"
    done
    rmdir nodes
fi
unset cookie
bootstrap
started=()
on_failure() {
    local rc=$? n
    trap - EXIT
    set +e
    echo '安装未完成，尝试正常停止本次启动的节点。请保留目录并核查各端日志。' >&2
    for ((n=${#started[@]}-1;n>=0;n--)); do
        ops_remote "$ssh_user" "${started[n]}" ./stop.sh
    done
    ./stop.sh
    exit "$rc"
}
trap on_failure EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
./start.sh 8<&-
sed -i '/^definitions\./d' instance/conf/rabbitmq.conf
unlink instance/conf/bootstrap.json
for host in "${remotes[@]}"; do
    started+=("$host")
    ops_remote "$ssh_user" "$host" ./start.sh
done
./verify.sh --messages
addresses="${OPS_HOSTS//,/:$OPS_AMQP_PORT,}:$OPS_AMQP_PORT"
app_password=$(sed -n 's/^APP_PASSWORD=//p' output/credentials)
cat > output/application.yml <<YAML
spring:
  rabbitmq:
    addresses: "$addresses"
    virtual-host: "opskit"
    username: "opsapp"
    password: "$app_password"
YAML
if (( ${#remotes[@]} )); then echo "$ssh_user" > instance/ssh.user; fi
trap - EXIT
echo "部署和消息验收成功 · $addresses"
echo "管理控制台 http://127.0.0.1:$OPS_MGMT_PORT · 私密凭据 output/credentials · Spring Boot 配置 output/application.yml"
echo '本机启停 ./start.sh 和 ./stop.sh · 完整验收 ./verify.sh --messages'
if (( ${#remotes[@]} )); then echo '部署机整组启停 ./start.sh --cluster 和 ./stop.sh --cluster'; fi
