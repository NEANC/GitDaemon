#!/usr/bin/env bash
set -Eeuo pipefail
HERE=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$HERE/docker-mapping-probe.sh"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
MP_RUN_ID=mtest MP_P=140.82.112.10 MP_U=140.82.112.11 MP_NETWORK_NAME=gm-mtest-m-net
MAPPING_UPSTREAM_HOST=github.com MAPPING_UPSTREAM_HEALTH=mapping-upstream-ok
MAPPING_CLIENT_PROXY_CA=/ca/proxy-ca.crt MAPPING_CLIENT_UPSTREAM_CA=/ca/upstream-ca.crt MAPPING_ACK_GENERATION=g1 MAPPING_GENERATION=g1
IT_NETWORK_GUARD_READY=1
peer_id=$(printf '%064x' 1)
registered_peer_id=$peer_id
test_network_id=$(printf '%064x' 2)
attached_network_id=$test_network_id
test_image_id=sha256:$(printf '%064x' 3)
MPF_RUN_ID=mtest MPF_SCENARIO=mapping-probe MPF_PRODUCT_IMAGE=product MPF_TOOLS_IMAGE=tools
declare -A RESOURCE_LEDGER_ACTIVE
RESOURCE_LEDGER_ACTIVE=(["container|$peer_id"]="1|mapping-probe|probe|hash|digest|mtest")
mapping_fixture_state_load() { return 0; }
mapping_probe_container() { printf '%s\n' "$peer_id"; }
resource_ledger_dir() { printf '%s\n' "$WORK"; }
resource_ledger_load() { return 0; }
resource_verify_object() { [[ $1 == container && $2 == "$peer_id" && $3 == mapping-probe && $4 == probe && $5 == digest ]]; }
mapping_network_id_load() { printf '%s\n' "$test_network_id"; }
mapping_fixture_docker() {
    case "$1" in
        inspect)
            [[ ${@: -1} == "$registered_peer_id" ]] || return 99
            case "$3" in
                '{{.Id}}') printf '%s\n' "$registered_peer_id" ;;
                *HostConfig.NetworkMode*) printf '%s|true|%s|%s|%s|mtest|mapping-probe|probe\n' "$MP_NETWORK_NAME" "$test_image_id" "$attached_network_id" "$MP_P" ;;
                *) return 99 ;;
            esac ;;
        image) [[ $2 == inspect && ${@: -1} == product ]] || return 99; printf '%s\n' "$test_image_id" ;;
        exec) [[ $2 == "$registered_peer_id" ]] || return 99; case "$*" in
                *'--cacert /ca/proxy-ca.crt'*) printf 'unable to get local issuer certificate\n' >&2; return 60 ;;
                *'wrong.github.com'*) printf 'no alternative certificate subject name matches wrong.github.com\n' >&2; return 60 ;;
            esac
            printf '%s\n' "$MAPPING_UPSTREAM_HEALTH" ;;
        *) return 99 ;;
    esac
}
case_run() {
    local name=$1 expected=$2 rc=0
    mkdir "$WORK/$name"
    mapping_probe_check_upstream_tls profile product tools "$WORK/$name" || rc=$?
    [[ $rc == "$expected" ]] || { printf '%s: expected %s got %s\n' "$name" "$expected" "$rc" >&2; return 1; }
    if [[ $expected == 0 ]]; then
        [[ $(cat "$WORK/$name/upstream-tls.healthy.log") == "$MAPPING_UPSTREAM_HEALTH" ]]
    else
        [[ ! -e $WORK/$name/upstream-tls.healthy.log ]]
    fi
}
case_run valid 0
peer_id=$(printf '%064x' 5)
case_run wrong-peer 80
peer_id=$(printf '%064x' 1)
RESOURCE_LEDGER_ACTIVE=()
case_run no-ledger 80
RESOURCE_LEDGER_ACTIVE=(["container|$peer_id"]="1|mapping-probe|probe|hash|digest|mtest")
MPF_RUN_ID=other
case_run wrong-run 80
MPF_RUN_ID=mtest
test_network_id=$(printf '%064x' 4)
case_run wrong-network 80
