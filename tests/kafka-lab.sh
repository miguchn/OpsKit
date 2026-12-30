#!/bin/bash
# Run only as root inside a disposable Debian test VM.
# Usage: tests/kafka-lab.sh /absolute/path/to/kafka-...-offline.zip [single|cluster|all|recovery]
# LAB_JAVA_HOME and LAB_UNAME override the system default; LAB_C_JAVA_HOME and
# LAB_C_UNAME override them on the third node only, for a mixed architecture lab.
set +x
set -euo pipefail
umask 077
export PATH=/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin HOME=/root
unset SSH_AUTH_SOCK SSH_AGENT_PID
fail() { echo "kafka-lab: $*" >&2; exit 1; }
[[ $(uname -s) == Linux && $EUID == 0 && -d /srv ]] || fail "需要一次性 Linux VM、/srv 和 root"
zip=${1:-}
mode=${2:-all}
[[ $zip == /* && -f $zip && $mode =~ ^(single|cluster|all|recovery)$ ]] ||
    fail "请传入 ZIP 绝对路径和可选模式 single、cluster、all 或 recovery"
for tool in unshare nsenter mount ip ss ssh sshd ssh-keygen openssl unzip python3 timeout setpriv; do
    command -v "$tool" >/dev/null || fail "缺少 $tool"
done
# Bind the same externally installed runtime under a different real path per node.
java_home=${LAB_JAVA_HOME:-}
if [[ -z $java_home ]]; then
    java_bin=$(readlink -f "$(command -v java)") || fail "请设置 LAB_JAVA_HOME"
    java_home=${java_bin%/bin/java}
fi
[[ $java_home == /* && -x $java_home/bin/java ]] || fail "LAB_JAVA_HOME 无效"
# Optional x86_64 Linux uname, used alongside an x86_64 JVM under Rosetta.
arch_cmd=${LAB_UNAME:-/usr/bin/uname}
[[ $arch_cmd == /* && -x $arch_cmd ]] || fail "LAB_UNAME 无效"
uid=45174
user=opskafka
if getent passwd "$uid" >/dev/null || getent passwd "$user" >/dev/null || getent group "$uid" >/dev/null; then
    fail "测试用户名或 UID/GID 已占用"
fi
declare -A ns=() addr=([s]=127.0.0.1 [a]=192.0.2.11 [b]=192.0.2.12 [c]=192.0.2.13)
guards=()
work=$(mktemp -d /var/tmp/ops-kafka.XXXXXXXX)
inside() {
    local role=$1; shift
    nsenter -t "${ns[$role]}" -m -n -u -p -- "$@"
}
as_user() {
    local role=$1; shift
    inside "$role" setpriv --reuid "$uid" --regid "$uid" --clear-groups \
        env -i HOME=/srv/home USER="$user" LOGNAME="$user" PATH="/srv/java-$role/bin:$PATH" LANG=C.UTF-8 \
        bash -ec 'cd "$HOME"; exec "$@"' bash "$@"
}
service_cmd() {
    local role=$1; shift
    as_user "$role" bash -ec 'cd kafka; exec timeout -k 20 900 "$@"' bash "$@"
}
cleanup() {
    local rc=$? role pid
    trap - EXIT
    set +e
    if (( rc )); then
        for role in "${!ns[@]}"; do
            echo "--- $role ---" >&2
            inside "$role" ip -br -4 addr >&2
            inside "$role" ss -ltn >&2
            log=$work/$role/home/kafka/instance/logs/startup.log
            if [[ -f $log ]]; then
                tail -90 "$log" | grep -Ei 'error|exception|fail|warn|denied|abort|refused|timeout|invalid|bad |boot|ready|started|waiting|peer' |
                    grep -Eiv 'password|token|secret|cookie|credential|private key|auth.*hash' | tail -22 >&2
            fi
        done
    fi
    for pid in "${guards[@]}"; do
        if [[ /proc/$pid/exe -ef /usr/bin/unshare ]]; then kill -KILL "$pid" 2>/dev/null; fi
    done
    for pid in "${guards[@]}"; do wait "$pid" 2>/dev/null; done
    [[ $work == /var/tmp/ops-kafka.???????? ]] && rm -rf -- "$work"
    exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
cd /
# No host users, DNS records or SSH authorizations are changed.
cp /etc/passwd /etc/group "$work/"
printf '%s:x:%d:%d:Test:/srv/home:/bin/bash\n' "$user" "$uid" "$uid" >> "$work/passwd"
printf '%s:x:%d:\n' "$user" "$uid" >> "$work/group"
printf '%s:%s:19000:0:99999:7:::\n' "$user" "$(openssl rand -hex 32 | openssl passwd -6 -stdin)" > "$work/shadow"
printf '127.0.0.1 localhost node-s\n::1 localhost\n' > "$work/hosts"
chmod 644 "$work"/{passwd,group,hosts}
machine() {
    local name=$1 guard pid kind runtime=$java_home arch=$arch_cmd
    if [[ $name == c ]]; then
        runtime=${LAB_C_JAVA_HOME:-$runtime}
        arch=${LAB_C_UNAME:-$arch}
        [[ $runtime == /* && -x $runtime/bin/java && $arch == /* && -x $arch ]] ||
            fail "LAB_C_JAVA_HOME 或 LAB_C_UNAME 无效"
    fi
    install -d -m 755 "$work/$name"
    install -d -m 1777 "$work/$name/tmp"
    install -d -m 700 -o "$uid" -g "$uid" "$work/$name/home"
    unshare --mount --net --uts --pid --fork --kill-child=KILL --mount-proc bash -euc '
        mount --make-rprivate /
        if [[ ! "$4" -ef /usr/bin/uname ]]; then mount --bind "$4" /usr/bin/uname; fi
        mkdir "$1/$2/java-$2"
        mount --bind "$3" "$1/$2/java-$2"
        mount -o remount,bind,ro "$1/$2/java-$2"
        mount --rbind "$1/$2" /srv
        mount --bind /srv/tmp /tmp
        for file in passwd group shadow hosts; do mount --bind "$1/$file" "/etc/$file"; done
        mount -t tmpfs -o mode=0755 tmpfs /run
        install -d -m 0755 /run/sshd
        mount -t tmpfs -o mode=0755 tmpfs /var/log
        mount -t sysfs -o ro sysfs /sys
        hostname "node-$2"
        touch "$1/$2.ready"
        exec python3 -c "
import os, time
while True:
    try: os.wait()
    except ChildProcessError: time.sleep(.2)
"
    ' bash "$work" "$name" "$runtime" "$arch" &
    guard=$!
    guards+=("$guard")
    for _ in {1..300}; do
        [[ ! -e $work/$name.ready ]] || break
        kill -0 "$guard" 2>/dev/null || fail "$name 命名空间创建失败"
        sleep .1
    done
    [[ -e $work/$name.ready ]] || fail "$name 命名空间创建超时"
    read -r pid _ < "/proc/$guard/task/$guard/children" || [[ -n $pid ]]
    [[ $pid =~ ^[0-9]+$ && -d /proc/$pid ]] || fail "找不到 namespace init PID"
    for kind in mnt net uts pid; do
        [[ ! /proc/$pid/ns/$kind -ef /proc/self/ns/$kind ]] || fail "$kind 隔离失败"
    done
    ns[$name]=$pid
    inside "$name" ip link set lo up
    echo "节点 $name · $(inside "$name" uname -m)"
    as_user "$name" bash -ec '[[ $EUID != 0 ]]; java -version' || fail "$name 测试 Java 不可用"
}
extract() {
    # Read through stdin so the ZIP may reside on a VM share or under its original /tmp.
    as_user "$1" bash -ec 'cat > lab.zip; unzip -q lab.zip; rm -- lab.zip; test -x kafka/setup.sh' < "$zip"
}
install_test() {
    if [[ $1 == s ]]; then
        printf '1\n\ny\n'
    else
        printf '2\n%s,%s,%s\n%s\ny\n' "${addr[a]}" "${addr[b]}" "${addr[c]}" "$user"
    fi | service_cmd "$1" env OPS_BROKER_PORT="$port" OPS_CONTROLLER_PORT="$controller" ./setup.sh
}
check_node() {
    local role=$1 id=$2 dir=$work/$1/home/kafka/instance meta ip=${addr[$1]} p
    meta=$dir/data/meta.properties
    [[ $(cat "$dir/java.home") == /srv/java-"$role" ]] || fail "$role 未记录该节点的实际 Java"
    [[ $(stat -c %u "$dir/kafka.pid") == "$uid" ]] || fail "$role 非测试账号启动"
    service_cmd "$role" bash -ec '
        pid=$(cat instance/kafka.pid)
        java_bin=$(cat instance/java.home)/bin/java
        if [[ $(readlink "/proc/$pid/exe") == */rosetta ]]; then
            grep -Fzxq -- "$java_bin" "/proc/$pid/cmdline"
        else
            [[ /proc/$pid/exe -ef $java_bin ]]
        fi
    ' || fail "$role 实际服务进程未使用外部 Java"
    for p in "$port" "$controller"; do
        inside "$role" ss -H -ltn "sport = :$p" | grep -Fq "$ip" || fail "$role 监听地址或端口异常"
    done
    grep -Fxq 'max.decompressed.message.bytes=8388608' "$dir/server.properties" ||
        fail "$role 缺少单条消息解压大小上限"
    grep -Fxq "node.id=$id" "$meta" && grep -Fxq "cluster.id=$cluster_id" "$meta" ||
        fail "$role 存储元数据与预期不符"
    echo "PASS $role · $ip · 进程使用 /srv/java-$role · KRaft ID $id / $cluster_id"
}
check_install() {
    local role=$1 dir=$work/$1/home/kafka rc=0
    cluster_id=$(sed -n 's/^cluster\.id=//p' "$dir/instance/data/meta.properties")
    [[ $cluster_id =~ ^[a-zA-Z0-9_-]{22}$ ]] || fail "无效的集群 ID"
    grep -Fxq "bootstrap.servers=$2" "$dir/output/client.properties" || fail "客户端连接信息错误"
    install_test "$role" > "$work/repeat.log" 2>&1 || rc=$?
    (( rc > 0 && rc < 124 )) || fail "重复安装未正常拒绝，退出码 $rc"
    grep -Fq '拒绝重复初始化' "$work/repeat.log" || { cat "$work/repeat.log" >&2; fail "重复部署未命中初始化保护"; }
    check_node "$role" 1
    echo "PASS 客户端配置及重复安装保护"
}
check_stopped() {
    local busy
    busy=$(inside "$1" ss -H -ltn "( sport = :$port or sport = :$controller )") || fail "$1 无法核查端口"
    [[ -z $busy ]] || fail "$1 停机后仍占用端口"
}

