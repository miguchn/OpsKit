#!/bin/bash
set -euo pipefail
source "$(dirname -- "$0")/gateway.sh"

# 按本机真实网卡选择 VRRP 接口，避免假定两台机器的网卡名相同。
ip_number() {
    local a b c d
    IFS=. read -r a b c d <<< "$1"
    printf '%d\n' "$(( (a << 24) | (b << 16) | (c << 8) | d ))"
}
find_interface() {
    local prefix mask network n address
    read -r iface prefix < <(ip -o -4 addr show scope global |
        awk -v wanted="$node" '{split($4,a,"/"); if(a[1]==wanted){split($2,i,"@");print i[1],a[2];exit}}') ||
        fail "本机没有指定地址 $node"
    [[ $iface =~ ^[A-Za-z0-9][A-Za-z0-9_.-]{0,14}$ ]] &&
        (( prefix >= 1 && prefix <= 29 )) || fail "无法识别网卡或子网过小"
    mask=$(( (0xffffffff << (32-prefix)) & 0xffffffff ))
    network=$(( $(ip_number "$node") & mask ))
    for address in "$peer" "$vip"; do
        n=$(ip_number "$address")
        (( (n & mask) == network && n != network && n != (network | (0xffffffff ^ mask)) )) ||
            fail "对端及 VIP 必须是 $iface 同一子网的可用地址"
        if ops_local_ip "$address"; then fail "$address 已在本机配置，禁止重复使用"; fi
    done
}

