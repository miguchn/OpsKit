#!/bin/bash
set +x
set -euo pipefail
umask 077
cd -P -- "$(dirname "$0")"
# common.sh 将运维命令限制在系统路径，Java 可来自部署账号原有的 PATH。
java_search_path=$PATH
source ./common.sh
ops_verify
source ./nacos.sh
source ./java.sh

for tool in ss curl flock tar gzip od base64 tr head nohup env awk grep df; do
    command -v "$tool" >/dev/null || fail "缺少 $tool。"
done
for item in service jre data nodes initial-password; do
    [[ ! -e $item && ! -L $item ]] || fail "$item 已存在，拒绝重复部署。请检查现有目录或使用 ./start.sh。"
done
free_kib=$(df -Pk . | awk 'END {print $4}')
[[ $free_kib =~ ^[0-9]+$ ]] && (( free_kib >= 2097152 )) ||
    fail "解压后至少还需 2 GiB 可用空间来初始化服务和 Raft 数据，请检查安装分区。"
chmod 700 .

random_hex() {
    head -c "$1" /dev/urandom | od -An -v -tx1 | tr -d '[:space:]'
}

preflight_java() {
    local need_keytool=no host failed=0
    if [[ $mode == 2 && ( -e mysql-ca.pem || -L mysql-ca.pem ) ]]; then
        [[ -f mysql-ca.pem && ! -L mysql-ca.pem ]] || fail "请提供普通 CA 证书文件。"
        need_keytool=yes
    fi
    echo "检查本机 Java 环境..."
    check_java "$need_keytool" "$java_search_path" || failed=1
    if [[ $mode == 2 ]]; then
        # 不向远端传递本机路径、数据库凭据或安装包。每台机器独立解析 Java。
        for host in "${remotes[@]}"; do
            echo "检查 $host 的 Java 环境..."
            if ! { cat java.sh; printf '\ncheck_java %s\n' "$need_keytool"; } |
                    _ops_ssh "$ssh_user" "$host" 'bash -s'; then
                echo "$host 预检失败，请核对 SSH 和该账号的非交互式 Java 环境。" >&2
                failed=1
            fi
        done
    fi
    (( failed == 0 )) || fail "Java 环境检查未通过，尚未初始化或分发。"
}