# Independently exercise the upstream clients on a separate persistent topic.
client_cmd() {
    local role=$1 cmd=$2; shift 2
    service_cmd "$role" env JAVA_HOME="/srv/java-$role" KAFKA_HEAP_OPTS="-Xms32m -Xmx192m -XX:TieredStopAtLevel=1" \
        "instance/server/bin/kafka-$cmd.sh" --bootstrap-server "${addr[$role]}:$port" --topic opskit-lab "$@"
}
produce() {
    printf '%s\n' "$2" | client_cmd "$1" console-producer --sync --command-property acks=all \
        --command-property "compression.type=${3:-lz4}"
}
consume() {
    local actual
    actual=$(client_cmd "$1" console-consumer --partition 0 --offset 0 --max-messages "$2" --timeout-ms 60000)
    [[ $actual == "$3" ]] || fail "持久化消息数量、顺序或内容不符"
    echo "PASS $1 从 offset 0 读回 $2 条持久消息"
}
check_replicas() {
    local expected=$1 preferred=${2:-} status leader online
    for _ in {1..20}; do
        status=$(client_cmd a topics --describe)
        leader=$(awk '{for (i=1; i<NF; i++) if ($i=="Leader:") print $(i+1)}' <<< "$status")
        online=$(awk '{for (i=1; i<NF; i++) if ($i=="Isr:") print $(i+1)}' <<< "$status" |
            tr ',' '\n' | sort | paste -sd, -)
        if [[ $online == "$expected" && $leader =~ ^[123]$ && $online == *"$leader"* &&
              ( -z $preferred || $leader == "$preferred" ) ]]; then
            echo "PASS opskit-lab Leader $leader / ISR $online"
            return
        fi
        sleep 1
    done
    fail "预期 ISR $expected，实际 $status"
}

