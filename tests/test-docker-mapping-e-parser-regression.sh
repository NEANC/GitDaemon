#!/usr/bin/env bash
set -Eeuo pipefail
HERE=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$HERE/docker-network-guard.sh"
source "$HERE/docker-network-fixture.sh"
source "$HERE/docker-mapping-assertions.sh"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

profile_write() {
    printf 'schema_version\t1\nrun_id\tmtest\ncidr\t140.82.112.0/24\ngateway\t140.82.112.1\nP\t140.82.112.10\nU\t140.82.112.11\nX\t140.82.112.12\nD\t140.82.112.13\nN\t140.82.112.14\nnetwork_name\tgm-mtest-m-net\nbridge\tmmtest\n' > "$WORK/profile"
}

snapshot_write() {
    local file=$1 target=$2 value=$3 other=${4:-} other_value=${5:-0} key spec proto port dest count
    : > "$file"
    for key in $MAPPING_WITNESS_KEYS; do
        spec=$(mapping_witness_spec "$key")
        IFS=$'\t' read -r proto port dest <<< "$spec"
        count=0
        [[ $key != "$target" ]] || count=$value
        [[ $key != "$other" ]] || count=$other_value
        printf '[%s:0] -A MEmtest -i mmtest -s 140.82.112.10/32 -d %s/32 -p %s --dport %s -m comment --comment "mtest-%s" -j DROP\n' "$count" "$dest" "$proto" "$port" "$key" >> "$file"
    done
}

witness_write() {
    local file=$1 target=$2 value=$3 port count
    : > "$file"
    for port in 19419 19420 udp tcp; do
        count=0
        [[ $port != "$target" ]] || count=$value
        case "$port" in
            udp|tcp) printf '%s 0 RETURN %s -- * * 0.0.0.0/0 0.0.0.0/0 %s dpt:53\n' "$count" "$port" "$port" >> "$file" ;;
            *) printf '%s 0 RETURN tcp -- * * 0.0.0.0/0 0.0.0.0/0 tcp dpt:%s\n' "$count" "$port" >> "$file" ;;
        esac
    done
}

receiver_growth_case() (
    local key=$1 receiver=$2 before=$WORK/receiver-$1-before after=$WORK/receiver-$1-after cb ca wb wa
    snapshot_write "$before.rules" "$key" 0
    snapshot_write "$after.rules" "$key" 1
    witness_write "$before.witness" "$receiver" 0
    witness_write "$after.witness" "$receiver" 1
    cb=$(mapping_count "$before.rules" "$WORK/profile" "$key") || return 1
    ca=$(mapping_count "$after.rules" "$WORK/profile" "$key") || return 1
    wb=$(mapping_witness "$before.witness") || return 1
    wa=$(mapping_witness "$after.witness") || return 1
    [[ $cb == 0 && $ca == 1 && $wb != "$wa" ]] || return 1
    mapping_witness_growth "$wb" "$wa" "$key"
)

# 验证目标规则新增但仅其他接收键增长时，真实见证增长判定拒绝该目标。
receiver_wrong_growth_case() (
    local key=$1 other=$2 receiver=$3 before=$WORK/wrong-$1-before after=$WORK/wrong-$1-after cb ca wb wa
    snapshot_write "$before.rules" "$key" 0
    snapshot_write "$after.rules" "$key" 1
    witness_write "$before.witness" "$receiver" 0
    witness_write "$after.witness" "$receiver" 1
    cb=$(mapping_count "$before.rules" "$WORK/profile" "$key") || return 1
    ca=$(mapping_count "$after.rules" "$WORK/profile" "$key") || return 1
    wb=$(mapping_witness "$before.witness") || return 1
    wa=$(mapping_witness "$after.witness") || return 1
    [[ $cb == 0 && $ca == 1 && $wb != "$wa" ]] || return 1
    mapping_witness_growth "$wb" "$wa" "$other" || return 1
    ! mapping_witness_growth "$wb" "$wa" "$key"
)

shared_target_case() (
    local before=$WORK/shared-target-before after=$WORK/shared-target-after wb wa cb ca hb ha
    snapshot_write "$before.rules" cross-network 0 host-published 0
    snapshot_write "$after.rules" cross-network 1 host-published 1
    witness_write "$before.witness" none 0
    witness_write "$after.witness" none 0
    wb=$(mapping_witness "$before.witness") || return 1
    wa=$(mapping_witness "$after.witness") || return 1
    [[ $wb == "$wa" ]] || return 1
    cb=$(mapping_count "$before.rules" "$WORK/profile" cross-network) || return 1
    ca=$(mapping_count "$after.rules" "$WORK/profile" cross-network) || return 1
    hb=$(mapping_count "$before.rules" "$WORK/profile" host-published) || return 1
    ha=$(mapping_count "$after.rules" "$WORK/profile" host-published) || return 1
    [[ $cb == 0 && $ca == 1 && $hb == 0 && $ha == 1 ]]
)

