#!/usr/bin/env bash

MAPPING_PROBE_KEYS='ipam internal_peer uid_ports volume_owner dns proxy_tls upstream_tls connect_dial git_resolve bridge_drop input_drop witness_negative offline'
MAPPING_PROBE_FAILURE=80
MAPPING_PROBE_REJECT=1

mapping_probe_key_valid() {
    case " $MAPPING_PROBE_KEYS " in
        *" ${1:-} "*) return 0 ;;
        *) return 1 ;;
    esac
}

mapping_probe_accept() {
    local file=${1:-} key value seen='' count=0
    [[ -f $file && ! -L $file && -r $file ]] || return "$MAPPING_PROBE_REJECT"
    while IFS=$'\t' read -r key value extra; do
        [[ -n $key && $value == PASS && -z $extra ]] || return "$MAPPING_PROBE_REJECT"
        mapping_probe_key_valid "$key" || return "$MAPPING_PROBE_REJECT"
        case " $seen " in *" $key "*) return "$MAPPING_PROBE_REJECT" ;; esac
        seen+=" $key"
        count=$((count + 1))
    done < "$file"
    [[ $count == 13 ]] || return "$MAPPING_PROBE_REJECT"
    for key in $MAPPING_PROBE_KEYS; do case " $seen " in *" $key "*) ;; *) return "$MAPPING_PROBE_REJECT" ;; esac; done
    return 0
}

