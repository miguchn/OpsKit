#!/bin/bash
# Run only as root inside a disposable Debian test VM.
# Usage: tests/rabbitmq-lab.sh /absolute/path/to/rabbitmq-...-offline.zip [single|cluster|extra|all]
set +x
set -euo pipefail
umask 077
export PATH=/usr/sbin:/usr/bin:/sbin:/bin HOME=/root
unset SSH_AUTH_SOCK SSH_AGENT_PID
fail() { echo "rabbitmq-lab: $*" >&2; exit 1; }
[[ $(uname -s) == Linux && $EUID == 0 && -d /srv ]] || fail "需要一次性 Linux VM、/srv 和 root"
zip=${1:-}
mode=${2:-all}
[[ $zip == /* && -f $zip && $mode =~ ^(single|cluster|extra|all)$ ]] || fail "请传入 ZIP 绝对路径和可选模式 single、cluster、extra 或 all"
for tool in unshare nsenter mount ip ss ssh sshd ssh-keygen openssl unzip python3 timeout setpriv; do
    command -v "$tool" >/dev/null || fail "缺少 $tool"
done
uid=45173
user=opsrabbit
if getent passwd "$uid" >/dev/null || getent passwd "$user" >/dev/null || getent group "$uid" >/dev/null; then
    fail "测试用户名或 UID/GID 已占用"
fi
declare -A ns=() addr=([a]=192.0.2.11 [b]=192.0.2.12 [c]=192.0.2.13)
guards=()
work=$(mktemp -d /var/tmp/ops-rmq.XXXXXXXX)
inside() {
    local role=$1; shift
    nsenter -t "${ns[$role]}" -m -n -u -p -- "$@"
}
as_user() {
    local role=$1; shift
    inside "$role" setpriv --reuid "$uid" --regid "$uid" --clear-groups \
        env -i HOME=/srv/home USER="$user" LOGNAME="$user" PATH="$PATH" LANG=C.UTF-8 \
        bash -ec 'cd "$HOME"; exec "$@"' bash "$@"
}
service_cmd() {
    local role=$1; shift
    as_user "$role" bash -ec 'cd rabbitmq; exec timeout -k 20 900 "$@"' bash "$@"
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
            log=$work/$role/home/rabbitmq/instance/logs/startup.log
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
    [[ $work == /var/tmp/ops-rmq.???????? ]] && rm -rf -- "$work"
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
printf '127.0.0.1 localhost\n::1 localhost\n' > "$work/hosts"
chmod 644 "$work"/{passwd,group,hosts}
machine() {
    local name=$1 guard pid kind
    install -d -m 755 "$work/$name"
    install -d -m 1777 "$work/$name/tmp"
    install -d -m 700 -o "$uid" -g "$uid" "$work/$name/home"
    unshare --mount --net --uts --pid --fork --kill-child=KILL --mount-proc bash -euc '
        mount --make-rprivate /
        mount --bind "$1/$2" /srv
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
    ' bash "$work" "$name" &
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
    as_user "$name" bash -ec '[[ $EUID != 0 ]]; ! command -v erl && ! command -v rabbitmq-server' ||
        fail "$name 需要无系统 Erlang 和 RabbitMQ 的普通账号"
}
extract() {
    # Read through stdin so the ZIP may reside on a VM share or under its original /tmp.
    as_user "$1" bash -ec 'cat > lab.zip; unzip -q lab.zip; rm -- lab.zip; test -x rabbitmq/setup.sh' < "$zip"
}
install_test() {
    if [[ $1 == s ]]; then
        printf '1\n\ny\n'
    else
        printf '2\n%s,%s,%s\n%s\ny\n' "${addr[a]}" "${addr[b]}" "${addr[c]}" "$user"
    fi | service_cmd "$1" ./setup.sh
}
check_output() {
    local role=$1 dir=$work/$1/home/rabbitmq/output file rc=0
    for file in credentials application.yml; do
        [[ -s $dir/$file && ! -L $dir/$file && $(stat -c '%a:%u' "$dir/$file") == "600:$uid" ]] ||
            fail "$role 输出 $file 文件或权限异常"
    done
    install_test "$role" > "$work/repeat.log" 2>&1 || rc=$?
    (( rc > 0 && rc < 124 )) || fail "重复安装未正常拒绝，退出码 $rc"
    [[ $(stat -c %a "$work/$role/home/rabbitmq/instance/home/.erlang.cookie") == 400 ]] || fail "Cookie 权限异常"
    [[ ! -e $work/$role/home/rabbitmq/instance/conf/bootstrap.json ]] || fail "初始化定义未移除"
    [[ -z $(inside "$role" ss -H -ltn 'sport = :15672' | grep -v '127.0.0.1:15672') ]] ||
        fail "控制台监听范围不正确"
    echo "PASS $role 凭据、Cookie、管理绑定及重复安装保护"
}
stop_node() {
    service_cmd "$1" ./stop.sh
    [[ -z $(inside "$1" ss -H -ltn '( sport = :5672 or sport = :15672 or sport = :25672 )') ]] ||
        fail "$1 停机后仍占用消息、管理或集群端口"
}

# Independent of the package's AMQP client. The HTTP API is only used in this isolated lab.
api_check() {
    service_cmd "$1" python3 - "$2" <<'PY'
import base64, json, sys, time
from pathlib import Path
from urllib import parse, request

stage = sys.argv[1]
cluster = stage.startswith("cluster")
creds = dict(line.split("=", 1) for line in Path("output/credentials").read_text().splitlines() if "=" in line)
required = ("ADMIN_USER", "ADMIN_PASSWORD", "APP_USER", "APP_PASSWORD", "VHOST")
if not all(creds.get(key) for key in required) or creds["ADMIN_USER"] == creds["APP_USER"]:
    raise SystemExit("缺少独立管理员、应用用户或 vhost")
auth = base64.b64encode((creds["ADMIN_USER"] + ":" + creds["ADMIN_PASSWORD"]).encode()).decode()
opener = request.build_opener(request.ProxyHandler({}))
def call(path, method="GET", body=None):
    req = request.Request("http://127.0.0.1:15672/api/" + path, method=method,
                          headers={"Authorization": "Basic " + auth, "Content-Type": "application/json"},
                          data=json.dumps(body).encode() if body is not None else None)
    with opener.open(req, timeout=30) as resp:
        raw = resp.read()
        return json.loads(raw) if raw else None

def wait_for(description, check):
    until = time.monotonic() + 120
    while True:
        try:
            if check():
                return
        except OSError:
            pass
        if time.monotonic() >= until:
            raise SystemExit(stage + " 验收超时 " + description)
        time.sleep(1)

members = {"rabbit@ops1", "rabbit@ops2", "rabbit@ops3"}
online = members - {"rabbit@ops3"} if stage == "cluster-down" else members
def healthy():
    nodes = call("nodes")
    running = {node["name"] for node in nodes if node.get("running")}
    if cluster:
        if running != online:
            return False
    elif len(nodes) != 1 or running != {"rabbit@ops1"}:
        return False
    return call("health/checks/ready-to-serve-clients")["status"] == "ok"

wait_for("成员及客户端就绪状态", healthy)
if stage.endswith("-init"):
    users = {u["name"] for u in call("users")}
    if users != {creds["ADMIN_USER"], creds["APP_USER"]}:
        raise SystemExit("初始账号集合异常")
    yaml = Path("output/application.yml").read_text()
    hosts = ["192.0.2.11", "192.0.2.12", "192.0.2.13"] if cluster else ["127.0.0.1"]
    for value in (",".join(h + ":5672" for h in hosts), creds["APP_USER"], creds["APP_PASSWORD"], creds["VHOST"]):
        if '"' + value + '"' not in yaml:
            raise SystemExit("应用连接配置不匹配")
    print("PASS 初始用户仅含两个专用账号，Spring Boot 参数匹配")
vhost = parse.quote(creds["VHOST"], safe="")
name = "opskit.lab.persistence"
path = "queues/" + vhost + "/" + name
msg = "opskit-durable-message"
if stage.endswith("-init"):
    arguments = {"x-queue-type": "quorum", "x-quorum-initial-group-size": 3} if cluster else {}
    call(path, "PUT", {"durable": True, "auto_delete": False, "arguments": arguments})
if cluster:
    def replicas():
        q = call(path)
        return (q["type"] == "quorum" and set(q["members"]) == members
                and set(q["online"]) == online and q["leader"] in online)
    wait_for("三副本及 leader 状态", replicas)
    print("PASS", stage, "仲裁队列在线副本", len(online), "/ 3")
if stage.endswith("-init"):
    result = call("exchanges/" + vhost + "/amq.default/publish", "POST",
                  {"properties": {"delivery_mode": 2}, "routing_key": name,
                   "payload": msg, "payload_encoding": "string"})
    if not result["routed"]:
        raise SystemExit("消息未路由至测试队列")
    info = call("overview")
    print("PASS", stage, "RabbitMQ", info["rabbitmq_version"], "Erlang", info["erlang_version"],
          "管理接口就绪，已发布持久化消息")
elif stage in ("single-restart", "cluster-down"):
    result = call(path + "/get", "POST", {"count": 1, "ackmode": "ack_requeue_false", "encoding": "auto"})
    if len(result) != 1 or result[0]["payload"] != msg or result[0]["properties"]["delivery_mode"] != 2:
        raise SystemExit("持久化消息与停机前不一致")
    print("PASS", stage, "停机前持久化消息可消费")
if stage.endswith("-restart"):
    call(path, "DELETE")
PY
}

echo "Linux $(uname -rm)，离线 ZIP 摘要 $(sha256sum "$zip" | cut -d' ' -f1)"
machine s
# These additional tests need only an isolated single node.
if [[ $mode == extra ]]; then
    extract s
    service_cmd s bash -euc '
        expect_rejected() {
            local pattern=$1 input=$2
            shift 2
            if printf "%b" "$input" | "$@" > check.log 2>&1; then
                echo "预期拒绝，但操作成功" >&2
                exit 1
            fi
            grep -Eq "$pattern" check.log
            [[ ! -e instance && ! -e output && ! -e input ]]
        }
        cp probe.escript original
        printf "\\n%% modified\\n" >> probe.escript
        expect_rejected "文件校验失败" "" ./setup.sh
        mv original probe.escript
        expect_rejected "节点不能重复" "2\\n192.0.2.1,192.0.2.2,192.0.2.2\\n" ./setup.sh
        expect_rejected "端口重复" "" env OPS_AMQP_PORT=15672 ./setup.sh
        expect_rejected "已取消" "1\\n\\nn\\n" ./setup.sh
        echo "PASS 载荷校验、重复 IP、重复端口和取消安装均未生成实例"
    '
    printf '1\n\ny\n' | service_cmd s env OPS_AMQP_PORT=5673 OPS_MGMT_PORT=15673 ./setup.sh
    service_cmd s bash -euc '
        grep -Fq "127.0.0.1:5673" output/application.yml
        grep -Fq "management.tcp.port = 15673" instance/conf/rabbitmq.conf
        pid=$(cat instance/beam.pid)
        grep -Fq "$PWD/instance/erlang/openssl/libcrypto.so.3" "/proc/$pid/maps"
        [[ /proc/$pid/exe -ef instance/erlang/erts-15.2.7.16/bin/beam.smp ]]
        [[ -z $(ss -H -ltn "( sport = :5672 or sport = :15672 )") ]]
        echo "PASS 自定义端口及服务进程加载内置运行时和专用 libcrypto"
        # Leave EPMD running to reproduce a broker-only exit.
        kill -TERM "$pid"
        for _ in {1..90}; do [[ -e /proc/$pid/exe ]] || break; sleep 1; done
        [[ ! -e /proc/$pid/exe && -n $(ss -H -ltn "sport = :4369") ]]
        if ./verify.sh >/dev/null 2>&1; then exit 1; fi
        ./start.sh
        ./verify.sh --messages
        ./stop.sh
        [[ -z $(ss -H -ltn "( sport = :5673 or sport = :15673 or sport = :4369 or sport = :25672 )") ]]
        echo "PASS Broker 单独退出后检查失败，原目录自动回收本实例 EPMD 并重启、验收和停机"
    '
    exit 0
fi
if [[ $mode != cluster ]]; then
    extract s
    install_test s
    check_output s
    api_check s single-init
    stop_node s
    service_cmd s ./start.sh
    api_check s single-restart
    service_cmd s ./verify.sh --messages
    stop_node s
    echo "PASS 单机普通账号安装、重启、消息验收及停机"
fi
[[ $mode != single ]] || exit 0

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
    inside "$r" /usr/sbin/sshd -D -e -f /srv/sshd_config > "$work/$r-sshd.log" 2>&1 &
done
chown -R "$uid:$uid" "$client"
for r in b c; do
    for _ in {1..100}; do
        [[ -z $(inside "$r" ss -H -ltn 'sport = :22222') ]] || break
        sleep .2
    done
    as_user a ssh -T -o BatchMode=yes -o ConnectTimeout=10 "$user@${addr[$r]}" 'test ! -e /srv/home/rabbitmq'
done
echo "PASS 普通账号 SSH 主机指纹和密钥认证，两台远端均未预装"

# Make c fail the port preflight. Neither remote node should be modified.
inside c python3 -c '
import socket, pathlib, time
with socket.socket() as s:
    s.bind(("0.0.0.0", 5672))
    s.listen()
    while not pathlib.Path("/srv/release").exists(): time.sleep(.2)
' &
busy=$!
for _ in {1..100}; do
    [[ -z $(inside c ss -H -ltn 'sport = :5672') ]] || break
    sleep .2
done
[[ -n $(inside c ss -H -ltn 'sport = :5672') ]] || fail "未能模拟第三台端口冲突"
rc=0
install_test a > "$work/preflight.log" 2>&1 || rc=$?
(( rc > 0 && rc < 124 )) && grep -Eq '5672|端口' "$work/preflight.log" ||
    fail "未在预检时报告第三台端口冲突，退出码 $rc"
for dir in "$work/a/home/rabbitmq/"{instance,output,nodes} "$work/"{b,c}"/home/rabbitmq"; do
    [[ ! -e $dir ]] || fail "预检失败后产生了 $dir"
done
touch "$work/c/release"
wait "$busy"
echo "PASS 第三台端口冲突时分发前已拦截，原目录重试"
install_test a
check_output a
for r in b c; do
    [[ ! -e $work/$r/home/rabbitmq/output/credentials && ! -e $work/$r/home/rabbitmq/output/application.yml ]] ||
        fail "$r 收到了部署机凭据或连接配置"
    service_cmd "$r" ./verify.sh
done
api_check a cluster-init
stop_node c
api_check a cluster-down
service_cmd c ./start.sh
api_check a cluster-restart
service_cmd a ./verify.sh --messages
service_cmd a ./stop.sh --cluster
for r in a b c; do
    [[ -z $(inside "$r" ss -H -ltn '( sport = :5672 or sport = :15672 or sport = :25672 or sport = :4369 )') ]] ||
        fail "$r 整组停机后仍有监听"
done
service_cmd a ./start.sh --cluster
service_cmd a ./verify.sh --messages
echo "PASS 从原部署机执行整组停机、冷启动和三副本消息验证"
for r in c b a; do stop_node "$r"; done
echo "PASS 三机 SSH 分发、三副本、停一机后消费验证、重新入群及正常停机"