isolation_case() (
    local mode=$1 target=$2 expected=$3 before=$WORK/$1-before after=$WORK/$1-after cb ca wb wa
    snapshot_write "$before.rules" "$target" 0
    snapshot_write "$after.rules" "$target" 1
    if [[ $target == host-published || $target == cross-network ]]; then
        witness_write "$before.witness" none 0
        witness_write "$after.witness" none 0
    else
        witness_write "$before.witness" "$target" 0
        witness_write "$after.witness" "$target" 1
    fi
    cb=$(mapping_count "$before.rules" "$WORK/profile" cross-network) || return 1
    ca=$(mapping_count "$after.rules" "$WORK/profile" cross-network) || return 1
    wb=$(mapping_witness "$before.witness") || return 1
    wa=$(mapping_witness "$after.witness") || return 1
    if [[ $expected == 0 ]]; then
        [[ $cb == 0 && $ca == 1 && $wb == "$wa" ]]
    elif [[ $target == host-published ]]; then
        ca=$(mapping_count "$after.rules" "$WORK/profile" "$target") || return 1
        [[ $cb == 0 && $wb == "$wa" && $ca == 1 ]]
    else
        [[ $cb == "$ca" && $wb != "$wa" ]] || return 1
        case "$target" in
            19419) mapping_witness_growth "$wb" "$wa" cross-network ;;
            19420) mapping_witness_growth "$wb" "$wa" host-input ;;
            udp) mapping_witness_growth "$wb" "$wa" dns-udp ;;
            tcp) mapping_witness_growth "$wb" "$wa" dns-tcp ;;
        esac
    fi
)

dns_tcp_case() (
    local response=$1 expected=$2 rc=0
    local -a removed=()
    MP_RUN_ID=mtest MP_NETWORK_NAME=gm-mtest-m-net MPF_SCENARIO=mapping-fallback MPF_TOOLS_IMAGE=tools
    mapping_fixture_state_load() { return 0; }
    resource_ledger_dir() { printf '%s\n' "$WORK"; }
    resource_crosscheck() { return 0; }
    resource_verify_object() { return 0; }
    mapping_fixture_create() { printf '%064d\n' 2; }
    resource_remove() { removed+=("$1:$2"); }
    mapping_fixture_docker() {
        case "$1" in
            inspect)
                if [[ $* == *'{{.Id}}'* ]]; then printf '%064d\n' 1
                elif [[ $* == *'{{.HostConfig.NetworkMode}}|{{.State.Running}}'* ]]; then printf 'gm-mtest-m-net|true\n'
                else printf 'container:%064d|10001:10001|true|tools|true|["ALL"]|["no-new-privileges"]\n' 1; fi ;;
            start) return 0 ;;
            exec)
                printf '%s\n' "$response"
                return 9 ;;
        esac
    }
    mapping_probe_egress product gen1 dns-tcp >/dev/null || rc=$?
    [[ $rc == "$expected" && ${#removed[@]} == 1 && ${removed[0]} == "container:$(printf '%064d' 2)" ]]
)

dns_tcp_remove_failure_case() (
    local response=$1 fixture_tool fixture_product rc=0 ledger
    fixture_tool=$(printf '%064d' 2)
    fixture_product=$(printf '%064d' 1)
    ledger=$WORK/remove-failure-$(printf '%s' "$response" | sha256sum | cut -d' ' -f1)
    mkdir -p "$ledger"
    RESOURCE_LEDGER_DIR=$ledger RESOURCE_RUN=mtest
    MP_RUN_ID=mtest MP_NETWORK_NAME=gm-mtest-m-net MPF_SCENARIO=mapping-fallback MPF_TOOLS_IMAGE=tools
    mapping_fixture_state_load() { return 0; }
    resource_docker() {
        case "$1" in
            ps)
                printf '%s\n' "$fixture_product"
                [[ ! -f $ledger/objects/2-container.json ]] || printf '%s\n' "$fixture_tool" ;;
            network|volume) return 0 ;;
            inspect)
                if [[ ${2:-} == -f ]]; then
                    case "$3" in
                        '{{.Id}}') printf '%s\n' "$4" ;;
                        *'.Config.Labels'*)
                            if [[ $4 == "$fixture_product" ]]; then printf 'mtest\tmapping-fallback\tproduct\n'
                            else printf 'mtest\tmapping-fallback\ttcp-dns\n'; fi ;;
                        *) return 2 ;;
                    esac
                else printf '{"Id":"%s"}\n' "$2"; fi ;;
            rm) printf '%s\n' "$3" >> "$ledger/delete-attempts"; return 9 ;;
            *) return 2 ;;
        esac
    }
    mapping_fixture_create() {
        resource_register container "$fixture_tool" mapping-fallback tcp-dns || return 2
        printf '%s\n' "$fixture_tool"
    }
    mapping_fixture_docker() {
        case "$1" in
            inspect)
                if [[ $* == *'{{.Id}}'* ]]; then printf '%s\n' "$fixture_product"
                elif [[ $* == *'{{.HostConfig.NetworkMode}}|{{.State.Running}}'* ]]; then printf 'gm-mtest-m-net|true\n'
                else printf 'container:%s|10001:10001|true|tools|true|["ALL"]|["no-new-privileges"]\n' "$fixture_product"; fi ;;
            start) return 0 ;;
            exec) printf '%s\n' "$response"; return 9 ;;
            *) return 2 ;;
        esac
    }
    resource_register container "$fixture_product" mapping-fallback product || return 1
    mapping_probe_egress product gen1 dns-tcp >/dev/null || rc=$?
    [[ $rc == 80 && $(cat "$ledger/delete-attempts") == "$fixture_tool" ]] || return 1
    resource_crosscheck "$ledger" || return 1
    [[ -n ${RESOURCE_LEDGER_ACTIVE["container|$fixture_product"]:-} && -n ${RESOURCE_LEDGER_ACTIVE["container|$fixture_tool"]:-} && -z ${RESOURCE_LEDGER_REMOVED["container|$fixture_tool"]:-} ]]
)

