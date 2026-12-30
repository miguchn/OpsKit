# 本机加载，集群预检时也通过 SSH 标准输入发送。只读检查，不安装或修改 Java。
check_java() {
    local need_keytool=$1 search_path=${2:-$PATH} exe settings key equal value
    local arch machine major= version= bits= home= java_arch=
    if [[ -n ${JAVA_HOME:-} ]]; then
        exe=${JAVA_HOME%/}/bin/java
    else
        exe=$(PATH="$search_path" type -P java) || exe=
    fi
    if [[ $exe != /* || ! -f $exe || ! -x $exe ]]; then
        echo "找不到可执行的 Java 21。请检查部署账号的 JAVA_HOME 和 PATH。" >&2
        return 1
    fi
    # 与 start.sh 一样隔离环境，避免用户级 JVM 参数改变检测结果。
    settings=$(env -i PATH=/usr/bin:/bin HOME="$HOME" LANG=C.UTF-8 \
        "$exe" -XshowSettings:properties -version </dev/null 2>&1) || {
        echo "无法运行 $exe，请检查架构、动态库和执行权限。" >&2
        return 1
    }
    while read -r key equal value; do
        [[ $equal == = ]] || continue
        case $key in
            java.home) home=$value ;;
            java.version) version=$value ;;
            java.specification.version) major=$value ;;
            os.arch) java_arch=$value ;;
            sun.arch.data.model) bits=$value ;;
        esac
    done <<< "$settings"
    if [[ ! $major =~ ^[1-9][0-9]{1,2}$ ]] || (( major < 21 )); then
        echo "需要 Java 21 或更高版本，当前版本 ${version:-未知}，请检查 $exe。" >&2
        return 1
    fi
    machine=$(uname -m) || return 1
    case $machine:$java_arch:$bits in
        x86_64:amd64:64|x86_64:x86_64:64) arch=x86_64 ;;
        aarch64:aarch64:64|aarch64:arm64:64|arm64:aarch64:64|arm64:arm64:64) arch=aarch64 ;;
        *) echo "需要与本机 $machine 匹配的 64 位 Java，检测到 ${java_arch:-未知} / ${bits:-未知} 位。" >&2; return 1 ;;
    esac
    if [[ $home != /* || ! -f $home/bin/java || ! -x $home/bin/java ]]; then
        echo "Java 运行目录无效，请核对 $exe 的 java.home。" >&2
        return 1
    fi
    if [[ $need_keytool == yes ]] && ! env -i PATH=/usr/bin:/bin HOME="$HOME" \
            "$home/bin/keytool" -help </dev/null >/dev/null 2>&1; then
        echo "导入 MySQL CA 需要可用的 $home/bin/keytool。" >&2
        return 1
    fi
    JAVA_DIR=$home
    echo "Java ${version:-$major}，$arch，$JAVA_DIR"
    if (( major > 21 )); then echo "已验证的基线为 Java 21，请另行核验当前版本兼容性。" >&2; fi
}