read_mysql() {
    read -rp "MySQL 主机名或 IP（须匹配服务器 TLS 证书）：" db_host
    read -rp "MySQL 端口 [3306]：" db_port
    db_port=${db_port:-3306}
    read -rp "已导入 mysql-schema.sql 的新库名 [nacos]：" db_name
    db_name=${db_name:-nacos}
    read -rp "数据库账号：" db_user
    [[ $db_host =~ ^[A-Za-z0-9][A-Za-z0-9.-]*$ && $db_port =~ ^[1-9][0-9]{0,4}$ ]] &&
        (( db_port <= 65535 )) || fail "数据库地址或端口不合法。"
    [[ $db_name =~ ^[A-Za-z0-9_-]{1,64}$ && $db_user =~ ^[A-Za-z0-9_.-]{1,32}$ ]] ||
        fail "库名或账号不合法。"
    IFS= read -rsp "数据库密码（不回显）：" db_pass
    echo
    [[ $db_pass =~ ^[[:graph:]]+$ && $db_pass != *'${'* ]] ||
        fail '密码须为无空格的可见 ASCII 字符，且不含 ${ 占位符。'
    db_pass=${db_pass//\\/\\\\}
    if [[ -e mysql-ca.pem || -L mysql-ca.pem ]]; then
        [[ -f mysql-ca.pem && ! -L mysql-ca.pem ]] || fail "请提供普通 CA 证书文件。"
        echo "将向各节点的 Nacos 实例专用信任库导入 mysql-ca.pem，请核对其 SHA-256。"
        sha256sum mysql-ca.pem
        read -rp "信任以上 CA 证书 [y/N]？" consent
        [[ $consent == [Yy] ]] || fail "已取消。"
    fi
}

write_input() {
    local dir=$1 addr=$2
    mkdir "$dir"
    {
        printf 'nacos.server.main.port=%s\nnacos.console.port=%s\n' "$main_port" "$console_port"
        printf 'nacos.plugin.auth.nacos.token.secret.key=%s\n' "$secret"
        printf 'nacos.core.auth.server.identity.key=%s\n' "$id_key"
        printf 'nacos.core.auth.server.identity.value=%s\n' "$id_value"
        if [[ $mode == 2 ]]; then
            printf 'nacos.inetutils.ip-address=%s\n' "$addr"
            printf 'nacos.plugin.datasource-dialect.type=mysql\nnacos.plugin.datasource.db.num=1\n'
            printf 'nacos.plugin.datasource.db.url.0=jdbc:mysql://%s:%s/%s?sslMode=VERIFY_IDENTITY&connectTimeout=3000&socketTimeout=10000&serverTimezone=UTC&characterEncoding=UTF-8\n' "$db_host" "$db_port" "$db_name"
            printf 'nacos.plugin.datasource.db.user=%s\nnacos.plugin.datasource.db.password=%s\n' "$db_user" "$db_pass"
        fi
    } > "$dir/instance.properties"
    if [[ $mode == 2 ]]; then
        local host
        for host in "${hosts[@]}"; do printf '%s:%s\n' "$host" "$main_port"; done > "$dir/cluster.conf"
        if [[ -f mysql-ca.pem ]]; then cp mysql-ca.pem "$dir/"; fi
    fi
}

prepare() {
    local conf=service/conf addr
    [[ -O input && -d input && ! -L input && -f input/instance.properties && ! -L input/instance.properties ]] ||
        fail "缺少分发配置。"
    if [[ -e input/cluster.conf ]]; then
        addr=$(awk -F= '$1=="nacos.inetutils.ip-address" {print $2}' input/instance.properties)
        ops_ipv4 "$addr" && ops_local_ip "$addr" || fail "分发 IP 与实际本机不符。"
    fi
    read_ports input/instance.properties
    check_available
    mkdir service
    tar -xzf payload/nacos-server-3.3.1.tar.gz -C service --strip-components=1
    [[ -s service/target/nacos-server.jar && -s $conf/nacos-logback.xml ]] || fail "Nacos 服务文件不完整。"
    chmod 700 service "$conf"
    printf '%s\n' "$JAVA_DIR" > service/java.home
    # 专用信任库仅用于此实例的 MySQL JDBC 连接，不写系统 cacerts。
    local trust= store_pw
    if [[ -f input/mysql-ca.pem ]]; then
        store_pw=$(random_hex 24)
        [[ ${#store_pw} == 48 ]] || fail "无法生成信任库密码。"
        OPSKIT_STORE_PASS="$store_pw" "$JAVA_DIR/bin/keytool" -importcert -noprompt \
            -keystore "$conf/mysql-ca.jks" -storetype JKS -alias opskit-mysql \
            -storepass:env OPSKIT_STORE_PASS -file input/mysql-ca.pem
        chmod 600 "$conf/mysql-ca.jks"
        trust="&trustCertificateKeyStoreUrl=file:$NACOS_DIR/conf/mysql-ca.jks&trustCertificateKeyStoreType=JKS"
        trust+="&trustCertificateKeyStorePassword=$store_pw&fallbackToSystemTrustStore=false"
    fi
    # 保留上游发行版其余配置，仅替换下面两份配置声明的键。
    mv "$conf/application.properties" "$conf/application.properties.dist"
    awk -F= 'FILENAME!=ARGV[3] {key[$1]=1;next} !($1 in key)' \
        defaults.properties input/instance.properties "$conf/application.properties.dist" > "$conf/application.properties"
    printf '\n' >> "$conf/application.properties"
    OPSKIT_MYSQL_TRUST="$trust" awk '/^nacos\.plugin\.datasource\.db\.url\.0=/ { $0=$0 ENVIRON["OPSKIT_MYSQL_TRUST"] } { print }' \
        defaults.properties input/instance.properties >> "$conf/application.properties"
    chmod 600 "$conf/application.properties"
    if [[ -f input/cluster.conf ]]; then cp input/cluster.conf "$conf/"; fi
    rm -- input/instance.properties
    touch service/.prepared
    echo "$OPS_ARCH 运行环境和配置已就绪。"
}

init_admin() {
    local reply password
    password="Op-$(random_hex 24)!"
    [[ ${#password} == 52 ]] || fail "无法生成管理员密码。"
    (set -C; printf '%s\n' "$password" > initial-password)
    # 初始化请求、密码及令牌只经本机回环和标准输入传递，不放入 argv。
    reply=$(printf '%s' "$password" | local_http --data-urlencode password@- "$api/auth/user/admin") ||
        fail "首次管理员初始化请求失败，请在隔离状态检查数据库和日志。"
    [[ $reply =~ \"username\"[[:space:]]*:[[:space:]]*\"nacos\" ]] ||
        fail "管理员初始化未成功，可能已存在管理员。请隔离服务，检查数据库，禁止清库。"
    for _ in {1..20}; do
        reply=$(printf '%s' "$password" | local_http -d username=nacos --data-urlencode password@- "$api/auth/user/login") || reply=
        if [[ $reply =~ \"accessToken\"[[:space:]]*:[[:space:]]*\"([a-zA-Z0-9._-]+)\" ]]; then
            token=${BASH_REMATCH[1]}
            echo "已验证管理员 nacos 登录。初始密码仅保存在部署机 ./initial-password，请妥善保管并及时轮换。"
            return
        fi
        sleep 2
    done
    fail "无法确认新管理员登录，请检查服务日志和数据库。"
}

check_cluster() {
    local reply addr matched
    for _ in {1..30}; do
        reply=$(printf 'header = "accessToken: %s"\n' "$token" |
            local_http -K - "$api/admin/core/cluster/node/list?state=UP") || reply=
        reply=${reply//[[:space:]]/}
        matched=0
        for addr in "${hosts[@]}"; do
            if [[ $reply == *"\"address\":\"$addr:$main_port\""* ]]; then ((matched+=1)); fi
        done
        if (( matched == 3 )); then echo "管理接口确认三台指定成员均为 UP。"; return; fi
        sleep 2
    done
    fail "管理接口未确认三台预期成员均为 UP，请核对成员列表和内部端口。"
}

if [[ ${1:-} == --prepare && $# == 1 ]]; then
    [[ -s input/cluster.conf ]] || fail "远端缺少集群清单。"
    need_keytool=no
    if [[ -f input/mysql-ca.pem ]]; then need_keytool=yes; fi
    check_java "$need_keytool" "$java_search_path"
    prepare
    exit 0
fi
[[ $# == 0 && ! -e input && ! -L input ]] || fail "请在全新目录运行 ./setup.sh。"
read -rp "1. 单机内置库  2. 三机集群（已有 MySQL） [1]：" mode
mode=${mode:-1}
[[ $mode == 1 || $mode == 2 ]] || fail "模式无效。"
read -rp "主端口 [8848]：" main_port
read -rp "控制台端口 [8080]：" console_port
main_port=${main_port:-8848}
console_port=${console_port:-8080}
validate_ports
check_available
echo "首次初始化前，须隔离服务端口 ${server_ports[*]} 和控制台 $console_port。"
read -rp "已阻断公网和其他客户端、仅允许本机及本集群节点互通 [y/N]？" consent
[[ $consent == [Yy] ]] || fail "已取消。"
if [[ $mode == 2 ]]; then
    read -rp "三台服务器 IPv4，本机在首位，英文逗号分隔：" host_list
    IFS=, read -ra hosts <<< "$host_list"
    [[ ${#hosts[@]} == 3 && $host_list != *, ]] || fail "须输入三台服务器。"
    seen=,
    for host in "${hosts[@]}"; do
        ops_ipv4 "$host" && [[ $seen != *",$host,"* && $host != 127.* ]] || fail "IPv4 无效或重复。"
        seen+="$host,"
    done
    ops_local_ip "${hosts[0]}" || fail "第一个地址不属于本机。"
    remotes=("${hosts[1]}" "${hosts[2]}")
    read -rp "SSH 普通账号：" ssh_user
    [[ $ssh_user =~ ^[A-Za-z_][A-Za-z0-9_-]*$ && $ssh_user != root ]] || fail "SSH 账号不合法。"
fi
preflight_java
if [[ $mode == 2 ]]; then read_mysql; fi
secret=$(head -c 48 /dev/urandom | base64)
id_key="ops-$(random_hex 12)"
id_value=$(random_hex 32)
[[ ${#secret} == 64 && ${#id_key} == 28 && ${#id_value} == 64 ]] || fail "无法生成鉴权密钥。"
write_input input "${hosts[0]:-}"
prepare
if [[ $mode == 2 ]]; then
    mkdir nodes
    for host in "${remotes[@]}"; do write_input "nodes/$host" "$host"; done
    unset db_pass
    ops_distribute "$ssh_user" "${remotes[@]}"
    for host in "${remotes[@]}"; do rm -- "nodes/$host/instance.properties"; done
fi

# 仅首次部署进入此段。管理员初始化、鉴权或验收失败时，尝试停下本次启动的实例。
stop_unverified() {
    echo "部署未通过验收，将尝试停止本次部署的实例，请保持网络隔离并逐机检查。" >&2
    ./stop.sh || true
    if [[ $mode == 2 ]]; then
        for host in "${remotes[@]}"; do ops_remote "$ssh_user" "$host" ./stop.sh || true; done
    fi
}
trap stop_unverified EXIT
./start.sh
if [[ $mode == 2 ]]; then
    for host in "${remotes[@]}"; do ops_remote "$ssh_user" "$host" ./start.sh; done
fi
wait_for_server
init_admin
./verify.sh
if [[ $mode == 2 ]]; then
    for host in "${remotes[@]}"; do ops_remote "$ssh_user" "$host" ./verify.sh; done
    check_cluster
fi
trap - EXIT
echo "部署完成。请通过受控通道访问控制台，端口 $console_port。"