echo "Linux $(uname -rm)，测试架构 $("$arch_cmd" -m)，ZIP 摘要 $(sha256sum "$zip" | cut -d' ' -f1)"
machine s
if [[ $mode == recovery ]]; then
    # Damage only the extracted lab copy and let installation reach its first message check.
    port=19092 controller=19093
    extract s
    service_cmd s bash -euc '
        cp probe/KafkaProbe.class ../original.class
        cp SHA256SUMS ../original.sums
        printf "invalid KafkaProbe bytecode" > probe/KafkaProbe.class
        digest=$(sha256sum probe/KafkaProbe.class)
        sed -i "s|^[a-f0-9]*  probe/KafkaProbe.class$|$digest|" SHA256SUMS
        sha256sum --quiet -c SHA256SUMS
    '
    rc=0
    service_cmd s env OPS_BROKER_PORT="$port" OPS_CONTROLLER_PORT="$controller" ./setup.sh --single \
        </dev/null > "$work/recovery.log" 2>&1 || rc=$?
    if ! (( rc > 0 && rc < 124 )) || ! grep -Fq 'ClassFormatError' "$work/recovery.log" ||
            ! grep -Fq 'Kafka 验收失败' "$work/recovery.log"; then
        cat "$work/recovery.log" >&2
        fail "未命中首次消息验收失败，退出码 $rc"
    fi
    check_stopped s
    dir=$work/s/home/kafka
    [[ ! -e $dir/instance/kafka.pid ]] || fail "首次验收失败后残留 Kafka PID"
    cluster_id=$(sed -n 's/^cluster\.id=//p' "$dir/instance/data/meta.properties")
    [[ $cluster_id =~ ^[a-zA-Z0-9_-]{22}$ ]] || fail "缺少原集群 ID"
    grep -Fxq "bootstrap.servers=127.0.0.1:$port" "$dir/output/client.properties" ||
        fail "首次验收失败后缺少可用的连接文件"
    service_cmd s bash -euc '
        echo "# retained client setting" >> output/client.properties
        sha256sum output/client.properties > ../saved.client.sha256
        mv ../original.class probe/KafkaProbe.class
        mv ../original.sums SHA256SUMS
        sha256sum --quiet -c SHA256SUMS
    '
    echo "PASS 首次消息验收失败后已停机并保留连接文件和 KRaft 集群 $cluster_id"
    service_cmd s ./start.sh
    service_cmd s ./verify.sh --messages
    check_node s 1
    service_cmd s sha256sum --quiet -c ../saved.client.sha256 || fail "恢复时覆盖了人工修改的连接文件"
    service_cmd s ./stop.sh
    check_stopped s
    echo "PASS 还原验收程序后启动和消息收发成功，原集群 ID 及连接文件不变"
    exit 0
