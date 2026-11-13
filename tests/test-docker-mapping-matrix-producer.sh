#!/usr/bin/env bash
set -Eeuo pipefail
HERE=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
export IT_SOURCE_ONLY=1 IT_RUN_ID=producer-test IT_NETWORK=gm-producer-test-net IT_RUN_INPUT_CREATED=1
source "$HERE/test-docker-integration.sh"
source "$HERE/docker-mapping-assertions.sh"
trap 'rm -rf "$TEST_ROOT"' EXIT
IT_EVIDENCE_DIR=$TEST_ROOT/evidence
IT_CONTROL_DIR=$IT_EVIDENCE_DIR/control
MAPPING_INPUT_ROOT=$IT_EVIDENCE_DIR
GUARD_RUNNER_MANIFEST=$TEST_ROOT/manifest
MAPPING_MANIFEST=$GUARD_RUNNER_MANIFEST
VE_RUN_ID=$IT_RUN_ID
mkdir -p "$IT_CONTROL_DIR"
printf 'manifest\n' > "$MAPPING_MANIFEST"
printf 'input\n' > "$MAPPING_INPUT_ROOT/input"
sha256sum "$MAPPING_INPUT_ROOT/input" > "$MAPPING_INPUT_ROOT/inputs.sha256"
sha256sum "$MAPPING_INPUT_ROOT/inputs.sha256" | cut -d' ' -f1 > "$MAPPING_INPUT_ROOT/inputs.sha256.digest"
mapping_scenario_input_facts() { printf '0 644\n'; }
MAPPING_NEGATIVE_CASES='missing-map/fallback missing-map/direct'
MATRIX=$IT_CONTROL_DIR/mapping-negative-matrix.tsv
RUN_INPUT=$IT_CONTROL_DIR/mapping-run-input.tsv
MAPPING_PROFILE=$TEST_ROOT/profile.tsv
MAPPING_PRODUCT_IMAGE=product
printf 'schema_version\t1\nrun_id\t%s\ncidr\t140.82.112.0/24\ngateway\t140.82.112.1\nP\t140.82.112.10\nU\t140.82.112.11\nX\t140.82.112.12\nD\t140.82.112.13\nN\t140.82.112.14\nnetwork_name\tgm-%s-m-net\nbridge\tm%s\n' "$IT_RUN_ID" "$IT_RUN_ID" "$IT_RUN_ID" > "$MAPPING_PROFILE"
mapping_network_id_load() { printf 'net\n'; }

matrix_case_scenario() {
    local case_id=$1 kind=$2 name=${1%/*}
    [[ $case_id == */* ]] || name=$case_id
    if [[ $case_id == invalid-map/* ]]; then
        printf 'mapping-%s-inv-%s\n' "$kind" "${name#invalid-map/}"
    else
        printf 'mapping-%s-%s\n' "$kind" "${name//_/-}"
    fi
}

mapping_negative_run() {
    case "${RUN_MODE:-ok}" in
        fail) return 1 ;;
        fixture) return 80 ;;
        missing) return 0 ;;
        second_missing) [[ $3 == *missing-map-direct ]] && return 80 ;;
    esac
    local scenario="mapping-$2-${1//_/-}"
    scenario=${scenario//\//-}
    mkdir -p "$3/control"
    printf 'commit\n' > "$3/control/unique-commit"
    mapping_scenario_identity_write "$2" "$scenario" "g-${3##*/mapping-neg-}" "$3" || return 80
    case "${RUN_MODE:-ok}" in
        duplicate) printf 'run_id\tduplicate\n' >> "$3/identity.tsv" ;;
        foreign) sed -i 's/^run_id\t.*/run_id\tforeign/' "$3/identity.tsv" ;;
        wrong_scenario) sed -i 's/^scenario\t.*/scenario\tmapping-direct-missing-map/' "$3/identity.tsv" ;;
        wrong_manifest) sed -i 's/^manifest_sha256\t.*/manifest_sha256\tforeign/' "$3/identity.tsv" ;;
        wrong_input) sed -i 's/^input_sha256\t.*/input_sha256\tforeign/' "$3/identity.tsv" ;;
    esac
}

