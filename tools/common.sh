# shellcheck shell=bash
# OpsKit 新装公共函数。只分发清单中的原始文件和对应节点的配置。
umask 077
export PATH=/usr/sbin:/usr/bin:/sbin:/bin

ops_error() { printf 'OpsKit: %s\n' "$*" >&2; exit 1; }

ops_ipv4() {
    local octet parts
    [[ $1 =~ ^[1-9][0-9]{0,2}(\.(0|[1-9][0-9]{0,2})){3}$ ]] || return 1
    IFS=. read -ra parts <<< "$1"
    for octet in "${parts[@]}"; do (( octet <= 255 )) || return 1; done
    (( parts[0] < 224 ))
}

ops_local_ip() {
    ops_ipv4 "$1" && ip -o -4 addr show |
        awk -v host="$1" '{ split($4,a,"/"); if(a[1]==host) found=1 } END {exit !found}'
}

ops_verify() {
    [[ $(uname -s) == Linux && ${BASH_VERSINFO[0]} -ge 4 ]] || ops_error "需要 Linux 和 Bash 4+"
    OPS_ARCH=$(uname -m)
    case $OPS_ARCH in
        aarch64|x86_64) ;;
        *) ops_error "未提供 $OPS_ARCH 的运行包" ;;
    esac
    local digest name
    [[ -s SHA256SUMS && ! -L SHA256SUMS ]] || ops_error "缺少校验清单"
    OPS_FILES=(SHA256SUMS)
    while read -r digest name; do
        [[ $digest =~ ^[0-9a-f]{64}$ && $name =~ ^[a-zA-Z0-9_][a-zA-Z0-9_./+-]*$ &&
           $name != *..* && -f $name && ! -L $name ]] || ops_error "清单或包内文件异常"
        OPS_FILES+=("$name")
    done < SHA256SUMS
    sha256sum --quiet -c SHA256SUMS || ops_error "文件校验失败，请重新核对原始 ZIP"
}

_ops_ssh() {
    local user=$1 host=$2
    shift 2
    [[ $user =~ ^[a-zA-Z_][a-zA-Z0-9_-]*$ && $PWD =~ ^/[a-zA-Z0-9_./-]+$ ]] &&
        ops_ipv4 "$host" && [[ $host != 127.* ]] || ops_error "SSH 参数或路径不合法"
    ssh -T -o BatchMode=yes -o StrictHostKeyChecking=yes -o ForwardAgent=no \
        -o ClearAllForwardings=yes -o ConnectTimeout=10 -o ServerAliveInterval=15 \
        -o ServerAliveCountMax=3 "$user@$host" "$@"
}

ops_remote() {
    case $3 in
        ./start.sh|./verify.sh|./stop.sh) ;;
        *) ops_error "远端命令不在允许范围" ;;
    esac
    _ops_ssh "$1" "$2" "cd '$PWD' && exec $3" </dev/null
}

ops_distribute() {
    local user=$1 host item dir sum
    shift
    command -v ssh >/dev/null && command -v tar >/dev/null || ops_error "自动分发需要 OpenSSH 和 tar"
    # 先检查所有目标，避免在已安装的节点旁产生半套新实例。
    for host in "$@"; do
        ops_ipv4 "$host" && ! ops_local_ip "$host" || ops_error "无效的远端地址 $host"
        dir=nodes/$host
        [[ -d $dir && ! -L $dir ]] || ops_error "缺少节点 $host 的配置"
        for item in "$dir"/*; do
            [[ -f $item && ! -L $item && ${item##*/} =~ ^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$ ]] ||
                ops_error "节点 $host 的输入文件异常"
        done
        _ops_ssh "$user" "$host" "test ! -e '$PWD' && test ! -L '$PWD' &&
            test -w '${PWD%/*}' && command -v tar >/dev/null && command -v sha256sum >/dev/null" </dev/null ||
            ops_error "$host 预检未通过，请检查 SSH 授权、主机指纹、基础工具及路径是否可新建"
    done
    sum=$(sha256sum SHA256SUMS)
    for host in "$@"; do
        printf '正在分发到 %s ...\n' "$host"
        tar -cf - --no-recursion -- "${OPS_FILES[@]}" |
            _ops_ssh "$user" "$host" "set -e; umask 077; mkdir -m 700 -- '$PWD'; cd '$PWD'
                tar -xpf - --no-same-owner
                echo '$sum' | sha256sum -c - >/dev/null
                sha256sum --quiet -c SHA256SUMS
                mkdir -m 700 input" || ops_error "$host 分发失败，保留现场，请检查后再操作"
        (cd "nodes/$host" && tar -cf - --no-recursion -- ./*) |
            _ops_ssh "$user" "$host" "cd '$PWD/input' && umask 077 && tar -xf - --no-same-owner" ||
            ops_error "$host 节点配置传输失败"
        _ops_ssh "$user" "$host" "cd '$PWD' && exec ./setup.sh --prepare" </dev/null ||
            ops_error "$host 初始化失败，请核查各节点，勿覆盖已有目录"
    done
}