fi
if [[ $mode != cluster ]]; then
    port=19092 controller=19093
    extract s
    service_cmd s bash -euc '
        reject() {
            if "$@" > ../negative.log 2>&1; then exit 1; fi
            grep -Fq "$expected" ../negative.log || { cat ../negative.log; exit 1; }
            [[ ! -e instance && ! -e output ]]
        }
        expected="已取消" reject ./setup.sh < <(printf "1\n\nn\n")
        expected="不能重复" reject ./setup.sh --cluster 192.0.2.11,192.0.2.12,192.0.2.12
        expected="端口不能重复" reject env OPS_BROKER_PORT=9093 ./setup.sh --single
        cp verify.sh ../original
        echo "# changed" >> verify.sh
        expected="文件校验失败" reject ./setup.sh --single
        cp ../original verify.sh
    '
    echo "PASS 取消、重复 IP、端口相同及文件改动均阻止新装"
    install_test s
    check_install s "127.0.0.1:$port"
    client_cmd s topics --create --partitions 1 --replication-factor 1
    produce s original
    service_cmd s ./stop.sh
    check_stopped s
    service_cmd s bash -euc '
        sleep 30 &
        victim=$!
        echo "$victim" > instance/kafka.pid
        if ./stop.sh > ../stop.log 2>&1; then exit 1; fi
        grep -Fq "拒绝停止" ../stop.log
        kill -0 "$victim"
        kill "$victim"
        unlink instance/kafka.pid
        cd ..
        mv kafka moved-kafka
        if ./moved-kafka/start.sh > start.log 2>&1; then exit 1; fi
        grep -Fq "实例路径" start.log || { cat start.log; exit 1; }
        mv moved-kafka kafka
        cd kafka
        cp instance/data/meta.properties ../saved.meta
        sed -i "s/^directory\\.id=.*/directory.id=R4s9iEsVSWuQ0PPjziACXg/" instance/data/meta.properties
        if ./start.sh > ../start.log 2>&1; then exit 1; fi
        grep -Fq "目录 ID" ../start.log || { cat ../start.log; exit 1; }
        grep -Fxq "directory.id=R4s9iEsVSWuQ0PPjziACXg" instance/data/meta.properties
        mv instance/data/meta.properties ../altered.meta
        if ./start.sh > ../start.log 2>&1; then exit 1; fi
        grep -Fq "禁止重新格式化" ../start.log
        [[ ! -e instance/data/meta.properties ]]
        mv ../saved.meta instance/data/meta.properties
    '
    echo "PASS 拒绝停止其他进程，实例路径变更、目录 ID 不符或元数据丢失时拒绝启动且未重新格式化"
    service_cmd s env JAVA_HOME=/nonexistent ./start.sh
    check_node s 1
    consume s 1 original
    service_cmd s ./verify.sh --messages
    service_cmd s ./stop.sh
    check_stopped s
    echo "PASS 单机普通账号、自定义端口、外部 Java 路径复用、停机重启和消息验收"