printf 'run_id\t%s\nmanifest_sha256\t%s\ninput_sha256\t%s\n' "$IT_RUN_ID" "$(mapping_scenario_hash_of "$GUARD_RUNNER_MANIFEST")" "$(mapping_scenario_frozen_input_hash "$MAPPING_INPUT_ROOT")" > "$RUN_INPUT"
check_mapping_negative inherited-input missing-map/fallback fallback > "$TEST_ROOT/output"
[[ ! -e $MATRIX && ${IT_SLOT_FAIL[dns_negatives]:-0} == 1 ]] || { printf 'inherited state accepted pre-existing input\n' >&2; exit 1; }
rm "$RUN_INPUT"

reset_case() {
    rm -f "$MATRIX" "$RUN_INPUT"
    rm -rf "$IT_CONTROL_DIR/mapping-neg-missing-map-fallback" "$IT_CONTROL_DIR/mapping-neg-missing-map-direct"
    IT_NEGATIVE_SEEN=() IT_SLOT_DONE=() IT_SLOT_FAIL=() IT_NEGATIVE_MATRIX_CREATED=0 IT_RUN_INPUT_CREATED=0
    FAILURES=0 FIXTURE_FAILURES=0 CHECKS=0
    RUN_MODE=$1
}

assert_rejected() {
    local mode=$1
    reset_case "$mode"
    check_mapping_negative "case-$mode" missing-map/fallback fallback > "$TEST_ROOT/output"
    [[ ! -e $MATRIX && ${IT_SLOT_FAIL[dns_negatives]:-0} == 1 ]] || return 1
    [[ $CHECKS == 1 ]] && (( FAILURES + FIXTURE_FAILURES == 1 )) || return 1
    ! grep -Fq '[PASS]' "$TEST_ROOT/output"
}

