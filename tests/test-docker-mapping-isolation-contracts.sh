#!/usr/bin/env bash
set -Eeuo pipefail
HERE=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$HERE/docker-mapping-fixture.sh"
source "$HERE/docker-mapping-assertions.sh"

isolation_never_attaches_second_network() {
    local dir calls rc=0
    dir=$(mktemp -d); calls=$dir/calls
    MAPPING_ASSERT_CASE=isolation MAPPING_PROFILE=profile
    mapping_fixture_docker() { printf '%s\n' "$*" >> "$calls"; }
    mapping_isolation_check() { return 0; }
    mapping_negative_apply fallback scenario "$dir" product || rc=$?
    if [[ -f $calls ]] && grep -q 'network connect' "$calls"; then rc=1; fi
    grep -Fqx $'isolation\tPASS' "$dir/isolation.tsv" || rc=1
    rm -rf "$dir"
    [[ $rc == 0 ]]
}

witness_counts_use_guard_nsenter() {
    grep -q 'nsenter -t.*-n iptables.*mapping-snapshot' "$HERE/docker-network-guard.sh"
}

tcp_dns_uses_registered_shared_netns() {
    local fixture_dir fixture_product fixture_tool rc=0
    fixture_dir=$(mktemp -d)
    fixture_product=$(printf '%064d' 1)
    fixture_tool=$(printf '%064d' 2)
    MP_RUN_ID=mtest MP_NETWORK_NAME=gm-mtest-m-net MPF_SCENARIO=mapping-fallback MPF_TOOLS_IMAGE=tools
    docker() { printf '%s\n' "$*" >> "$fixture_dir/direct-docker"; return 9; }
    mapping_fixture_state_load() { return 0; }
    resource_ledger_dir() { printf '%s\n' "$fixture_dir"; }
    resource_crosscheck() { return 0; }
    resource_verify_object() { printf '%s %s %s\n' "$1" "$2" "$4" >> "$fixture_dir/verified"; }
    mapping_fixture_create() { printf '%s\n' "$*" >> "$fixture_dir/created"; printf '%s\n' "$fixture_tool"; }
    resource_remove() { printf '%s %s\n' "$1" "$2" >> "$fixture_dir/removed"; }
    mapping_fixture_docker() {
        printf '%s\n' "$*" >> "$fixture_dir/docker"
        case "$1" in
            inspect)
                case "$3" in
                    '{{.Id}}') printf '%s\n' "$fixture_product" ;;
                    '{{.HostConfig.NetworkMode}}|{{.State.Running}}') printf 'gm-mtest-m-net|true\n' ;;
                    *) printf 'container:%s|10001:10001|true|tools|true|["ALL"]|["no-new-privileges"]\n' "$fixture_product" ;;
                esac ;;
            start) return 0 ;;
            exec) printf ';; communications error to 172.30.244.53#53: timed out\n;; no servers could be reached\n'; return 9 ;;
        esac
    }
    mapping_probe_egress "$fixture_product" gen1 dns-tcp > "$fixture_dir/output" || rc=$?
    [[ $rc == 0 ]] &&
        grep -Fq -- "--network container:$fixture_product" "$fixture_dir/created" &&
        grep -Fqx "container $fixture_tool tcp-dns" "$fixture_dir/verified" &&
        grep -Fqx "container $fixture_tool" "$fixture_dir/removed" &&
        grep -Fqx "exec $fixture_tool dig +time=1 +tries=1 +tcp @172.30.244.53 mtest-gen1.invalid A" "$fixture_dir/docker" &&
        [[ ! -e $fixture_dir/direct-docker ]] &&
        ! grep -Fq "exec $fixture_product " "$fixture_dir/docker"
    rc=$?
    rm -rf "$fixture_dir"
    [[ $rc == 0 ]]
}

paused_listener_fails_calibration() {
    MP_WITNESS_CALIBRATED=0
    mapping_receiver_witness_counts() { printf '0\n0\n0\n'; }
    mapping_receiver_probe() { return 0; }
    mapping_calibrate_witness profile >/dev/null 2>&1 && return 1
    [[ $MP_WITNESS_CALIBRATED == 0 ]]
}

missing_drop_key_fails() {
    local file profile
    file=$(mktemp); profile=$(mktemp)
    : > "$file"; printf 'schema_version\t1\n' > "$profile"
    ! mapping_count "$file" "$profile" dns-tcp >/dev/null 2>&1
    rm -f "$file" "$profile"
}

wrong_protocol_or_bridge_fails() {
    grep -q 'iface != br.*pr != proto' "$HERE/docker-mapping-fixture.sh"
}

receiver_growth_fails_isolation() {
    ! mapping_witness_growth $'0\n0\n0' $'1\n1\n0'
}

failed=0
for name in isolation_never_attaches_second_network witness_counts_use_guard_nsenter tcp_dns_uses_registered_shared_netns paused_listener_fails_calibration missing_drop_key_fails wrong_protocol_or_bridge_fails receiver_growth_fails_isolation; do
    rc=0; ( "$name" ) || rc=$?
    printf '%s EXIT=%s\n' "$name" "$rc"
    [[ $rc == 0 ]] || failed=1
done
exit "$failed"
