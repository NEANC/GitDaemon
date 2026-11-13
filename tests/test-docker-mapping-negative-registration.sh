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
MAPPING_MANIFEST=$TEST_ROOT/manifest
printf 'manifest\n' > "$MAPPING_MANIFEST"
printf 'input\n' > "$IT_EVIDENCE_DIR/input"
mapping_scenario_frozen_input_hash() { mapping_scenario_hash_of "$1/input"; }
check_mapping_sync() { return 0; }
mapping_negative_run() {
    local case_name=$1 kind=$2 dir=$3 scenario="mapping-$kind-${1//_/-}"
    scenario=${scenario//\//-}
    if [[ $case_name == invalid-map/* ]]; then scenario="mapping-$kind-inv-${case_name#invalid-map/}"; fi
    mkdir -p "$dir"
    printf 'run_id\t%s\nscenario\t%s\ngeneration\tg-%s\nnetwork_id\tnet\nimage_id\timage\nprofile_sha256\tprofile\ninput_sha256\t%s\nmanifest_sha256\t%s\nunique_commit\tcommit\n' \
        "$IT_RUN_ID" "$scenario" "${dir##*/}" \
        "$(mapping_scenario_frozen_input_hash "$IT_EVIDENCE_DIR")" \
        "$(mapping_scenario_hash_of "$MAPPING_MANIFEST")" > "$dir/identity.tsv"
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
