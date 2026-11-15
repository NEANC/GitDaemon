#!/usr/bin/env bash
set -Eeuo pipefail
HERE=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

runner_handshake() { printf 'handshake\n' >> "$WORK/order"; }
validation_environment_verify() { printf 'verify\n' >> "$WORK/order"; VE_DOCKER_ENDPOINT=unix:///contract/docker.sock; }
mapping_prepare() { printf 'prepare\n' >> "$WORK/order"; }
mapping_network_id_load() { printf 'network-id\n'; }
mapping_ready() { printf 'ready\n' >> "$WORK/order"; }
mapping_activate() { printf 'activate\n' >> "$WORK/order"; }
mapping_fixture_start() {
    [[ $* == 'profile mapping-probe product tools' ]] || return 80
    printf 'fixture-start\n' >> "$WORK/order"
    [[ ${FIXTURE_FAIL:-0} == 0 ]]
}
mapping_probe_run() { printf 'probe\n' >> "$WORK/order"; return 80; }
source() { :; }
export WORK HERE IT_NETWORK_GUARD_READY=1 GUARD_RUNNER_MANIFEST=manifest GUARD_RUNNER_ATTESTATION=attestation
export IT_MAPPING_PROFILE=profile IT_PRODUCT_IMAGE=product IT_TOOLS_IMAGE=tools IT_EVIDENCE_DIR="$WORK"
( set -- --mapping-probe; builtin source <(awk '/^case "\$\{1:-\}" in/ {on=1} on {print}' "$HERE/test-docker-network.sh") ) || rc=$?
[[ ${rc:-0} == 80 ]] || exit 1
diff -u <(printf '%s\n' handshake verify prepare ready activate fixture-start probe) "$WORK/order"
: > "$WORK/order"
rc=0
( FIXTURE_FAIL=1; set -- --mapping-probe; builtin source <(awk '/^case "\$\{1:-\}" in/ {on=1} on {print}' "$HERE/test-docker-network.sh") ) || rc=$?
[[ $rc == 80 ]] || exit 1
diff -u <(printf '%s\n' handshake verify prepare ready activate fixture-start) "$WORK/order"