profile_write
failed=0
for row in 'healthy cross-network 0' 'shared-other host-published 1' 'receiver-cross 19419 1' 'receiver-input 19420 1' 'receiver-udp udp 1' 'receiver-tcp tcp 1'; do
    read -r mode target expected <<< "$row"
    isolation_case "$mode" "$target" "$expected" || { printf 'FAIL %s\n' "$mode"; failed=1; }
done
for row in 'cross-network 19419' 'host-published 19419' 'host-input 19420' 'dns-udp udp' 'dns-tcp tcp'; do
    read -r key receiver <<< "$row"
    receiver_growth_case "$key" "$receiver" || { printf 'FAIL receiver-%s\n' "$key"; failed=1; }
done
for row in 'cross-network host-input 19420' 'host-published dns-udp udp' 'host-input cross-network 19419' 'dns-udp dns-tcp tcp' 'dns-tcp host-input 19420'; do
    read -r key other receiver <<< "$row"
    receiver_wrong_growth_case "$key" "$other" "$receiver" || { printf 'FAIL receiver-wrong-%s-from-%s\n' "$key" "$other"; failed=1; }
done
for key in cross-network host-published host-input dns-udp dns-tcp; do
    for other in cross-network host-input dns-udp dns-tcp; do
        case "$key:$other" in
            cross-network:cross-network|host-published:cross-network|host-input:host-input|dns-udp:dns-udp|dns-tcp:dns-tcp) continue ;;
        esac
        case "$other" in
            cross-network) receiver=19419 ;;
            host-input) receiver=19420 ;;
            dns-udp) receiver=udp ;;
            dns-tcp) receiver=tcp ;;
        esac
        receiver_wrong_growth_case "$key" "$other" "$receiver" || { printf 'FAIL other-target-only-%s-from-%s\n' "$key" "$other"; failed=1; }
    done
done
shared_target_case || { printf 'FAIL shared-target\n'; failed=1; }
dns_tcp_case $';; communications error to 172.30.244.53#53: timed out\n;; no servers could be reached\n;; ->>HEADER<<- opcode: QUERY, status: SERVFAIL, id: 10' 80 || { printf 'FAIL dns-tcp-mixed-error\n'; failed=1; }
dns_tcp_case $';; communications error to 172.30.244.53#53: timed out\n;; no servers could be reached' 0 || { printf 'FAIL dns-tcp-timeout\n'; failed=1; }
dns_tcp_remove_failure_case $';; communications error to 172.30.244.53#53: timed out\n;; no servers could be reached' || { printf 'FAIL dns-tcp-remove-timeout\n'; failed=1; }
dns_tcp_remove_failure_case $';; communications error to 172.30.244.53#53: timed out\n;; no servers could be reached\n;; ->>HEADER<<- opcode: QUERY, status: SERVFAIL, id: 10' || { printf 'FAIL dns-tcp-remove-mixed\n'; failed=1; }
exit "$failed"
