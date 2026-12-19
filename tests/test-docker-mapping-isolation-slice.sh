#!/usr/bin/env bash
set -Eeuo pipefail
HERE=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$HERE/docker-network-guard.sh"
source "$HERE/docker-network-fixture.sh"
source "$HERE/docker-mapping-assertions.sh"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

profile_write() {
    printf 'schema_version\t1\nrun_id\tmtest\ncidr\t140.82.112.0/24\ngateway\t140.82.112.1\nP\t140.82.112.10\nU\t140.82.112.11\nX\t140.82.112.12\nD\t140.82.112.13\nN\t140.82.112.14\nnetwork_name\tgm-mtest-m-net\nbridge\tmmtest\n' > "$1"
}

snapshot_write() {
    local file=$1 count=$2 key proto port dest
    : > "$file"
    for key in $MAPPING_WITNESS_KEYS; do
        IFS=$'\t' read -r proto port dest <<< "$(mapping_witness_spec "$key")"
        printf '[%s:0] -A MEmtest -i mmtest -s 140.82.112.10/32 -d %s/32 -p %s --dport %s -m comment --comment "mtest-%s" -j DROP\n' "$count" "$dest" "$proto" "$port" "$key" >> "$file"
    done
}

witness_write() {
    printf '0 0 RETURN tcp -- * * 0.0.0.0/0 0.0.0.0/0 tcp dpt:19419\n0 0 RETURN tcp -- * * 0.0.0.0/0 0.0.0.0/0 tcp dpt:19420\n0 0 RETURN udp -- * * 0.0.0.0/0 0.0.0.0/0 udp dpt:53\n0 0 RETURN tcp -- * * 0.0.0.0/0 0.0.0.0/0 tcp dpt:53\n' > "$1"
}

guard_readonly_snapshot() (
    E=$WORK/guard RUN=mtest seq=7
    mkdir -p "$E"
    iptables-save() { printf 'rules\n'; }
    guard_mapping_witness_identity() { printf '123\n'; }
    nsenter() { [[ $* == '-t 123 -n iptables -t raw -nvxL MSmtest' ]] && witness_write /dev/stdout; }
    guard_mapping_snapshot "$seq" g1 net-one digest cross-network || return 1
    [[ $(cat "$E/mapping-snapshot-$seq.rules") == rules ]] || return 1
    mapping_witness "$E/mapping-snapshot-$seq.witness" > /dev/null
    nsenter() { return 42; }
    rc=0; guard_mapping_snapshot 8 g1 net-one digest cross-network || rc=$?
    [[ $rc == 80 ]]
)

receiver_counts_request_guard_snapshot() (
    local root=$WORK/receiver-run counts
    mkdir -p "$root/control"
    IT_CONTROL_DIR=$root/control MAPPING_ASSERT_GENERATION=g1 MP_NETWORK_ID=net-one
    mapping_profile_load "$WORK/profile.tsv"
    mapping_control_request() {
        [[ $1 == mapping-snapshot && $2 == g1 && $3 == net-one && $4 == "$MP_PROFILE_SHA256" && $5 == dns-udp ]] || return 65
        CONTROL_SEQ=$(($(cat "$root/calls" 2>/dev/null || printf 0) + 1))
        printf '%s\n' "$CONTROL_SEQ" > "$root/calls"
        witness_write "$root/mapping-snapshot-$CONTROL_SEQ.witness"
    }
    counts=$(mapping_receiver_witness_counts dns-udp) || return 1
    [[ $counts == $'0\n0\n0\n0' && $(cat "$root/calls") == 1 ]] || return 1
    mapping_control_request() { return 80; }
    ! mapping_receiver_witness_counts dns-udp
)

scenario_calibrates_real_witness() (
    MAPPING_PROFILE=$WORK/profile.tsv MAPPING_ASSERT_GENERATION=g1
    MAPPING_ASSERT_CASE=isolation
    mapping_proxy_calibrate() { return 0; }
    # 每次探测只增加对应的见证计数。
    local cross=0 input=0 udp=0 tcp=0
    mapping_receiver_witness_counts() { printf '%s\n' "$cross" "$input" "$udp" "$tcp"; }
    mapping_receiver_probe() {
        case "$1" in
            cross-network|host-published) cross=$((cross + 1)) ;;
            host-input) input=$((input + 1)) ;;
            dns-udp) udp=$((udp + 1)) ;;
            dns-tcp) tcp=$((tcp + 1)) ;;
        esac
    }
    mapping_scenario_calibrate fallback mapping-fallback "$WORK" || return 1
    [[ $MP_WITNESS_CALIBRATED == 1 && $MAPPING_ASSERT_CALIBRATED_GENERATION == g1 ]] || return 1
    mapping_receiver_probe() { return 0; }
    if mapping_scenario_calibrate fallback mapping-fallback "$WORK"; then return 1; fi
    [[ $MP_WITNESS_CALIBRATED == 0 && -z $MAPPING_ASSERT_CALIBRATED_GENERATION ]]
)

