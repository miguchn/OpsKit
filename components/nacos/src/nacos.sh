# 供同目录脚本加载。只从配置文件读取数据，不将其作为 Shell 代码执行。
umask 077
export LC_ALL=C
unset JAVA_TOOL_OPTIONS JDK_JAVA_OPTIONS _JAVA_OPTIONS
NACOS_DIR="$PWD/service"
JAVA_DIR="$PWD/jre"

fail() { printf '%s\n' "$*" >&2; exit 1; }
(( EUID != 0 )) || fail "请使用专用普通账号运行 Nacos，禁止以 root 运行。"
[[ $PWD =~ ^/[a-zA-Z0-9_./-]+$ && -O . ]] || fail "请使用当前账号拥有的英文路径。"

read_ports() {
    main_port=$(awk -F= '$1=="nacos.server.main.port" {print $2}' "$1")
    console_port=$(awk -F= '$1=="nacos.console.port" {print $2}' "$1")
    validate_ports
    api="http://127.0.0.1:$main_port/nacos/v3"
}

validate_ports() {
    [[ $main_port =~ ^[1-9][0-9]{3,4}$ && $console_port =~ ^[1-9][0-9]{3,4}$ ]] &&
        (( main_port >= 2024 && main_port <= 64534 && console_port >= 1024 && console_port <= 65535 )) ||
        fail "主端口限 2024–64534，控制台端口限 1024–65535。"
    server_ports=("$main_port" "$((main_port-1000))" "$((main_port+1000))" "$((main_port+1001))")
    local p
    for p in "${server_ports[@]}"; do
        [[ $console_port != "$p" ]] || fail "控制台端口 $p 与服务端口冲突。"
    done
}

check_available() {
    local p listeners
    for p in "${server_ports[@]}" "$console_port"; do
        listeners=$(ss -H -ltn "sport = :$p") || fail "无法读取监听端口。"
        [[ -z $listeners ]] || fail "TCP 端口 $p 已被占用。"
    done
}

lock_service() {
    [[ -d service && ! -L service && -O service ]] || fail "未准备好服务目录。"
    exec 9>service/.opskit.lock
    flock -n 9 || fail "有其他启停操作正在进行。"
}

our_process() {
    [[ $1 =~ ^[1-9][0-9]*$ && -r /proc/$1/cmdline ]] &&
        grep -Fzxq -- "-Dnacos.home=$NACOS_DIR" "/proc/$1/cmdline" &&
        grep -Fzxq -- "$NACOS_DIR/target/nacos-server.jar" "/proc/$1/cmdline"
}

local_http() {
    curl -q --noproxy '*' -fs --connect-timeout 2 --max-time 5 "$@"
}

ready() {
    local reply
    reply=$(local_http "$1") || return 1
    [[ $reply =~ \"code\"[[:space:]]*:[[:space:]]*0[[:space:]]*[,}] &&
       $reply =~ \"data\"[[:space:]]*:[[:space:]]*\"ok\" ]]
}

wait_for_server() {
    local pid end=$((SECONDS+180))
    read -r pid < service/opskit.pid || fail "没有本实例的 PID。"
    while (( SECONDS < end )); do
        our_process "$pid" || fail "进程不存在或 PID 不匹配，请查 service/logs/startup.log。"
        if ready "$api/admin/core/state/readiness"; then return; fi
        sleep 2
    done
    fail "Nacos 服务未就绪，请查 service/logs/startup.log。"
}
