#!/usr/bin/env bash
set -Eeuo pipefail
HERE=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$HERE/docker-network-guard.sh"
[[ $(id -u) == 0 ]] || exit 77
WORK=$(mktemp -d /tmp/gd-real-ack.XXXXXXXX)
trap 'rm -rf -- "$WORK"' EXIT
chmod 711 "$WORK"
RUNNER=gmtest RUN=mtest
NETWORK_ID=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
WITNESS_ID=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
printf 'schema_version\t1\nrun_id\tmtest\ncidr\t140.82.112.0/24\ngateway\t140.82.112.1\nP\t140.82.112.10\nU\t140.82.112.11\nX\t140.82.112.12\nD\t140.82.112.13\nN\t140.82.112.14\nnetwork_name\tgm-mtest-m-net\nbridge\tmmtest\n' > "$WORK/profile"
GUARD_PROFILE=$WORK/profile
mapping_profile_load "$GUARD_PROFILE"

docker() {
    printf '%s\n' "$*" >> "$E/docker.calls"
    case "$*" in
        *'network inspect'*'.Name'*) printf 'gm-mtest-m-net\n' ;;
        *'network inspect'*'com.docker.network.bridge.name'*) printf 'mmtest\n' ;;
        *'inspect -f {{.Id}} gm-mtest-witness'*) printf '%s\n' "$WITNESS_ID" ;;
        *'inspect -f '*'gitdaemon.run'*"$WITNESS_ID"*) printf 'mtest\tmapping\twitness\n' ;;
        *'inspect'*'gm-mtest-witness'*) printf '%s|mtest|mapping|witness|gm-mtest-w-net|123|true\n' "$WITNESS_ID" ;;
        *'inspect -f {{.Id}} '*|*'inspect -f {{.Id}}|'*) printf '%s\n' "$WITNESS_ID" ;;
        *) return 98 ;;
    esac
}

validation_docker() { docker "$@"; }
VE_DOCKER_ENDPOINT=unix:///contract-only/docker.sock

iptables() {
    printf '%s\n' "$*" >> "$E/iptables.calls"
    if [[ ${FAIL_ACTIVATE:-0} == 1 && $* == *'--ctstate ESTABLISHED,RELATED'* ]]; then return 1; fi
    return 0
}

nsenter() {
    printf '%s\n' "$*" >> "$E/nsenter.calls"
    return 0
}

ack_case() (
    local mode=$1 request='' action generation network digest nonce client_rc=0 server_rc=0 i
    E=$WORK/$mode
    IT_CONTROL_DIR=$E/control
    mkdir -p "$E"
    guard_mapping_control_prepare
    chown gmtest:gmtest "$E"
    chmod 750 "$E"
    seq=1 last_nonce='' rules_start=0
    OWN_RULES=() OWN_CHAINS=() OWN_NS_RULES=() OWN_NS_CHAINS=()
    RESOURCE_LEDGER_DIR=$E/control/resources RESOURCE_RUN=$RUN
    mkdir -p "$RESOURCE_LEDGER_DIR"
    printf '1\tregister\tcontainer\t%s\tmtest\tmapping\twitness\thash\tdigest\tobject\n' "$WITNESS_ID" > "$RESOURCE_LEDGER_DIR/ledger.tsv"
    if [[ $mode == failure ]]; then FAIL_ACTIVATE=1; fi
    su -s /bin/bash gmtest -c 'source "$0/docker-network-fixture.sh"; MAPPING_CONTROL_TIMEOUT_SECONDS=2 IT_CONTROL_DIR="$3/control" mapping_ready "$1" "$2" g1; printf "%s\n" "$?" > "$3/client.exit"' "$HERE" "$GUARD_PROFILE" "$NETWORK_ID" "$E" > "$E/client.log" 2>&1 &
    local client=$!
    for ((i=0; i<100; i++)); do
        request=$IT_CONTROL_DIR/request-1
        [[ ! -f $request ]] || break
        sleep 0.05
    done
    [[ -f $request ]] || { wait "$client" || :; return 1; }
    read -r action generation network digest nonce < "$request"
    [[ $action == mapping-ready && $generation == g1 && $network == "$NETWORK_ID" && $digest == "$MP_PROFILE_SHA256" && -n $nonce ]] || return 1
    guard_mapping_request_handle "$action" "$generation" "$network" "$digest" "$nonce" || server_rc=$?
    if [[ $mode == failure ]]; then
        wait "$client" || client_rc=$?
        [[ $server_rc == 80 && $client_rc == 0 && $(cat "$E/client.exit") == 75 && ! -e $IT_CONTROL_DIR/ack-1 ]] || return 1
        printf 'failure server=80 client=75 no-ack=PASS\n'
        return 0
    fi
    wait "$client" || client_rc=$?
    [[ $server_rc == 0 && $client_rc == 0 && $(cat "$E/client.exit") == 0 ]] || return 1
    [[ $(cat "$IT_CONTROL_DIR/ack-1") == "$nonce $generation" ]] || return 1
    [[ $(stat -c '%U:%G %a' "$IT_CONTROL_DIR/ack-1") == root:gmtest\ 640 ]] || return 1
    [[ $(cat "$IT_CONTROL_DIR/generations/g1/mapping-network.tsv") == *"network_id"$'\t'"$NETWORK_ID"* ]] || return 1
    [[ ${#OWN_RULES[@]} -gt 0 && ${#OWN_NS_RULES[@]} -gt 0 ]] || return 1
    printf 'success client=0 server=0 real-ack=PASS\n'
)

ack_case success
ack_case failure