mapping_probe_run() {
    local profile=${1:-} product_image=${2:-} tools_image=${3:-} evidence=${4:-}
    local key rc=0 summary
    [[ $# == 4 && -n $profile && -n $product_image && -n $tools_image && -n $evidence ]] || return 2
    [[ ${IT_NETWORK_GUARD_READY:-} == 1 && -n ${MAPPING_ACK_GENERATION:-} ]] || return 77
    [[ ! -e $evidence || ( -d $evidence && ! -L $evidence ) ]] || return "$MAPPING_PROBE_FAILURE"
    mkdir -p "$evidence" || return "$MAPPING_PROBE_FAILURE"
    summary=$evidence/probe-summary.tsv
    [[ ! -e $summary ]] || return "$MAPPING_PROBE_FAILURE"
    [[ ! -e $summary.tmp && ! -L $summary.tmp ]] || return "$MAPPING_PROBE_FAILURE"
    ( set -C; : > "$summary.tmp" ) || return "$MAPPING_PROBE_FAILURE"
    for key in $MAPPING_PROBE_KEYS; do
        "mapping_probe_check_$key" "$profile" "$product_image" "$tools_image" "$evidence" || rc=$?
        if (( rc != 0 )); then
            rm -f "$summary.tmp"
            (( rc == MAPPING_PROBE_FAILURE )) && return "$MAPPING_PROBE_FAILURE"
            return "$MAPPING_PROBE_REJECT"
        fi
        printf '%s\tPASS\n' "$key" >> "$summary.tmp" || { rm -f "$summary.tmp"; return "$MAPPING_PROBE_FAILURE"; }
    done
    mv "$summary.tmp" "$summary" || return "$MAPPING_PROBE_FAILURE"
    mapping_probe_accept "$summary"
}

mapping_probe_check_ipam() { mapping_network_id_load >/dev/null; }
mapping_probe_check_internal_peer() {
    local peer attachment response rc=0 evidence=${4:-} log exit_file
    [[ -n ${MP_U:-} && -n ${MP_P:-} && -n ${MP_NETWORK_NAME:-} ]] || return "$MAPPING_PROBE_FAILURE"
    peer=$(mapping_probe_container) || return "$MAPPING_PROBE_FAILURE"
    attachment=$(mapping_fixture_docker inspect -f '{{range $name,$net := .NetworkSettings.Networks}}{{$name}} {{$net.IPAddress}}{{end}}' "$peer") || return "$MAPPING_PROBE_FAILURE"
    [[ $attachment == "$MP_NETWORK_NAME $MP_P" ]] || return "$MAPPING_PROBE_FAILURE"
    [[ -d $evidence && ! -L $evidence ]] || return "$MAPPING_PROBE_FAILURE"
    log=$evidence/internal-peer.raw.log
    exit_file=$evidence/internal-peer.raw.exit
    [[ ! -e $log && ! -L $log && ! -e $exit_file && ! -L $exit_file ]] || return "$MAPPING_PROBE_FAILURE"
    ( set -C; mapping_fixture_docker exec "$peer" curl --silent --show-error --fail \
        --connect-timeout 2 --max-time 10 --noproxy '*' \
        --resolve "$MAPPING_UPSTREAM_HOST:443:$MP_U" --cacert "$MAPPING_CLIENT_UPSTREAM_CA" \
        "https://$MAPPING_UPSTREAM_HOST/health.txt" > "$log" 2>&1 ) || rc=$?
    ( set -C; printf '%s\n' "$rc" > "$exit_file" ) || return "$MAPPING_PROBE_FAILURE"
    (( rc == 0 )) || return "$MAPPING_PROBE_FAILURE"
    response=$(cat "$log") || return "$MAPPING_PROBE_FAILURE"
    [[ $response == "$MAPPING_UPSTREAM_HEALTH" ]] || return "$MAPPING_PROBE_FAILURE"
}
# 核对监听 inode 的进程实际 UID，并保存三项原始探测结果。
mapping_probe_check_uid_ports() {
    local evidence=${4:-} log exit_file upstream dns rc=0 output script
    [[ -d $evidence && ! -L $evidence ]] || return "$MAPPING_PROBE_FAILURE"
    upstream=$(mapping_upstream_container) || return "$MAPPING_PROBE_FAILURE"
    dns=$(mapping_dns_container) || return "$MAPPING_PROBE_FAILURE"
    log=$evidence/uid-ports.raw.log
    exit_file=$evidence/uid-ports.raw.exit
    [[ ! -e $log && ! -L $log && ! -e $exit_file && ! -L $exit_file ]] || return "$MAPPING_PROBE_FAILURE"
    script=$(cat <<'UID_SOCKET'
protocol=$1 port=$2
case "$protocol" in tcp) table=/proc/net/tcp; state=0A ;; udp) table=/proc/net/udp; state=07 ;; *) exit 80 ;; esac
[ -r "$table" ] || exit 80
inodes=$(awk -v port="$(printf '%04X' "$port")" -v state="$state" 'NR > 1 && $2 ~ (":" port "$") && $4 == state {print $10}' "$table") || exit 80
[ -n "$inodes" ] || exit 80
for path in /proc/[0-9]*; do
    [ -r "$path/status" ] || continue
    uid=$(awk '$1 == "Uid:" {print $2, $3, $4, $5}' "$path/status") || exit 80
    [ "$uid" = '10001 10001 10001 10001' ] || continue
    for fd in "$path"/fd/*; do
        socket=$(readlink "$fd" 2>/dev/null) || continue
        for inode in $inodes; do
            if [ "$socket" = "socket:[$inode]" ]; then
                printf '10001 %s %s\n' "$protocol" "$port"
                exit 0
            fi
        done
    done
done
exit 80
UID_SOCKET
    ) || return "$MAPPING_PROBE_FAILURE"
    ( set -C
        mapping_fixture_docker exec "$upstream" sh -c "$script" sh tcp 443 &&
            mapping_fixture_docker exec "$dns" sh -c "$script" sh udp 53 &&
            mapping_fixture_docker exec "$dns" sh -c "$script" sh tcp 53
    ) > "$log" 2>&1 || rc=$?
    if (( rc == 0 )); then
        output=$(cat "$log") || rc=$MAPPING_PROBE_FAILURE
        [[ $output == $'10001 tcp 443\n10001 udp 53\n10001 tcp 53' ]] || rc=$MAPPING_PROBE_FAILURE
    fi
    ( set -C; printf '%s\n' "$rc" > "$exit_file" ) || return "$MAPPING_PROBE_FAILURE"
    (( rc == 0 )) || return "$MAPPING_PROBE_FAILURE"
    return 0
}
mapping_probe_check_volume_owner() { mapping_evidence_volume_verify "$3"; }
mapping_probe_check_dns() { return "$MAPPING_PROBE_FAILURE"; }
mapping_probe_check_proxy_tls() { return "$MAPPING_PROBE_FAILURE"; }
mapping_probe_check_upstream_tls() { return "$MAPPING_PROBE_FAILURE"; }
mapping_probe_check_connect_dial() { return "$MAPPING_PROBE_FAILURE"; }
mapping_probe_check_git_resolve() { return "$MAPPING_PROBE_FAILURE"; }
mapping_probe_check_bridge_drop() { return "$MAPPING_PROBE_FAILURE"; }
mapping_probe_check_input_drop() { return "$MAPPING_PROBE_FAILURE"; }
mapping_probe_check_witness_negative() { return "$MAPPING_PROBE_FAILURE"; }
mapping_probe_check_offline() { return "$MAPPING_PROBE_FAILURE"; }
