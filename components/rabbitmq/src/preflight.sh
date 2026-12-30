# shellcheck shell=bash
# Sourced locally and streamed to each target over verified SSH before distribution.
check_ports() {
    local port busy
    for port in "$OPS_AMQP_PORT" "$OPS_MGMT_PORT" 4369 25672; do
        busy=$(ss -H -ltn "sport = :$port") || ops_error "无法读取 TCP 监听状态"
        [[ -z $busy ]] || ops_error "TCP 端口 $port 已被占用"
    done
}

check_host() {
    local ip=$1 dir=$2 arch tool free libc
    [[ $EUID != 0 && $(uname -s) == Linux && ${BASH_VERSINFO[0]} -ge 4 ]] ||
        ops_error "请使用专用普通账号，系统需为 Linux 和 Bash 4+"
    arch=$(uname -m)
    [[ $arch == x86_64 || $arch == aarch64 ]] || ops_error "不支持 $arch"
    for tool in bash flock tar gzip xz sha256sum ip ss timeout df awk grep chmod readlink \
                sed cat cp getconf env nohup curl od tr mkdir mv touch unlink rmdir; do
        command -v "$tool" >/dev/null || ops_error "$ip 缺少工具 $tool"
    done
    [[ -d $dir && -w $dir && -x $dir ]] || ops_error "$ip 目录不可写 $dir"
    ops_local_ip "$ip" || ops_error "$ip 未配置在目标网卡"
    libc=$(getconf GNU_LIBC_VERSION) || ops_error "需要 glibc Linux"
    [[ $libc =~ ^glibc\ 2\.([0-9]+)$ ]] && (( BASH_REMATCH[1] >= 34 )) ||
        ops_error "$ip 需要 glibc 2.34 或更新版本"
    free=$(df -Pk "$dir" | awk 'END {print $4}')
    [[ $free =~ ^[0-9]+$ ]] && (( free >= 1048576 )) || ops_error "$ip 至少需要 1 GiB 空间"
    check_ports
    echo "通过 $ip · $arch · $libc · 本机地址、目录、磁盘和端口"
}
