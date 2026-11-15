#!/usr/bin/env bash
set -Eeuo pipefail
HERE=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$HERE/docker-network-guard.sh"
[[ $(id -u) == 0 ]] || exit 77
WORK=$(mktemp -d /tmp/gd-ready-failure.XXXXXXXX)
trap 'rm -rf -- "$WORK"' EXIT
chmod 711 "$WORK"
RUNNER=gmtest RUN=mtest
NETWORK_ID=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
printf 'schema_version\t1\nrun_id\tmtest\ncidr\t140.82.112.0/24\ngateway\t140.82.112.1\nP\t140.82.112.10\nU\t140.82.112.11\nX\t140.82.112.12\nD\t140.82.112.13\nN\t140.82.112.14\nnetwork_name\tgm-mtest-m-net\nbridge\tmmtest\n' > "$WORK/profile"
chmod 644 "$WORK/profile"
GUARD_PROFILE=$WORK/profile
mapping_profile_load "$GUARD_PROFILE"

ready_failure_no_ack() (
    local stage=$1 rc=0 expected request='' action generation network digest nonce i client client_dir
    E=$WORK/$stage
    client_dir=$WORK/client-$stage
    IT_CONTROL_DIR=$E/control
    mkdir -p "$E"
    chmod 755 "$E"
    guard_mapping_control_prepare
    [[ $(stat -c '%U:%G %a' "$E") == root:root\ 755 ]] || return 1
    [[ $(stat -c '%U:%G %a' "$E/control") == root:gmtest\ 1770 ]] || return 1
    mkdir "$client_dir"
    chown gmtest:gmtest "$client_dir"
    chmod 700 "$client_dir"
    su -s /bin/bash gmtest -c 'test ! -w "$1" && test -w "$2"' _ "$E" "$client_dir" || return 1
    GUARD_MAPPING_STATE=PREPARING
    GUARD_MAPPING_LAST_GENERATION=''
    last_nonce=''
    seq=1
    OWN_RULES=()
    guard_mapping_rules() { printf 'rules\n' >> "$E/stages"; [[ $stage != rules ]]; }
    guard_mapping_witness_install() { printf 'witness\n' >> "$E/stages"; [[ $stage != witness ]]; }
    guard_mapping_state_write() { printf 'state\n' >> "$E/stages"; [[ $stage != state ]]; }
    su -s /bin/bash gmtest -c 'source "$0/docker-network-fixture.sh"; MAPPING_CONTROL_TIMEOUT_SECONDS=2 IT_CONTROL_DIR="$3/control" mapping_ready "$1" "$2" generation-1; ready=$?; mapping_activate generation-1; activate=$?; printf "%s %s\n" "$ready" "$activate" > "$4/client.exit"' "$HERE" "$GUARD_PROFILE" "$NETWORK_ID" "$E" "$client_dir" > "$E/client.log" 2>&1 &
    client=$!
    for ((i=0; i<100; i++)); do
        request=$IT_CONTROL_DIR/request-1
        [[ ! -f $request ]] || break
        sleep 0.05
    done
    [[ -f $request ]] || { wait "$client" || :; cat "$E/client.log"; return 1; }
    read -r action generation network digest nonce < "$request"
    [[ $action == mapping-ready && $generation == generation-1 && $network == "$NETWORK_ID" && $digest == "$MP_PROFILE_SHA256" && -n $nonce ]] || return 1
    guard_mapping_request_handle "$action" "$generation" "$network" "$digest" "$nonce" || rc=$?
    wait "$client" || return 1
    case "$stage" in
        rules) expected='rules' ;;
        witness) expected=$'rules\nwitness' ;;
        state) expected=$'rules\nwitness\nstate' ;;
    esac
    if [[ $rc == 0 || -e $E/control/ack-1 || $seq != 1 || -n $last_nonce ]] ||
        [[ $(cat "$E/stages") != "$expected" || $(cat "$client_dir/client.exit") != '75 65' ]]; then
        printf 'READY_FAILURE stage=%s rc=%s ack=%s seq=%s client=%s\n' "$stage" "$rc" "$(test -e "$E/control/ack-1" && printf yes || printf no)" "$seq" "$(cat "$client_dir/client.exit")"
        return 1
    fi
    printf 'PASS READY_FAILURE stage=%s rc=%s no-ack client=75/65\n' "$stage" "$rc"
)

failed=0
for stage in rules witness state; do
    ready_failure_no_ack "$stage" || failed=1
done
exit "$failed"
