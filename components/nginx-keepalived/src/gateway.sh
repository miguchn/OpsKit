# 由组件入口加载。配置文件只读取数据字段，绝不执行用户提供的 Shell 片段。
set -euo pipefail
umask 077
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
cd -P -- "$(dirname -- "$0")"
source ./common.sh
ops_verify
BASE=$PWD
INSTANCE=$BASE/instance
BIN=$BASE/payload/$OPS_ARCH
NGINX=("$BIN/nginx" -p "$INSTANCE/" -c "$INSTANCE/conf/nginx.conf" -e "$INSTANCE/logs/error.log")
KA=("$BIN/keepalived" -f "$INSTANCE/conf/keepalived.conf" -p "$INSTANCE/run/keepalived.pid" -r "$INSTANCE/run/vrrp.pid")

fail() { printf '%s\n' "$*" >&2; exit 1; }
port_ok() { [[ $1 =~ ^[1-9][0-9]{0,4}$ ]] && (( $1 <= 65535 )); }

check_upstreams() {
    local endpoint host p seen=,
    upstreams=()
    [[ $pool != - ]] || return 0
    [[ -n $pool && $pool != *, ]] || fail "上游列表不完整"
    IFS=, read -ra upstreams <<< "$pool"
    for endpoint in "${upstreams[@]}"; do
        host=${endpoint%:*}
        p=${endpoint##*:}
        [[ $endpoint == *:* ]] && ops_ipv4 "$host" && port_ok "$p" ||
            fail "请输入合法上游 IPv4:端口，多个用英文逗号分隔"
        [[ $seen != *",$endpoint,"* ]] || fail "上游地址重复"
        seen+="$endpoint,"
        if [[ $p == "$port" ]] && { [[ $host == 127.* || $host == "$vip" || $host == "$peer" ]] || ops_local_ip "$host"; }; then
            fail "上游指向本服务监听地址，可能产生代理循环"
        fi
    done
}

# 节点参数为一行八列，保留 '-' 表示未设置。
read_settings() {
    local file=$1 extra
    [[ -f $file && ! -L $file ]] || fail "未找到配置 ${file}，请先执行 ./setup.sh"
    read -r mode port node peer vip vrid priority pool extra < "$file"
    [[ -z $extra && -n $pool ]] || fail "节点参数不完整"
}

check_settings() {
    local ip
    port_ok "$port" || fail "端口无效"
    case $mode in
        single) [[ "$node $peer $vip $vrid $priority" == "- - - - -" ]] || fail "单机参数无效" ;;
        ha)
            (( EUID == 0 )) || fail "双机模式需要 root"
            for ip in "$node" "$peer" "$vip"; do
                ops_ipv4 "$ip" && [[ $ip != 127.* ]] || fail "无效的双机 IPv4 地址"
            done
            [[ $node != "$peer" && $node != "$vip" && $peer != "$vip" ]] || fail "节点和 VIP 必须互不相同"
            [[ $vrid =~ ^[1-9][0-9]{0,2}$ && ( $priority == 150 || $priority == 100 ) ]] &&
                (( vrid <= 255 )) || fail "VRID 或优先级无效"
            ;;
        *) fail "未知部署模式" ;;
    esac
}

load_instance() {
    [[ -f instance/ready && -O instance && ! -L instance ]] || fail "尚未完成配置，请以安装用户检查 instance 目录"
    read_settings instance/settings
    check_settings
}

test_config() {
    "${NGINX[@]}" -t -q
    if [[ $mode == ha ]]; then
        "${KA[@]}" -t
    fi
}

# 只认本目录下二进制对应的活动 PID。拒绝向无关进程或进程组发信号。
running() {
    local name=$1 exe=${1/vrrp/keepalived} file=$INSTANCE/run/$1.pid
    [[ -s $file ]] || return 1
    read -r service_pid _ < "$file" || [[ -n $service_pid ]] || fail "$name PID 读取失败"
    [[ $service_pid =~ ^[1-9][0-9]{0,8}$ && $service_pid != 1 ]] || fail "$name PID 非法"
    [[ -e /proc/$service_pid/exe ]] || return 1
    [[ /proc/$service_pid/exe -ef $BIN/$exe ]] || fail "$name PID 已被其他程序使用，请核查 $file"
}

lock_instance() {
    exec 9>instance/run/control.lock
    flock -n 9 || fail "其他启停操作尚未完成"
}
