#!/usr/bin/env bash
set -Eeuo pipefail
HERE=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$HERE/docker-network-guard.sh"

WORK=$(mktemp -d)
trap 'rm -rf -- "$WORK"' EXIT

# 分别注入规则、见证和状态写入失败，核验真实 READY 分发不发布 ACK。
ready_failure_no_ack() {
    local stage=$1 rc=0 expected
    E=$WORK/$stage
    mkdir -p "$E/control"
    GUARD_MAPPING_CONTROL_IDENTITY=$(guard_mapping_directory_identity "$E/control")
    RUNNER=$(id -un)
    GUARD_PROFILE=$E/profile
    MP_PROFILE_SHA256=digest
    GUARD_MAPPING_STATE=PREPARING
    GUARD_MAPPING_LAST_GENERATION=''
    last_nonce=''
    seq=1
    OWN_RULES=()
    guard_mapping_rules() { printf 'rules\n' >> "$E/stages"; [[ $stage != rules ]]; }
    guard_mapping_witness_install() { printf 'witness\n' >> "$E/stages"; [[ $stage != witness ]]; }
    guard_mapping_state_write() { printf 'state\n' >> "$E/stages"; [[ $stage != state ]]; }
    guard_mapping_ack_publish() {
        printf '%s\n' invoked > "$E/ack-invoked"
        printf '%s %s\n' "$4" "$5" > "$1/ack-$3"
    }
    guard_mapping_request_handle mapping-ready generation-1 netid digest nonce1 && rc=0 || rc=$?
    case "$stage" in
        rules) expected='rules' ;;
        witness) expected=$'rules\nwitness' ;;
        state) expected=$'rules\nwitness\nstate' ;;
    esac
    if [[ $rc == 0 || -e $E/control/ack-1 || -e $E/ack-invoked || $seq != 1 || -n $last_nonce ]] ||
        [[ $(cat "$E/stages") != "$expected" ]]; then
        printf 'READY_FAILURE stage=%s rc=%s ack=%s seq=%s\n' "$stage" "$rc" "$(test -e "$E/control/ack-1" && printf yes || printf no)" "$seq"
        return 1
    fi
    printf 'PASS READY_FAILURE stage=%s rc=%s no-ack\n' "$stage" "$rc"
}

failed=0
for stage in rules witness state; do
    ready_failure_no_ack "$stage" || failed=1
done
exit "$failed"
