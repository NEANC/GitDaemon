#!/usr/bin/env bash
set -Eeuo pipefail
HERE=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
source "$HERE/docker-mapping-probe.sh"
MP_U=140.82.112.11
MP_D=140.82.112.13

# 返回测试专用的上游容器名。
mapping_upstream_container() { printf 'gm-mtest-upstream\n'; }
# 返回测试专用的 DNS 容器名。
mapping_dns_container() { printf 'gm-mtest-dns\n'; }

# 替代 Docker 外部命令，保留被测探针的命令和证据校验。
mapping_fixture_docker() {
    printf '%s %s %s %s\n' "$1" "$2" "$7" "$8" >> "$WORK/docker.calls"
    [[ $1 == exec && $3 == sh && $4 == -c && $6 == sh ]] || return 98
    [[ $5 == *'/proc/net/tcp'* && $5 == *'/proc/net/udp'* && $5 == *'/proc/[0-9]*'* && $5 == *'/fd/*'* && $5 == *'/status'* && $5 == *'10001 10001 10001 10001'* && $5 == *'socket:[$inode]'* ]] || return 98
    case "$2:$7:$8" in
        gm-mtest-upstream:tcp:443) [[ ${CASE_MODE:-} != upstream-error ]] || return 42; printf '%s\n' "$UPSTREAM_RESULT" ;;
        gm-mtest-dns:udp:53) [[ ${CASE_MODE:-} != dns-error ]] || return 42; printf '%s\n' "$DNS_RESULT" ;;
        gm-mtest-dns:tcp:53) [[ ${CASE_MODE:-} != dns-error ]] || return 42; printf '%s\n' "$DNS_TCP_RESULT" ;;
        *) return 98 ;;
    esac
}

# 验证单例的返回码与成功时的三项原始证据。
check_case() {
    local name=$1 expected=$2 rc=0
    export CASE_MODE=$name
    UPSTREAM_RESULT='10001 tcp 443 inode=12345 pid=123 uid=10001,10001,10001,10001 fd=7 address=00000000:01BB state=0A'
    DNS_RESULT='10001 udp 53 inode=23456 pid=234 uid=10001,10001,10001,10001 fd=8 address=00000000:0035 state=07'
    DNS_TCP_RESULT='10001 tcp 53 inode=34567 pid=345 uid=10001,10001,10001,10001 fd=9 address=00000000:0035 state=0A'
    case "$name" in
        root-listener) UPSTREAM_RESULT='0 tcp 443' ;;
        wrong-port) DNS_TCP_RESULT='10001 tcp 5353' ;;
        missing-evidence) DNS_RESULT='' ;;
        duplicate-evidence) DNS_TCP_RESULT='10001 udp 53' ;;
        extra-evidence) DNS_TCP_RESULT=$'10001 tcp 53\n10001 tcp 53' ;;
    esac
    mkdir -p "$WORK/$name"
    if [[ $name == preexisting-evidence ]]; then printf 'previous\n' > "$WORK/$name/uid-ports.raw.log"; fi
    mapping_probe_check_uid_ports profile product tools "$WORK/$name" || rc=$?
    printf '%s EXPECT=%s ACTUAL=%s\n' "$name" "$expected" "$rc"
    [[ $rc == "$expected" ]] || return 1
    if [[ $name == success ]]; then
        [[ $(cat "$WORK/$name/uid-ports.raw.log") == "$UPSTREAM_RESULT"$'\n'"$DNS_RESULT"$'\n'"$DNS_TCP_RESULT" ]] || { printf 'BAD_LOG=%q\n' "$(cat "$WORK/$name/uid-ports.raw.log")"; return 1; }
        [[ $(cat "$WORK/$name/uid-ports.raw.exit") == 0 ]] || { printf 'BAD_EXIT\n'; return 1; }
        [[ $(grep -c '^exec ' "$WORK/docker.calls") == 3 ]] || { printf 'BAD_CALLS=%s\n' "$(cat "$WORK/docker.calls")"; return 1; }
    elif [[ $name == preexisting-evidence ]]; then
        [[ $(cat "$WORK/$name/uid-ports.raw.log") == previous && ! -e $WORK/$name/uid-ports.raw.exit ]] || return 1
    else
        [[ -f $WORK/$name/uid-ports.raw.exit && $(cat "$WORK/$name/uid-ports.raw.exit") != 0 ]] || return 1
    fi
    return 0
}

failed=0
for spec in success:0 root-listener:80 wrong-port:80 missing-evidence:80 duplicate-evidence:80 extra-evidence:80 upstream-error:80 dns-error:80 preexisting-evidence:80; do
    check_case "${spec%:*}" "${spec#*:}" || failed=1
done
exit "$failed"
