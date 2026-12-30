#!/bin/bash
# 仅在一次性 Linux 测试 VM 内以 root 运行：bash tests/gateway-ha.sh /绝对路径/离线包.zip
# 需要 util-linux、iproute2、veth、OpenSSH 客户端和服务端、Python 3、curl、unzip。
set -euo pipefail
umask 077
export PATH=/usr/sbin:/usr/bin:/sbin:/bin HOME=/root
unset SSH_AUTH_SOCK SSH_AGENT_PID
fail() { echo "gateway-ha: $*" >&2; exit 1; }
[[ $(uname -s) == Linux && $EUID == 0 ]] || fail "需要隔离的 Linux 测试 VM 和 root"
[[ $# == 1 && $1 == /* && -f $1 ]] || fail "请指定 ZIP 绝对路径"
for tool in unshare nsenter mount ip ss ssh sshd ssh-keygen unzip python3 curl timeout; do
    command -v "$tool" >/dev/null || fail "缺少 $tool"
done
[[ -d /opt && -d /root && -d /run ]] || fail "测试镜像需要 /opt、/root、/run"
base=/opt/nginx-keepalived
primary=192.0.2.11
backup=192.0.2.12
vip=192.0.2.20
port=18080
work=$(mktemp -d /tmp/opskit-ha.XXXXXXXX)
declare -A ns=()
guards=()
inside() {
    local role=$1
    shift
    nsenter -t "${ns[$role]}" -m -n -p -- "$@"
}
cleanup() {
    local rc=$? role guard
    trap - EXIT
    set +e
    if (( rc != 0 )); then
        for role in primary backup; do
            [[ -n ${ns[$role]:-} ]] || continue
            echo "--- $role ---" >&2
            inside "$role" ip -br -4 addr >&2
            inside "$role" ss -ltn >&2
            tail -n 15 "$work/$role/nginx-keepalived/instance/logs/error.log" >&2 2>/dev/null
            tail -n 30 "$work/$role-syslog" >&2 2>/dev/null
        done
        if [[ -e $work/sshd.log ]]; then tail -n 20 "$work/sshd.log" >&2; fi
    fi
    # unshare --fork 等待子进程时屏蔽 TERM。仅回收本次创建的隔离空间，不向宿主服务发信号。
    for guard in "${guards[@]}"; do
        [[ /proc/$guard/exe -ef /usr/bin/unshare ]] && kill -KILL "$guard" 2>/dev/null
    done
    for guard in "${guards[@]}"; do wait "$guard" 2>/dev/null; done
    [[ $work == /tmp/opskit-ha.???????? ]] && rm -rf -- "$work"
    exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
cp -- "$1" "$work/package.zip"
cd /

machine() {
    local role=$1 guard pid kind
    install -d -m 0755 "$work/$role"
    install -d -m 0700 "$work/$role-home/.ssh"
    # /opt、root 家目录、运行目录和进程视图互相独立。无需网桥、默认路由或宿主 SSH 服务。
    unshare --mount --net --pid --fork --kill-child=KILL --mount-proc bash -euc '
        mount --make-rprivate /
        mount --bind "$1/$2" /opt
        mount --bind "$1/$2-home" /root
        mount -t tmpfs -o mode=0755 tmpfs /run
        mount -t tmpfs -o mode=0755 tmpfs /var/log
        mount -t sysfs -o ro sysfs /sys
        install -d -m 0755 /run/sshd
        touch "$1/$2.ready"
        exec python3 -c "
import os, time
while True:
    try:
        os.wait()
    except ChildProcessError:
        time.sleep(.2)
"
    ' bash "$work" "$role" &
    guard=$!
    guards+=("$guard")
    for _ in {1..100}; do
        [[ ! -e $work/$role.ready ]] || break
        kill -0 "$guard" 2>/dev/null || fail "$role 命名空间创建失败"
        sleep .1
    done
    [[ -e $work/$role.ready ]] || fail "$role 创建超时"
    read -r pid _ <<< "$(cat "/proc/$guard/task/$guard/children")"
    [[ $pid =~ ^[0-9]+$ && -d /proc/$pid ]] || fail "未定位隔离环境 PID"
    for kind in mnt net pid; do
        [[ ! /proc/$pid/ns/$kind -ef /proc/self/ns/$kind ]] || fail "$kind 隔离失败"
    done
    ns[$role]=$pid
}
machine primary
machine backup
# 此处只切入主机网络空间，保证 ip netns 参数可见对端在外层 VM 中的 PID。
nsenter -t "${ns[primary]}" -n -- ip link add pri0 type veth peer name sec0
nsenter -t "${ns[primary]}" -n -- ip link set sec0 netns "${ns[backup]}"
inside primary ip addr add "$primary/24" dev pri0
inside backup ip addr add "$backup/24" dev sec0
inside primary ip link set pri0 up
inside backup ip link set sec0 up
for role in primary backup; do
    inside "$role" ip link set lo up
    # Debian /dev/log 通常指向 /run 下的私有套接字，记录各节点的 VRRP 诊断。
    inside "$role" python3 -u -c '
import os, socket
path = os.path.realpath("/dev/log")
if path.startswith("/run/"):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    log = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)
    log.bind(path)
    while True:
        print(log.recv(8192).decode(errors="replace").rstrip("\x00"))
' > "$work/$role-syslog" 2>&1 &
    mkdir "$work/$role/origin"
    echo "$role" > "$work/$role/origin/owner"
    inside "$role" python3 -m http.server --bind 127.0.0.1 --directory /opt/origin 19000 \
        > "$work/$role-http.log" 2>&1 &
done

# 只为本次测试授权，直接用临时服务端公钥固定指纹。
client=$work/primary-home/.ssh
server=$work/backup-home/.ssh
ssh-keygen -q -t ed25519 -N '' -f "$client/id_ed25519"
ssh-keygen -q -t ed25519 -N '' -f "$server/host"
cp "$client/id_ed25519.pub" "$server/authorized_keys"
printf '[%s]:22222 %s\n' "$backup" "$(cat "$server/host.pub")" > "$client/known_hosts"
cat > "$client/config" <<CONFIG
Host $backup
    Port 22222
    IdentityFile /root/.ssh/id_ed25519
    IdentitiesOnly yes
    StrictHostKeyChecking yes
    UserKnownHostsFile /root/.ssh/known_hosts
    GlobalKnownHostsFile /dev/null
CONFIG
cat > "$server/sshd_config" <<CONFIG
Port 22222
ListenAddress $backup
HostKey /root/.ssh/host
PidFile /run/sshd-test.pid
UsePAM yes
PermitRootLogin prohibit-password
AllowUsers root
AuthenticationMethods publickey
PasswordAuthentication no
KbdInteractiveAuthentication no
DisableForwarding yes
PermitUserRC no
AuthorizedKeysFile /root/.ssh/authorized_keys
CONFIG
inside backup /usr/sbin/sshd -D -e -f /root/.ssh/sshd_config > "$work/sshd.log" 2>&1 &
for _ in {1..50}; do
    [[ -z $(inside backup ss -H -ltn 'sport = :22222') ]] || break
    sleep .1
done
inside primary ssh -T -o BatchMode=yes -o ConnectTimeout=3 root@"$backup" "test ! -e $base"
inside primary unzip -q "$work/package.zip" -d /opt
printf '2\n%s\n%s\n%s\n51\n%s\n127.0.0.1:19000\ny\ny\n' "$primary" "$backup" "$vip" "$port" |
    inside primary timeout 180 "$base/setup.sh"
inside backup test -s "$base/input/settings"
inside backup test -e "$base/instance/ready"

ownership() {
    inside "$1" ip -o -4 addr show | awk -v vip="$vip" '{split($4,a,"/"); if(a[1]==vip) n++} END {print n+0}'
}
proxy() {
    inside "$1" curl -q -fs --noproxy '*' --max-time 1 "http://$vip:$port/owner"
}
wait_owner() {
    local active=$1 other=$2 stable=0
    for _ in {1..50}; do
        if [[ $(ownership "$active") == 1 && $(ownership "$other") == 0 &&
              $(proxy primary) == "$active" && $(proxy backup) == "$active" ]]; then
            stable=$((stable+1))
            if (( stable == 3 )); then
                echo "通过：仅 $active 持有 VIP，两端访问 VIP 均返回 $active 上游内容"
                return
            fi
        else
            stable=0
        fi
        sleep .5
    done
    fail "VIP 未稳定切换到 $active"
}
wait_owner primary backup
# 故障注入只退出主机 Nginx，保持原 VRRP 进程运行，验证健康脚本能完成切换。
vrrp=$(inside primary cat "$base/instance/run/vrrp.pid")
inside primary "$base/payload/$(uname -m)/nginx" -p "$base/instance/" \
    -c "$base/instance/conf/nginx.conf" -e "$base/instance/logs/error.log" -s quit
wait_owner backup primary
[[ -z $(inside primary ss -H -ltn "sport = :$port") ]] || fail "主机 Nginx 仍在监听"
[[ $(inside primary cat "$base/instance/run/vrrp.pid") == "$vrrp" ]] || fail "VRRP 进程已变化"
inside primary test -e "/proc/$vrrp/exe"
inside backup "$base/verify.sh"
inside primary "$base/start.sh"
wait_owner primary backup
inside primary "$base/verify.sh" --pair
for role in backup primary; do
    inside "$role" "$base/stop.sh"
    [[ $(ownership "$role") == 0 && -z $(inside "$role" ss -H -ltn "sport = :$port") ]] ||
        fail "$role 停机后仍持有 VIP 或监听 HTTP 端口"
    inside "$role" bash -euc '
        cd /opt/nginx-keepalived
        source ./gateway.sh
        for service in nginx keepalived vrrp; do
            if running "$service"; then fail "$service 未正常停止"; fi
        done
    '
done
echo "通过：SSH 分发、VIP 首选节点、Nginx 故障切换、恢复抢占及双机停机"