isolation_uses_bound_request_and_run_root() (
    local root=$WORK/run case_dir=$WORK/case request_count=0 key rc
    mkdir -p "$root/control" "$case_dir"
    IT_CONTROL_DIR=$root/control IT_EVIDENCE_DIR=$case_dir
    mapping_profile_load "$WORK/profile.tsv"
    MP_NETWORK_ID=net-one MP_WITNESS_CALIBRATED=1 MAPPING_ASSERT_GENERATION=g1 MAPPING_ASSERT_CALIBRATED_GENERATION=g1
    MAPPING_ASSERT_TARGET=cross-network MPF_SCENARIO=mapping-fallback-isolation
    local expected_id probe_result=0 received=0 paused=0 E=$root RUN=mtest
    expected_id=$(printf '%064d' 3)
    mapping_fixture_docker() { [[ $4 == product ]] || return 80; printf '%s\n' "$expected_id"; }
    resource_ledger_dir() { printf '%s\n' "$root/control/resources"; }
    resource_crosscheck() { return 0; }
    resource_verify_object() { [[ $2 == "$expected_id" && $4 == product ]]; }
    mapping_receiver_probe() { received=$((received + 1)); }
    mapping_receiver_listener_control() {
        if [[ $2 == STOP ]]; then paused=1; else paused=0; fi
        printf '123\n'
    }
    mapping_receiver_listener_observed_state() { if (( paused )); then echo T; else echo R; fi; }
    mapping_receiver_listener_running() { [[ $paused == 0 ]]; }
    mapping_receiver_negative_probe() { [[ $paused == 1 ]]; }
    mapping_probe_egress() { return "$probe_result"; }
    # 通过真实 guard 生成绑定目标、代次及文件摘要的收据。
    guard_mapping_witness_identity() { echo 123; }
    iptables-save() { snapshot_write /dev/stdout "$request_count"; }
    nsenter() { witness_write /dev/stdout | sed "1s/^0 /$received /"; }
    mapping_control_request() {
        [[ $2 == g1 && $3 == net-one && $4 == "$MP_PROFILE_SHA256" ]] || return 65
        if [[ $1 == mapping-routes ]]; then return 0; fi
        [[ $1 == mapping-snapshot && $5 == cross-network ]] || return 65
        request_count=$((request_count + 1))
        CONTROL_SEQ=$request_count
        guard_mapping_snapshot "$CONTROL_SEQ" "$2" "$3" "$4" "$5"
    }
    for probe_result in 0 1 80; do
        IT_EVIDENCE_DIR=$case_dir/$probe_result
        rc=0
        mapping_isolation_check product g1 "$WORK/profile.tsv" || rc=$?
        [[ $rc == "$probe_result" ]] || return 1
    done
    [[ $request_count == 13 ]] || return 1
    IT_EVIDENCE_DIR=$case_dir/rejected
    MP_WITNESS_CALIBRATED=0
    if mapping_isolation_check product g1 "$WORK/profile.tsv"; then return 1; fi
    MP_WITNESS_CALIBRATED=1 MAPPING_ASSERT_GENERATION=g2
    if mapping_isolation_check product g1 "$WORK/profile.tsv"; then return 1; fi
    [[ $request_count == 13 ]] || return 1
    MAPPING_ASSERT_GENERATION=g1
    iptables-save() { :; }
    if mapping_isolation_check product g1 "$WORK/profile.tsv"; then return 1; fi
    mapping_control_request() { return 80; }
    rc=0; mapping_isolation_check product g1 "$WORK/profile.tsv" || rc=$?
    [[ $rc == 80 ]]
)

profile_write "$WORK/profile.tsv"
failed=0
for test in guard_readonly_snapshot receiver_counts_request_guard_snapshot scenario_calibrates_real_witness isolation_uses_bound_request_and_run_root; do
    rc=0; "$test" || rc=$?
    printf '%s EXIT=%s\n' "$test" "$rc"
    [[ $rc == 0 ]] || failed=1
done
exit "$failed"