check_environment() {
    local tool dir perm busy
    for tool in ip ss flock curl; do command -v "$tool" >/dev/null || fail "缺少 $tool"; done
    [[ $BASE =~ ^/[a-zA-Z0-9_./-]+$ ]] || fail "安装路径请使用英文字母、数字、点、下划线或短横线"
    [[ -O $BASE ]] || fail "请使用目录所有者执行安装"
    if (( EUID == 0 )); then
        group=$(id -gn nobody) || fail "请预先创建系统 nobody 用户"
        [[ $group =~ ^[a-zA-Z0-9_.-]+$ ]] && [[ $(id -u nobody) != 0 ]] || fail "nobody 账户异常"
        # Nginx 工作进程需要访问临时目录，Keepalived 以 nobody 调用只读探针。
        dir=$BASE
        while [[ -n $dir ]]; do
            perm=$(stat -c %a "$dir")
            [[ -O $dir ]] || fail "安装路径须由 root 持有（检查 ${dir}）"
            if (( 8#$perm & 022 )) && { [[ $dir == "$BASE" ]] || (( !(8#$perm & 01000) )); }; then
                fail "请使用无非特权写权限的路径（检查 ${dir}）"
            fi
            if [[ $dir != "$BASE" ]] && (( !(8#$perm & 1) )); then
                fail "nobody 需要路径 $dir 的穿越权限，建议解压至 /opt"
            fi
            dir=${dir%/*}
        done
        chmod go+x "$BASE"
        if [[ $mode == ha ]]; then chmod 0755 health.sh; fi
    elif (( port < 1024 )); then
        fail "普通用户请选择 1024 以上端口"
    fi
    busy=$(ss -H -ltn "sport = :$port")
    [[ -z $busy ]] || fail "本机 TCP 端口 $port 已在使用"
    if [[ $mode == ha ]]; then find_interface; fi
}

render_config() {
    local upstream
    {
        if (( EUID == 0 )); then printf 'user nobody %s;\n' "$group"; fi
        sed "s/@PORT@/$port/g" templates/nginx.conf
    } > instance/conf/nginx.conf
    : > instance/conf/upstream.conf
    if [[ $pool == - ]]; then
        printf 'return 200 "nginx ready\\n";\n' > instance/conf/route.conf
    else
        {
            echo 'upstream opskit_backend {'
            for upstream in "${upstreams[@]}"; do
                printf '    server %s max_fails=2 fail_timeout=10s;\n' "$upstream"
            done
            echo '    keepalive 32;'
            echo '}'
        } > instance/conf/upstream.conf
        cp templates/proxy.conf instance/conf/route.conf
    fi
    if [[ $mode == ha ]]; then
        sed -e "s|@BASE@|$BASE|g" -e "s/@PORT@/$port/g" -e "s/@IFACE@/$iface/g" \
            -e "s/@VRID@/$vrid/g" -e "s/@PRIORITY@/$priority/g" -e "s/@LOCAL@/$node/g" \
            -e "s/@PEER@/$peer/g" -e "s/@VIP@/$vip/g" \
            templates/keepalived.conf > instance/conf/keepalived.conf
    fi
}

prepare() {
    check_settings
    check_upstreams
    check_environment
    mkdir instance
    mkdir instance/{conf,logs,run}
    if (( EUID == 0 )); then chmod 0711 instance; fi
    printf '%s %s %s %s %s %s %s %s\n' "$mode" "$port" "$node" "$peer" "$vip" "$vrid" "$priority" "$pool" > instance/settings
    render_config
    test_config
    touch instance/ready
    echo "本机配置已通过检查，架构 ${OPS_ARCH}，监听端口 $port"
}

[[ ! -e instance && ! -L instance ]] || fail "instance 已存在，拒绝覆盖。已有安装请用 ./start.sh"
if [[ $# == 1 && $1 == --prepare ]]; then
    read_settings input/settings
    prepare
    exit 0
fi
[[ $# == 0 ]] || fail "用法：./setup.sh [--prepare]"
[[ ! -e nodes && ! -e input && ! -L nodes && ! -L input ]] || fail "已有输入或分发目录，请核查后使用新目录"

read -rp "部署模式（1 单机 Nginx，2 双机 Nginx + Keepalived）[1]：" option
case ${option:-1} in
    1) mode=single; node=-; peer=-; vip=-; vrid=-; priority=- ;;
    2)
        (( EUID == 0 )) || fail "双机模式需要 root"
        mode=ha; priority=150
        read -rp "本机 IPv4：" node
        read -rp "对端 IPv4：" peer
        read -rp "已预留的虚拟 IPv4（VIP）：" vip
        read -rp "本网络未使用的 VRID（1–255）[51]：" vrid
        vrid=${vrid:-51}
        ;;
    *) fail "请选择 1 或 2" ;;
esac
read -rp "HTTP 监听端口 [8080]：" port
port=${port:-8080}
read -rp "HTTP 上游 IPv4:端口（英文逗号分隔，留空仅提供测试页）：" pool
pool=${pool:--}
for value in "$port" "$node" "$peer" "$vip" "$vrid" "$pool"; do
    [[ -n $value && ! $value =~ [[:space:]] ]] || fail "请填写完整参数，不能含空白字符"
done
prepare

if [[ $mode == ha ]]; then
    mkdir nodes "nodes/$peer"
    printf 'ha %s %s %s %s %s 100 %s\n' "$port" "$peer" "$node" "$vip" "$vrid" "$pool" > "nodes/$peer/settings"
    read -rp "通过已有 root SSH 授权自动分发并配置 ${peer}？[y/N]：" send
    if [[ $send != [yY] ]]; then
        echo "请在对端新目录解压同一原包，将 nodes/$peer 目录复制为对端 input，再执行 ./setup.sh --prepare。"
        echo "两台均准备成功后，依次执行 ./start.sh 和 ./verify.sh，核对只有一台持有 VIP。"
        exit 0
    fi
    ops_distribute root "$peer"
fi

read -rp "立即启动并验证？[Y/n]：" launch
case $launch in
    [Nn]) echo "请在各节点执行 ./start.sh 后验收。"; exit 0 ;;
    ''|[Yy]) ;;
    *) fail "已配置，未启动。请手动执行 ./start.sh" ;;
esac
if ! ./start.sh; then
    echo "新装节点启动失败，正在停止本机服务。" >&2
    ./stop.sh
    exit 1
fi
if [[ $mode == ha ]]; then
    if (ops_remote root "$peer" ./start.sh); then
        echo "等待 VRRP 选举稳定..."
        sleep 10
        if ./verify.sh --pair; then exit 0; fi
    fi
    # 仅对本次新装的两个节点做回退，保留配置和日志。SSH 失联时不可推定停机成功。
    echo "双机启用未通过，正在停止两端服务。" >&2
    ./stop.sh || echo "本机停机未确认，请核查 VIP 和进程。" >&2
    (ops_remote root "$peer" ./stop.sh) || echo "对端停机未确认，请登录 $peer 核查 VIP 和进程。" >&2
    exit 1
else
    ./verify.sh
fi