fi
[[ $mode != single ]] || exit 0
port=9092 controller=9093

# Use s only as a switch for a/b/c, with no VM uplink or default route.
inside s ip link add br0 type bridge
inside s ip link set br0 up
for r in a b c; do
    machine "$r"
    inside s ip link add "to$r" type veth peer name app0
    # Resolve the target PID in the VM's parent PID namespace.
    nsenter -t "${ns[s]}" -n -- ip link set app0 netns "${ns[$r]}"
    inside s ip link set "to$r" master br0
    inside s ip link set "to$r" up
    inside "$r" ip link set app0 up
    inside "$r" ip addr add "${addr[$r]}/24" dev app0
done
extract a
client=$work/a/home/.ssh
mkdir -m 700 "$client"
ssh-keygen -q -t ed25519 -N '' -f "$client/id_ed25519"
cat > "$client/config" <<CFG
Host ${addr[b]} ${addr[c]}
    Port 22222
    IdentityFile /srv/home/.ssh/id_ed25519
    IdentitiesOnly yes
    StrictHostKeyChecking yes
    UserKnownHostsFile /srv/home/.ssh/known_hosts
    GlobalKnownHostsFile /dev/null
CFG
for r in b c; do
    ssh-keygen -q -t ed25519 -N '' -f "$work/$r/hostkey"
    mkdir -m 700 "$work/$r/home/.ssh"
    cp "$client/id_ed25519.pub" "$work/$r/home/.ssh/authorized_keys"
    chown -R "$uid:$uid" "$work/$r/home/.ssh"
    printf '[%s]:22222 %s\n' "${addr[$r]}" "$(cat "$work/$r/hostkey.pub")" >> "$client/known_hosts"
    cat > "$work/$r/sshd_config" <<CFG
Port 22222
ListenAddress ${addr[$r]}
HostKey /srv/hostkey
PidFile /run/sshd-test.pid
UsePAM no
PermitRootLogin no
AllowUsers $user
AuthenticationMethods publickey
PasswordAuthentication no
KbdInteractiveAuthentication no
DisableForwarding yes
PermitUserRC no
AuthorizedKeysFile /srv/home/.ssh/authorized_keys
CFG
    echo 'SetEnv JAVA_HOME=/srv/pending' >> "$work/$r/sshd_config"
    inside "$r" /usr/sbin/sshd -D -e -f /srv/sshd_config > "$work/$r-sshd.log" 2>&1 &
done
chown -R "$uid:$uid" "$client"
for r in b c; do
    for _ in {1..100}; do
        [[ -z $(inside "$r" ss -H -ltn 'sport = :22222') ]] || break
        sleep .2
    done
    as_user a ssh -T -o BatchMode=yes -o ConnectTimeout=10 "$user@${addr[$r]}" 'test ! -e /srv/home/kafka'
