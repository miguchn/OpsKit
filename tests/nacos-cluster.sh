#!/bin/bash
# Root in the disposable Debian VM only. Optional first parameter overrides /share/...zip.
set +x
set -euo pipefail
umask 077
export PATH=/usr/sbin:/usr/bin:/sbin:/bin HOME=/root
unset SSH_AUTH_SOCK SSH_AGENT_PID MYSQL_PWD
fail() { echo "cluster-test: $*" >&2; exit 1; }
[[ $(uname -s) == Linux && $EUID == 0 && -d /srv ]] || fail "需要一次性 Linux VM、/srv 和 root"
zip=${1:-/share/nacos-3.3.1-opskit2-offline.zip}
mysql=/opt/ops-test/db/usr
[[ $zip == /* && -f $zip && -x $mysql/sbin/mysqld ]] || fail "检查 ZIP 及 MySQL 路径"
for cmd in unshare nsenter mount ip ss ssh sshd ssh-keygen openssl unzip python3 curl timeout setpriv mariadb java; do
    command -v "$cmd" >/dev/null || fail "缺少 $cmd"
done
uid=45172
user=opsnacos
if getent passwd "$uid" >/dev/null || getent passwd "$user" >/dev/null || getent group "$uid" >/dev/null; then
    fail "测试账号或 UID/GID 被占用"
fi
work=$(mktemp -d /opt/ops-test/nc.XXXXXXXX)
export TMPDIR=$work
base=/srv/home/nacos
declare -A ns=() addr=([a]=192.0.2.11 [b]=192.0.2.12 [c]=192.0.2.13 [db]=192.0.2.20)
guards=()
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
cleanup() {
    local rc=$? role g f
    trap - EXIT
    set +e
    if (( rc != 0 )); then
        for role in db a b c; do
            echo "--- $role ---" >&2
            if [[ -n ${ns[$role]:-} ]]; then
                inside "$role" ip -br -4 addr >&2
                inside "$role" ss -ltn >&2
            fi
            for f in "$work/$role-sshd.log" "$work/$role-db.log" "$work/$role/home/server.log" \
                     "$work/$role/home/nacos/service/logs/"{startup,nacos,sql-error,config-fatal}.log; do
                [[ -e $f ]] || continue
                tail -100 "$f" | grep -Ei 'error|caused by|exception|denied|fatal|failed|refused|warning|abort|unavailable|timeout|invalid|unsupported|bad |permission' |
                    grep -Eiv 'password|token|secret|identity|BEGIN |jdbc:|credential|private key|access denied for user.*using' | tail -15 >&2
            done
        done
    fi
    for g in "${guards[@]}"; do
        if [[ /proc/$g/exe -ef /usr/bin/unshare ]]; then kill -KILL "$g" 2>/dev/null; fi
    done
    for g in "${guards[@]}"; do wait "$g" 2>/dev/null; done
    [[ $work == /opt/ops-test/nc.???????? ]] && rm -rf -- "$work"
    exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
cd /
# Only the namespaces see this synthetic account. No host account, key or network changes.
cp /etc/passwd /etc/group "$work/"
printf '%s:x:%d:%d:Test:/srv/home:/bin/bash\n' "$user" "$uid" "$uid" >> "$work/passwd"
printf '%s:x:%d:\n' "$user" "$uid" >> "$work/group"
printf '%s:%s:19000:0:99999:7:::\n' "$user" "$(openssl rand -hex 32 | openssl passwd -6 -stdin)" > "$work/shadow"
chmod 644 "$work/passwd" "$work/group"
cat > "$work/hosts" <<HOSTS
127.0.0.1 localhost
::1 localhost
${addr[db]} db.test db
${addr[a]} node-a
${addr[b]} node-b
${addr[c]} node-c
HOSTS
chmod 644 "$work/hosts"
machine() {
    local name=$1 g pid kind
    install -d -m 755 "$work/$name"
    install -d -m 1777 "$work/$name/tmp"
    install -d -m 700 -o "$uid" -g "$uid" "$work/$name/home"
    unshare --mount --net --uts --pid --fork --kill-child=KILL --mount-proc bash -euc '
        mount --make-rprivate /
        mount --bind "$1/$2" /srv
        mount --bind /srv/tmp /tmp
        for x in passwd group shadow hosts; do mount --bind "$1/$x" "/etc/$x"; done
        if [[ $2 == db ]]; then
            mkdir /srv/usr
            mount --bind /opt/ops-test/db/usr /srv/usr
        else
            mount -t tmpfs -o mode=0755 tmpfs /run
            install -d -m 0755 /run/sshd
        fi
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
    g=$!
    guards+=("$g")
    for _ in {1..100}; do
        [[ ! -e $work/$name.ready ]] || break
        kill -0 "$g" 2>/dev/null || fail "$name 创建失败"
        sleep .1
    done
    [[ -e $work/$name.ready ]] || fail "$name 创建超时"
    read -r pid _ <<< "$(cat "/proc/$g/task/$g/children")"
    [[ $pid =~ ^[0-9]+$ && -d /proc/$pid ]] || fail "找不到 PID"
    for kind in mnt net uts pid; do
        [[ ! /proc/$pid/ns/$kind -ef /proc/self/ns/$kind ]] || fail "$kind 隔离失败"
    done
    ns[$name]=$pid
    inside "$name" ip link set lo up
    as_user "$name" id
}
for r in db a b c; do machine "$r"; done
# Bridge exists only inside the DB namespace. No VM uplink, gateway, NAT or port forwarding.
inside db ip link add br0 type bridge
inside db ip link set br0 up
inside db ip addr add "${addr[db]}/24" dev br0
for r in a b c; do
    nsenter -t "${ns[db]}" -n -- ip link add "to$r" type veth peer name app0
    nsenter -t "${ns[db]}" -n -- ip link set app0 netns "${ns[$r]}"
    inside db ip link set "to$r" master br0
    inside db ip link set "to$r" up
    inside "$r" ip link set app0 up
    inside "$r" ip addr add "${addr[$r]}/24" dev app0
done
echo "四个独立命名空间已准备"
# Deploy only from a. Remote nodes receive the original payload via OpsKit's own SSH code.
inside a unzip -q "$zip" -d /srv/home
[[ -f $work/a/home/nacos/mysql-schema.sql ]] || fail "缺少建表脚本"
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
    # 仅在第三台 SSH 测试会话指定一个尚未就绪的 Java 目录。
    if [[ $r == c ]]; then echo 'SetEnv JAVA_HOME=/srv/java-target' >> "$work/$r/sshd_config"; fi
    inside "$r" /usr/sbin/sshd -D -e -f /srv/sshd_config > "$work/$r-sshd.log" 2>&1 &
done
# Private CA stays outside all service home directories; only its public cert is distributed.
openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days 2 -subj /CN=OpsKitTestCA \
    -addext 'basicConstraints=critical,CA:TRUE' -addext 'keyUsage=critical,keyCertSign,cRLSign' \
    -keyout "$work/ca.key" -out "$work/ca.crt" 2>/dev/null
openssl req -newkey rsa:2048 -nodes -subj /CN=db.test -keyout "$work/db/home/server.key" \
    -out "$work/request.pem" 2>/dev/null
printf 'subjectAltName=DNS:db.test,IP:%s\nextendedKeyUsage=serverAuth\nbasicConstraints=CA:FALSE\n' "${addr[db]}" > "$work/extensions"
openssl x509 -req -days 2 -sha256 -in "$work/request.pem" -CA "$work/ca.crt" -CAkey "$work/ca.key" \
    -CAcreateserial -extfile "$work/extensions" -out "$work/db/home/server.crt"
cp "$work/ca.crt" "$work/db/home/ca.pem"
cp "$work/ca.crt" "$work/a/home/nacos/mysql-ca.pem"
chown -R "$uid:$uid" "$work/db/home" "$work/a/home"
for r in b c; do
    for _ in {1..50}; do
        [[ -z $(inside "$r" ss -H -ltn 'sport = :22222') ]] || break
        sleep .1
    done
    as_user a ssh -T -o BatchMode=yes -o ConnectTimeout=4 "$user@${addr[$r]}" "test ! -e '$base'"
done
echo "SSH 两台主机指纹及普通账号授权通过"
if printf '2\n8848\n8080\ny\n%s,%s,%s\n%s\n' "${addr[a]}" "${addr[b]}" "${addr[c]}" "$user" |
        as_user a timeout 60 "$base/setup.sh" > "$work/preflight.log" 2>&1; then
    fail "未拦截缺少 Java 的第三台"
fi
grep -Fq "${addr[c]} 预检失败" "$work/preflight.log" &&
    grep -Fq '找不到可执行的 Java' "$work/preflight.log" || fail "预检失败原因与预期不符"
for dir in "$work/a/home/nacos/"{service,input,nodes} "$work/"{b,c}"/home/nacos"; do
    [[ ! -e $dir ]] || fail "Java 预检失败后不应生成或分发实例文件"
done
java_bin=$(readlink -f "$(command -v java)")
ln -s "${java_bin%/bin/java}" "$work/c/java-target"
echo "第三台 Java 不可用时已拦截分发。已修复测试目录，开始复测"
mysql=/srv/usr
opts=(--no-defaults "--basedir=$mysql" --datadir=/srv/home/data --tmpdir=/srv/tmp
      "--plugin-dir=$mysql/lib/mysql/plugin" "--lc-messages-dir=$mysql/share/mysql-8.4"
      --pid-file=/srv/home/mysqld.pid --socket=/srv/home/db.sock --log-error=/srv/home/server.log
      --secure-file-priv=NULL --mysqlx=OFF --skip-log-bin --innodb-buffer-pool-size=64M
      --innodb-redo-log-capacity=32M --max-connections=90 --skip-name-resolve)
sql() {
    as_user db mariadb --no-defaults -uroot --protocol=socket --socket=/srv/home/db.sock \
        -N -B "$@"
}
as_user db timeout 120 "$mysql/sbin/mysqld" "${opts[@]}" --initialize-insecure
as_user db "$mysql/sbin/mysqld" "${opts[@]}" "--bind-address=${addr[db]}" --port=3306 \
    --require-secure-transport=ON --ssl-ca=/srv/home/ca.pem --ssl-cert=/srv/home/server.crt \
    --ssl-key=/srv/home/server.key > "$work/db-db.log" 2>&1 &
for _ in {1..100}; do
    if sql -e 'SELECT 1' >/dev/null 2>&1; then break; fi
    sleep .5
done
sql -e 'SELECT @@version, @@require_secure_transport; CREATE DATABASE nacos CHARACTER SET utf8mb4 COLLATE utf8mb4_bin;'
sql nacos < "$work/a/home/nacos/mysql-schema.sql"
pw="Test-$(openssl rand -hex 22)!"
for r in a b c; do
    sql <<SQL
CREATE USER 'nc'@'${addr[$r]}' IDENTIFIED BY '$pw' REQUIRE SSL;
GRANT SELECT,INSERT,UPDATE,DELETE ON nacos.* TO 'nc'@'${addr[$r]}';
SQL
done
echo "MySQL 新库、TLS 和仅限三台来源的读写账号通过"
printf '2\n8848\n8080\ny\n%s,%s,%s\n%s\ndb.test\n3306\nnacos\nnc\n%s\ny\n' \
    "${addr[a]}" "${addr[b]}" "${addr[c]}" "$user" "$pw" |
    as_user a timeout 480 "$base/setup.sh"
unset pw
for r in a b c; do
    [[ $(stat -c %a "$work/$r/home/nacos/service/conf/application.properties") == 600 ]] || fail "配置权限异常"
    [[ -s $work/$r/home/nacos/service/java.home && ! -e $work/$r/home/nacos/jre ]] || fail "节点未使用外部 Java"
    [[ $(stat -c %a "$work/$r/home/nacos/service/conf/mysql-ca.jks") == 600 ]] || fail "实例信任库缺失或权限异常"
    if [[ $r != a ]]; then [[ ! -e $work/$r/home/nacos/initial-password ]] || fail "远端不应有初始密码"; fi
done
[[ $(stat -c %a "$work/a/home/nacos/initial-password") == 600 ]] || fail "管理员凭据权限异常"
connections=$(sql -e "SELECT COUNT(DISTINCT SUBSTRING_INDEX(host,':',1)) FROM information_schema.processlist WHERE user='nc';")
[[ $connections == 3 ]] || fail "数据库仅有 $connections 个节点接入"
echo "MySQL 已确认三个不同 IP 的业务账号 TLS 会话"
as_user a python3 - <<'PY'
from pathlib import Path
import time,json,urllib.request as req,urllib.parse as parse
op=req.build_opener(req.ProxyHandler({}))
nodes=["192.0.2.11","192.0.2.12","192.0.2.13"]
def call(host,path,params=None,token=None):
    data = parse.urlencode(params).encode() if params else None
    headers = {"accessToken":token} if token else {}
    with op.open(req.Request(f"http://{host}:8848/nacos/v3/{path}",data,headers),timeout=5) as r:
        return json.load(r)
p=Path("nacos/initial-password").read_text().strip()
res=call("127.0.0.1","auth/user/login",{"username":"nacos","password":p})
t=res.get("accessToken") or res["data"]["accessToken"]
key="dataId=opskit.test&groupName=OPS"

out=call("127.0.0.1","admin/cs/config",{"dataId":"opskit.test","groupName":"OPS","content":"offlineLab"},t)
if out.get("code") != 0: raise SystemExit("配置发布未成功")
for host in nodes:
    for _ in range(40):
        try:
            cluster=call(host,"admin/core/cluster/node/list?state=UP",token=t)
            actual={m["ip"] for m in cluster["data"] if m["state"]=="UP"}
            result=call(host,"client/cs/config?"+key,token=t)
            if actual == set(nodes) and result.get("code")==0 and "offlineLab" in str(result.get("data")):
                print(host, "确认三成员 UP、共享令牌及配置跨节点可读")
                break
        except (OSError,KeyError,TypeError,ValueError):
            pass
        time.sleep(1)
    else:
        raise SystemExit(host+" 成员或配置验证未收敛")
PY
[[ $(sql -e "SELECT COUNT(*) FROM nacos.config_info WHERE data_id='opskit.test' AND content='offlineLab';") == 1 ]] || fail "MySQL 未找到测试配置"
for r in c b a; do
    as_user "$r" "$base/stop.sh"
    [[ -z $(inside "$r" ss -H -ltn 'sport = :8848') ]] || fail "$r 主端口仍在监听"
done
sql -e 'SHUTDOWN;'
echo "PASS Nacos 三节点分发、MySQL TLS、鉴权、成员状态、配置读写及停机"