reset_case ok
integration_register_mapping_group >/dev/null 2>&1 || true
[[ -f $RUN_INPUT ]] || { printf 'full run input not produced\n' >&2; exit 1; }
[[ $(cat "$RUN_INPUT") == "$(printf 'run_id\t%s\nmanifest_sha256\t%s\ninput_sha256\t%s' "$IT_RUN_ID" "$(mapping_scenario_hash_of "$GUARD_RUNNER_MANIFEST")" "$(mapping_scenario_frozen_input_hash "$MAPPING_INPUT_ROOT")")" ]] || exit 1
reset_case ok
check_mapping_negative first missing-map/fallback fallback > "$TEST_ROOT/output"
grep -Fxq '[PASS] first' "$TEST_ROOT/output"
[[ $(wc -l < "$MATRIX") == 1 ]]
IFS=$'\t' read -r -a fields < "$MATRIX"
[[ ${#fields[@]} == 9 && ${fields[0]} == missing-map/fallback && ${fields[1]} == "$IT_RUN_ID" \
    && ${fields[2]} == mapping-fallback-missing-map && ${fields[3]} == g-missing-map-fallback \
    && ${fields[4]} == "$(mapping_scenario_hash_of "$MAPPING_MANIFEST")" \
    && ${fields[5]} == "$(mapping_scenario_frozen_input_hash "$MAPPING_INPUT_ROOT")" \
    && ${fields[6]} == "$IT_CONTROL_DIR/mapping-neg-missing-map-fallback" \
    && ${fields[7]} == 0 && ${fields[8]} == PASS ]]
[[ -f $RUN_INPUT ]] || exit 1
check_mapping_negative second missing-map/direct direct > "$TEST_ROOT/output"
[[ $(wc -l < "$MATRIX") == 2 ]]
check_mapping_negative duplicate-case missing-map/fallback fallback > "$TEST_ROOT/output"
[[ $(wc -l < "$MATRIX") == 2 && ${IT_SLOT_FAIL[dns_negatives]:-0} == 1 ]]
! grep -Fq '[PASS]' "$TEST_ROOT/output"
for mode in fail fixture missing duplicate foreign wrong_scenario wrong_manifest wrong_input; do assert_rejected "$mode"; done
reset_case second_missing
check_mapping_negative first missing-map/fallback fallback > "$TEST_ROOT/output"
check_mapping_negative second missing-map/direct direct > "$TEST_ROOT/output"
[[ $(wc -l < "$MATRIX") == 1 && ${IT_SLOT_FAIL[dns_negatives]:-0} == 1 ]]
reset_case ok
printf 'old\tPASS\n' > "$MATRIX"
check_mapping_negative existing missing-map/fallback fallback > "$TEST_ROOT/output"
[[ $(cat "$MATRIX") == $'old\tPASS' && ${IT_SLOT_FAIL[dns_negatives]:-0} == 1 ]]
! grep -Fq '[PASS]' "$TEST_ROOT/output"
reset_case ok
printf 'old\n' > "$RUN_INPUT"
check_mapping_negative existing-input missing-map/fallback fallback > "$TEST_ROOT/output"
[[ $(cat "$RUN_INPUT") == old && ! -e $MATRIX && ${IT_SLOT_FAIL[dns_negatives]:-0} == 1 ]] || exit 1
reset_case ok
check_mapping_negative first missing-map/fallback fallback > "$TEST_ROOT/output"
printf 'run_id\tforeign\n' > "$RUN_INPUT"
check_mapping_negative second missing-map/direct direct > "$TEST_ROOT/output"
[[ $(wc -l < "$MATRIX") == 1 && ${IT_SLOT_FAIL[dns_negatives]:-0} == 1 ]] || exit 1
reset_case ok
rm "$MAPPING_INPUT_ROOT/inputs.sha256.digest"
check_mapping_negative bad-input missing-map/fallback fallback > "$TEST_ROOT/output"
[[ ! -e $RUN_INPUT && ! -e $MATRIX && ${IT_SLOT_FAIL[dns_negatives]:-0} == 1 ]] || exit 1
sha256sum "$MAPPING_INPUT_ROOT/inputs.sha256" | cut -d' ' -f1 > "$MAPPING_INPUT_ROOT/inputs.sha256.digest"
reset_case ok
VE_RUN_ID=foreign
check_mapping_negative wrong-run missing-map/fallback fallback > "$TEST_ROOT/output"
[[ ! -e $RUN_INPUT && ! -e $MATRIX && ${IT_SLOT_FAIL[dns_negatives]:-0} == 1 ]] || exit 1
VE_RUN_ID=$IT_RUN_ID
reset_case ok
IT_MAPPING_SCENARIO=fallback
check_mapping_negative single missing-map/fallback fallback > "$TEST_ROOT/output"
[[ ! -e $MATRIX && ! -e $RUN_INPUT ]]
IT_MAPPING_SCENARIO=''
for case_id in dns-false-green/fallback dns-false-green/direct unreachable-map-system/fallback unreachable-map-system/direct invalid-map/rfc1918/fallback invalid-map/rfc1918/direct invalid-map/test-net/fallback invalid-map/test-net/direct invalid-map/benchmark/fallback invalid-map/benchmark/direct wrong_proxy_ca wrong_proxy_san wrong_upstream_ca wrong_upstream_san isolation/cross-network isolation/host-published isolation/host-input isolation/dns-udp isolation/dns-tcp; do
    declare -F mapping_negative_identity_scenario >/dev/null || { printf 'negative identity scenario selector missing\n' >&2; exit 1; }
    kind=fallback
    [[ $case_id != */direct ]] || kind=direct
    name=${case_id%/*}
    [[ $case_id == */* ]] || name=$case_id
    scenario=$(matrix_case_scenario "$case_id" "$kind")
    dir=$IT_CONTROL_DIR/mapping-neg-${case_id//\//-}
    mkdir -p "$dir/control"
    printf 'commit\n' > "$dir/control/unique-commit"
    MAPPING_ASSERT_CASE=$name
    MAPPING_ASSERT_TARGET=${case_id##*/}
    MAPPING_ASSERT_GENERATION="g-${case_id//\//-}"
    identity_scenario=$(mapping_negative_identity_scenario "$kind" "$scenario" "$name")
    mapping_scenario_identity_write "$kind" "$identity_scenario" "$MAPPING_ASSERT_GENERATION" "$dir"
    mapping_assert_identity_load "$dir"
    [[ $MPA_SCENARIO == "$identity_scenario" && $MPA_GENERATION == "g-${case_id//\//-}" ]] || exit 1
    IT_NEGATIVE_MATRIX_CREATED=0
    rm -f "$MATRIX"
    integration_negative_matrix_append "$case_id" "$dir" || { printf 'matrix write rejected %s\n' "$case_id" >&2; exit 1; }
    [[ $(wc -l < "$MATRIX") == 1 ]] || exit 1
    IFS=$'\t' read -r -a fields < "$MATRIX"
    [[ ${fields[2]} == "$identity_scenario" && ${fields[8]} == PASS ]] || exit 1
done
printf 'MATRIX_PRODUCER=PASS\n'
