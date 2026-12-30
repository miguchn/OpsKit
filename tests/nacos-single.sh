#!/bin/bash
# 仅在隔离的 Linux 测试机以普通用户运行。测试目录和端口仅用于本次新实例。
set -euo pipefail
umask 077
[[ $EUID != 0 && $# == 1 && $1 == /* && -f $1 ]]
work=$(mktemp -d)
trap 'if [[ -f $work/nacos/service/opskit.pid ]]; then "$work/nacos/stop.sh" || exit 1; fi; rm -rf -- "$work"' EXIT
unzip -q "$1" -d "$work"
cd "$work/nacos"
printf '1\n\n\ny\n' | ./setup.sh
[[ -s service/java.home && ! -e jre && ! -e service/conf/mysql-ca.jks ]]
[[ $(stat -c %a service/java.home) == 600 ]]
pid=$(cat service/opskit.pid)
java_bin=$(cat service/java.home)/bin/java
if [[ $(readlink "/proc/$pid/exe") == */rosetta ]]; then
    # 翻译运行时 exe 指向 Rosetta，另核对传入的 Java 可执行文件路径。
    grep -Fzxq -- "$java_bin" "/proc/$pid/cmdline"
else
    [[ /proc/$pid/exe -ef $java_bin ]]
fi
if ./setup.sh </dev/null; then echo '重复安装未拦截' >&2; exit 1; fi
[[ $(stat -c %a initial-password) == 600 && $(stat -c %a service/conf/application.properties) == 600 ]]
for phase in publish restart; do
    if [[ $phase == restart ]]; then ./stop.sh; JAVA_HOME=/nonexistent ./start.sh; ./verify.sh; fi
    python3 - "$phase" <<'PY'
from pathlib import Path
import json,sys,time,urllib.request as req,urllib.parse as parse,urllib.error
op = req.build_opener(req.ProxyHandler({}))
token = None
def call(method, api, **params):
    body = parse.urlencode(params)
    url = 'http://127.0.0.1:8848/nacos/v3/' + api
    if method != 'POST':
        url += '?' + body
    headers = {'accessToken': token} if token else {}
    http = req.Request(url, body.encode() if method == 'POST' else None, headers, method=method)
    with op.open(http, timeout=8) as result:
        rsp = json.load(result)
    if rsp.get('code',0) != 0:
        raise ValueError(api, rsp['code'])
    return rsp.get('data',rsp)

# HTTP readiness 有时早于鉴权缓存，重启时按原密码限次复核。
for attempt in range(4):
    try:
        auth = call('POST','auth/user/login',username='nacos',password=Path('initial-password').read_text().strip())
        break
    except urllib.error.HTTPError as exc:
        if sys.argv[1]!='restart' or exc.code!=403 or attempt>=3:
            raise
        print('waiting for auth cache')
        time.sleep(6)
token = auth['accessToken']
key = dict(dataId='opskit.test',groupName='OPS')
if sys.argv[1]=='publish':
    call('POST','admin/cs/config',content='persist-test',**key)
for _ in range(25):
    try:
        if 'persist-test' in str(call('GET','client/cs/config',**key)):
            break
    except ValueError as exc:
        # 发布后配置可能尚未进入本地缓存，只等待明确的未找到状态。
        if exc.args != ('client/cs/config', 20004):
            raise
    time.sleep(1)
else:
    raise RuntimeError('配置内容或持久化错误')
instance = dict(serviceName='opskit-smoke',ip='127.0.0.1',port=12345,ephemeral='true')
call('POST','client/ns/instance',**instance)
for _ in range(20):
    entries = call('GET','client/ns/instance/list',serviceName='opskit-smoke')
    if any(i['port']==12345 for i in entries):
        break
    time.sleep(.5)
else:
    raise RuntimeError('未查询到已注册实例')
call('DELETE','client/ns/instance',**instance)
for _ in range(20):
    entries = call('GET','client/ns/instance/list',serviceName='opskit-smoke')
    if not any(i['port']==12345 for i in entries):
        break
    time.sleep(.5)
else:
    raise RuntimeError('注销后仍存在该实例')
print('PASS',sys.argv[1],'auth, configuration, register, discover, deregister')
PY
done
./stop.sh
echo "PASS $(uname -m)"
