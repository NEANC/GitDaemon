#!/usr/bin/env bash
set -Eeuo pipefail
HERE=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
export IT_SOURCE_ONLY=1 IT_RUN_ID=producer-test IT_NETWORK=gm-producer-test-net
source "$HERE/test-docker-integration.sh"
source "$HERE/docker-mapping-assertions.sh"
trap 'rm -rf "$TEST_ROOT"' EXIT
IT_EVIDENCE_DIR=$TEST_ROOT/evidence
IT_CONTROL_DIR=$IT_EVIDENCE_DIR/control
MAPPING_INPUT_ROOT=$IT_EVIDENCE_DIR
MAPPING_MANIFEST=$TEST_ROOT/manifest
mkdir -p "$IT_CONTROL_DIR"
printf 'manifest\n' > "$MAPPING_MANIFEST"
printf 'input\n' > "$MAPPING_INPUT_ROOT/input"
mapping_scenario_frozen_input_hash() { mapping_scenario_hash_of "$1/input"; }
MAPPING_NEGATIVE_CASES='missing-map/fallback missing-map/direct'
MATRIX=$IT_CONTROL_DIR/mapping-negative-matrix.tsv

identity_write() {
    local case_id=$1 dir=$2 scenario=mapping-${1##*/}-missing-map
    mkdir -p "$dir"
    printf 'run_id\t%s\nscenario\t%s\ngeneration\tg-%s\nnetwork_id\tnet\nimage_id\timage\nprofile_sha256\tprofile\ninput_sha256\t%s\nmanifest_sha256\t%s\nunique_commit\tcommit\n' \
        "$IT_RUN_ID" "$scenario" "${case_id//\//-}" \
        "$(mapping_scenario_frozen_input_hash "$MAPPING_INPUT_ROOT")" \
        "$(mapping_scenario_hash_of "$MAPPING_MANIFEST")" > "$dir/identity.tsv"
}

mapping_negative_run() {
    case "${RUN_MODE:-ok}" in
        fail) return 1 ;;
        fixture) return 80 ;;
        missing) return 0 ;;
        second_missing) [[ $3 == *missing-map-direct ]] && return 80 ;;
    esac
    identity_write "${MAPPING_ASSERT_TARGET:+missing-map/$MAPPING_ASSERT_TARGET}" "$3"
    case "${RUN_MODE:-ok}" in
        duplicate) printf 'run_id\tduplicate\n' >> "$3/identity.tsv" ;;
        foreign) sed -i 's/^run_id\t.*/run_id\tforeign/' "$3/identity.tsv" ;;
        wrong_scenario) sed -i 's/^scenario\t.*/scenario\tmapping-direct-missing-map/' "$3/identity.tsv" ;;
        wrong_manifest) sed -i 's/^manifest_sha256\t.*/manifest_sha256\tforeign/' "$3/identity.tsv" ;;
        wrong_input) sed -i 's/^input_sha256\t.*/input_sha256\tforeign/' "$3/identity.tsv" ;;
    esac
}

reset_case() {
    rm -f "$MATRIX"
    rm -rf "$IT_CONTROL_DIR/mapping-neg-missing-map-fallback" "$IT_CONTROL_DIR/mapping-neg-missing-map-direct"
    IT_NEGATIVE_SEEN=() IT_SLOT_DONE=() IT_SLOT_FAIL=() IT_NEGATIVE_MATRIX_CREATED=0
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
IT_MAPPING_SCENARIO=fallback
check_mapping_negative single missing-map/fallback fallback > "$TEST_ROOT/output"
[[ ! -e $MATRIX ]]
printf 'MATRIX_PRODUCER=PASS\n'