done
echo "PASS 普通账号 SSH 主机指纹和密钥认证，两台远端均未预装"

expect_blocked() {
    local rc=0 dir log=$work/preflight.log
    install_test a > "$log" 2>&1 || rc=$?
    if ! (( rc > 0 && rc < 124 )) || ! grep -Fq "${addr[$1]}" "$log" ||
            ! grep -Fq "$2" "$log" || ! grep -Fq '尚未分发' "$log"; then
        cat "$log" >&2
        fail "$1 预检与预期不符，退出码 $rc"
    fi
    for dir in "$work/a/home/kafka/"{instance,output,input,nodes} "$work/"{b,c}"/home/kafka"; do
        [[ ! -e $dir && ! -L $dir ]] || fail "预检失败后产生了 $dir"
    done
}
# A short-lived wrapper on c proves it was actually checked even after b failed.
install -d -m 755 "$work/c/pending" "$work/c/pending/bin"
printf '%s\n' '#!/bin/bash' ': > /srv/home/java-checked' 'exec /srv/java-c/bin/java "$@"' > "$work/c/pending/bin/java"
chmod 755 "$work/c/pending/bin/java"
expect_blocked b '找不到可执行的 Java'
[[ -e $work/c/home/java-checked ]] || fail "第二台 Java 缺失后没有继续检查第三台"
echo "PASS 第二台 JAVA_HOME 无效时仍检查第三台，未生成或分发实例"
ln -s java-b "$work/b/pending"
mv "$work/c/pending" "$work/c/test-wrapper"
expect_blocked c '找不到可执行的 Java'
ln -s java-c "$work/c/pending"
echo "PASS 第三台 JAVA_HOME 无效，未生成或分发实例"
# Use a real, size-limited installation filesystem inside c only. Keep SSH keys accessible.
inside c mount -t tmpfs -o "size=1250m,mode=0700,uid=$uid,gid=$uid" tmpfs /srv/home
inside c cp -a "$work/c/home/.ssh" /srv/home/
expect_blocked c '1344 MiB'
inside c test ! -e /srv/home/kafka
inside c mount -o remount,size=1600m,noexec /srv/home
expect_blocked c 'noexec'
inside c test ! -e /srv/home/kafka
inside c umount /srv/home
echo "PASS 第三台仅余 1250 MiB 或挂载 noexec，分发前阻断安装"
as_user c python3 -c '
import pathlib, socket, time
with socket.socket() as sock:
    sock.bind(("0.0.0.0", 9093))
    sock.listen()
    pathlib.Path("busy").touch()
    while not pathlib.Path("release").exists(): time.sleep(.2)
' &
busy=$!
for _ in {1..100}; do [[ ! -e $work/c/home/busy ]] || break; sleep .1; done
[[ -e $work/c/home/busy ]] || fail "第三台未能模拟 Controller 端口冲突"
expect_blocked c '端口 9093 已被占用'
touch "$work/c/home/release"
wait "$busy"
echo "PASS 第三台 Controller 端口被占用时未分发，释放后原目录非交互重试"
service_cmd a ./setup.sh --cluster "${addr[a]},${addr[b]},${addr[c]}" "$user" </dev/null
check_install a "${addr[a]}:$port,${addr[b]}:$port,${addr[c]}:$port"
check_node b 2
check_node c 3
# Exercise actual leader failover instead of merely taking a follower offline.
client_cmd a topics --create --replica-assignment 3:2:1
check_replicas 1,2,3 3
produce b original
service_cmd c ./stop.sh
check_stopped c
check_replicas 1,2
consume a 1 original
produce b degraded snappy
consume a 2 $'original\ndegraded'
service_cmd c ./start.sh
check_replicas 1,2,3
service_cmd a ./stop.sh --cluster
for r in a b c; do check_stopped "$r"; done
service_cmd a ./start.sh --cluster
check_node a 1
check_node b 2
check_node c 3
check_replicas 1,2,3
consume c 2 $'original\ndegraded'
service_cmd a ./verify.sh --messages
service_cmd a ./stop.sh --cluster
for r in a b c; do check_stopped "$r"; done
echo "PASS 三机 SSH 分发、主副本切换、降级读写、恢复三副本、整组冷启动和停机"
