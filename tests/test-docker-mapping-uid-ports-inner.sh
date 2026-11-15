#!/usr/bin/env bash
set -Eeuo pipefail
HERE=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
source "$HERE/docker-mapping-probe.sh"
MP_U=140.82.112.11
MP_D=140.82.112.13

# 提供容器名，保留探针对三次执行的真实调度。
mapping_upstream_container() { printf 'upstream\n'; }
mapping_dns_container() { printf 'dns\n'; }

# 生成可供真实内层脚本遍历的受控 proc 表与 fd 链接。
prepare_socket() {
    local root=$1 protocol=$2 address=$3 port=$4 state=$5 uid=$6 inode=$7
    local pid=$inode
    mkdir -p "$root/net" "$root/$pid/fd"
    printf '  sl  local_address rem_address st tx_queue rx_queue tr tm->when retrnsmt uid timeout inode\n' > "$root/net/$protocol"
    printf '   0: %s:%s 00000000:0000 %s 00000000:00000000 00:00000000 00000000 %s 0 %s\n' "$address" "$port" "$state" "$uid" "$inode" >> "$root/net/$protocol"
    printf 'Name:\tfixture\nUid:\t%s\t%s\t%s\t%s\n' "$uid" "$uid" "$uid" "$uid" > "$root/$pid/status"
    ln -s "socket:[$inode]" "$root/$pid/fd/7"
}

# 在 Linux sh 中执行原样内层探针，而不是伪造 Docker 输出。
mapping_fixture_docker() {
    [[ $1 == exec && $3 == sh && $4 == -c && $6 == sh ]] || return 98
    local root=$WORK/$CASE_NAME/$2
    local script=${5//\/proc\//$root/}
    sh -c "$script" sh "$7" "$8" "$9"
}

# 核查拒绝 loopback、错误地址和状态，且保留完整可追溯输出。
check_case() {
    local name=$1 address=$2 state=$3 expected=$4 dns_address=${5:-00000000} rc=0
    local root=$WORK/$name
    CASE_NAME=$name
    mkdir -p "$root/evidence"
    prepare_socket "$root/upstream" tcp "$address" 01BB "$state" 10001 12345
    prepare_socket "$root/dns" udp "$dns_address" 0035 07 10001 23456
    prepare_socket "$root/dns" tcp "$dns_address" 0035 0A 10001 34567
    case "$name" in
        wrong-socket-inode)
            rm "$root/upstream/12345/fd/7"
            ln -s 'socket:[99999]' "$root/upstream/12345/fd/7"
            ;;
        wrong-process-uid)
            printf 'Name:\tfixture\nUid:\t10002\t10002\t10002\t10002\n' > "$root/upstream/12345/status"
            ;;
    esac
    mapping_probe_check_uid_ports profile product tools "$root/evidence" || rc=$?
    printf '%s EXPECT=%s ACTUAL=%s\n' "$name" "$expected" "$rc"
    [[ $rc == "$expected" ]] || { cat "$root/evidence/uid-ports.raw.log" "$root/upstream/net/tcp"; return 1; }
    [[ -f $root/evidence/uid-ports.raw.exit ]] || return 1
    if [[ $expected == 0 ]]; then
        [[ $(cat "$root/evidence/uid-ports.raw.log") == *"inode=12345 pid=12345 uid=10001,10001,10001,10001 fd=7 address=$address:01BB state=0A"* ]] || return 1
        [[ $(cat "$root/evidence/uid-ports.raw.log") == *"inode=23456 pid=23456 uid=10001,10001,10001,10001 fd=7 address=$dns_address:0035 state=07"* ]] || return 1
        [[ $(cat "$root/evidence/uid-ports.raw.exit") == 0 ]] || return 1
    else
        [[ $(cat "$root/evidence/uid-ports.raw.exit") == 80 ]] || return 1
    fi
}

check_case wildcard 00000000 0A 0
check_case frozen-u 0B70528C 0A 0
check_case frozen-d 00000000 0A 0 0D70528C
check_case loopback 0100007F 0A 80
check_case dns-loopback 00000000 0A 80 0100007F
check_case foreign 0201A8C0 0A 80
check_case wrong-state 00000000 01 80
check_case wrong-socket-inode 00000000 0A 80
check_case wrong-process-uid 00000000 0A 80
