#!/usr/bin/env bash
set -Eeuo pipefail
HERE=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
export IT_SOURCE_ONLY=1 IT_RUN_ID=negative-registration IT_NETWORK=gm-negative-registration-net
source "$HERE/test-docker-integration.sh"
source "$HERE/docker-mapping-assertions.sh"
trap 'rm -rf "$TEST_ROOT"' EXIT
IT_EVIDENCE_DIR=$TEST_ROOT/evidence
mkdir -p "$IT_EVIDENCE_DIR/control"
IT_CONTROL_DIR=$IT_EVIDENCE_DIR/control
GUARD_RUNNER_MANIFEST=$TEST_ROOT/manifest
MAPPING_MANIFEST=$GUARD_RUNNER_MANIFEST
VE_RUN_ID=$IT_RUN_ID
MAPPING_INPUT_ROOT=$IT_EVIDENCE_DIR
MAPPING_PROFILE=$TEST_ROOT/profile.tsv
MAPPING_PRODUCT_IMAGE=product
printf 'manifest\n' > "$MAPPING_MANIFEST"
printf 'input\n' > "$IT_EVIDENCE_DIR/input"
sha256sum "$IT_EVIDENCE_DIR/input" > "$IT_EVIDENCE_DIR/inputs.sha256"
sha256sum "$IT_EVIDENCE_DIR/inputs.sha256" | cut -d' ' -f1 > "$IT_EVIDENCE_DIR/inputs.sha256.digest"
printf 'schema_version\t1\nrun_id\t%s\ncidr\t140.82.112.0/24\ngateway\t140.82.112.1\nP\t140.82.112.10\nU\t140.82.112.11\nX\t140.82.112.12\nD\t140.82.112.13\nN\t140.82.112.14\nnetwork_name\tgm-%s-m-net\nbridge\tm%s\n' "$IT_RUN_ID" "$IT_RUN_ID" "$IT_RUN_ID" > "$MAPPING_PROFILE"
mapping_scenario_input_facts() { printf '0 644\n'; }
mapping_network_id_load() { printf 'net\n'; }
check_mapping_sync() { return 0; }
mapping_negative_run() {
    local case_name=$1 kind=$2 dir=$3 scenario="mapping-$kind-${1//_/-}"
    scenario=${scenario//\//-}
    if [[ $case_name == invalid-map/* ]]; then scenario="mapping-$kind-inv-${case_name#invalid-map/}"; fi
    mkdir -p "$dir/control"
    printf 'commit\n' > "$dir/control/unique-commit"
    local MAPPING_INPUT_ROOT=$IT_EVIDENCE_DIR
    mapping_scenario_identity_write "$kind" "$(mapping_negative_identity_scenario "$kind" "$scenario" "$case_name")" "g-${dir##*/mapping-neg-}" "$dir" || return 80
    printf '%s %s\n' "$case_name" "$kind" >> "$TEST_ROOT/cases"
}
integration_register_mapping_group
[[ $(wc -l < "$TEST_ROOT/cases") == 21 ]]
for kind in fallback direct; do
    grep -Fxq "dns-false-green $kind" "$TEST_ROOT/cases"
    grep -Fxq "unreachable-map-system $kind" "$TEST_ROOT/cases"
done
grep -Fxq 'wrong_proxy_ca fallback' "$TEST_ROOT/cases"
grep -Fxq 'wrong_proxy_san fallback' "$TEST_ROOT/cases"
grep -Fxq 'wrong_upstream_ca fallback' "$TEST_ROOT/cases"
grep -Fxq 'wrong_upstream_san fallback' "$TEST_ROOT/cases"
[[ ${IT_SLOT_DONE[dns_negatives]:-0} == 12 ]]
[[ ${IT_SLOT_DONE[tls_negatives]:-0} == 4 ]]
[[ ${IT_SLOT_DONE[isolation_negatives]:-0} == 5 ]]
[[ ${IT_SLOT_FAIL[dns_negatives]:-0} == 0 ]]
[[ ${IT_SLOT_FAIL[tls_negatives]:-0} == 0 ]]
[[ ${IT_SLOT_FAIL[isolation_negatives]:-0} == 0 ]]
FAILURES=0 FIXTURE_FAILURES=0 IT_DEFERRED=0 IT_PRIMARY_EXIT=0 IT_CLEANUP_EXIT=0 IT_RESIDUAL_COUNT=0
integration_full_summary_write "$TEST_ROOT/summary.tsv"
grep -Fxq $'dns_negatives\tPASS' "$TEST_ROOT/summary.tsv"
grep -Fxq $'tls_negatives\tPASS' "$TEST_ROOT/summary.tsv"
grep -Fxq $'isolation_negatives\tPASS' "$TEST_ROOT/summary.tsv"
printf 'NEGATIVE_REGISTRATION=PASS\n'
