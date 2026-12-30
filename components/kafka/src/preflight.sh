# shellcheck shell=bash
# 在每台机器以实际部署账号执行，也可直接经 SSH 标准输入加载。
check_java() {
    local exe props key equal value major= bits= arch= version= machine
    JAVA_DIR=
    if [[ -n ${JAVA_HOME:-} ]]; then
        exe=${JAVA_HOME%/}/bin/java
    else
        exe=$(PATH="$java_search_path" type -P java) || exe=
    fi
    [[ $exe == /* && -f $exe && -x $exe ]] ||
        ops_error "找不到可执行的 Java，请核对该账号的 JAVA_HOME 和 PATH"
    props=$(timeout -k 5 20 env -i PATH=/usr/bin:/bin HOME="$HOME" LANG=C.UTF-8 \
        "$exe" -XshowSettings:properties -version </dev/null 2>&1) ||
        ops_error "无法运行 Java ${exe}，请检查权限、架构及动态库"
    while read -r key equal value; do
        [[ $equal == = ]] || continue
        case $key in
            java.home) JAVA_DIR=$value ;;
            java.version) version=$value ;;
            java.specification.version) major=$value ;;
            os.arch) arch=$value ;;
            sun.arch.data.model) bits=$value ;;
        esac
    done <<< "$props"
    [[ $major =~ ^[1-9][0-9]{1,2}$ ]] && (( major >= 17 )) ||
        ops_error "Kafka 服务端需要 Java 17+，检测到 ${version:-未知} ($exe)"
    machine=$(uname -m)
    case "$machine:$arch:$bits" in
        x86_64:amd64:64|x86_64:x86_64:64|aarch64:aarch64:64|aarch64:arm64:64) ;;
        *) ops_error "需要与本机 $machine 匹配的 64 位 Java，检测到 ${arch:-未知} / ${bits:-未知} 位" ;;
    esac
    [[ $JAVA_DIR == /* && -f $JAVA_DIR/bin/java && -x $JAVA_DIR/bin/java ]] ||
        ops_error "Java 的 java.home 无效，请检查 $exe"
    echo "Java ${version:-$major} · $machine · $JAVA_DIR"
    case $major in
        17|21|25) ;;
        *) echo "建议使用 Kafka 4.4 支持的 Java 17、21 或 25 LTS，请单独验证当前版本。" >&2 ;;
    esac
}

check_ports() {
    local port busy
    for port in "$OPS_BROKER_PORT" "$OPS_CONTROLLER_PORT"; do
        busy=$(ss -H -ltn "sport = :$port") || ops_error "无法读取 TCP 监听状态"
        [[ -z $busy ]] || ops_error "TCP 端口 $port 已被占用"
    done
}

# 给数据保留 1 GiB。通用包及展开后的服务端各预留 160 MiB。
check_space() {
    local ip=$1 dir=$2 stage=$3 free required=$((1024+160))
    if [[ $stage == transfer ]]; then (( required += 160 )); fi
    free=$(df -Pk "$dir" | awk 'END {print $4}')
    [[ $free =~ ^[0-9]+$ ]] && (( free >= required * 1024 )) ||
        ops_error "$ip 的 $dir 至少需要 $required MiB 可用空间"
}

check_host() {
    local ip=$1 dir=$2 stage=$3 tool other options
    shift 3
    [[ $EUID != 0 && $(uname -s) == Linux && ${BASH_VERSINFO[0]} -ge 4 ]] ||
        ops_error "请使用 Linux 普通账号及 Bash 4+"
    for tool in bash ip ss sha256sum df awk grep timeout tar gzip env flock cat mkdir mv rmdir \
                chmod nohup sleep dirname sed cut unlink; do
        command -v "$tool" >/dev/null || ops_error "$ip 缺少 $tool"
    done
    check_java
    ops_local_ip "$ip" || ops_error "$ip 未配置在目标网卡"
    for other in "$@"; do
        if [[ $other != "$ip" ]] && ops_local_ip "$other"; then
            ops_error "$ip 和 $other 属于同一台机器，请指定独立节点"
        fi
    done
    [[ -d $dir && -w $dir && -x $dir && $(cd -P -- "$dir" && pwd) == "$dir" ]] ||
        ops_error "无法使用物理目录 ${dir}，请检查路径及写权限"
    if command -v findmnt >/dev/null && options=$(findmnt -no OPTIONS -T "$dir"); then
        [[ ,$options, != *,noexec,* ]] || ops_error "$ip 的 $dir 分区禁止执行程序（noexec）"
    fi
    check_space "$ip" "$dir" "$stage"
    check_ports
    echo "通过 $ip · 本机地址、目录、空间及端口"
}
