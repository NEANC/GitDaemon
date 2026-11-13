#!/usr/bin/env bash
set -Eeuo pipefail
HERE=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$HERE/docker-network-guard.sh"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/source/tests" "$WORK/evidence/control"
printf 'manifest\n' > "$WORK/manifest"
printf 'frozen\n' > "$WORK/source/input"
sha256sum "$WORK/source/input" > "$WORK/evidence/inputs.sha256"
sha256sum "$WORK/evidence/inputs.sha256" | cut -d' ' -f1 > "$WORK/evidence/inputs.sha256.digest"
printf 'validation_environment_verify() { export VE_RUN_ID=$IT_RUN_ID VE_DOCKER_ENDPOINT=unix:///contract.sock; }\nvalidation_docker() { return 0; }\n' > "$WORK/source/tests/docker-validation-environment.sh"
printf '[[ ${MAPPING_INPUT_ROOT:-} == "$IT_EVIDENCE_DIR" ]] || { printf "guard frozen input root not bound\\n" >&2; exit 80; }\nexport IT_SOURCE_ONLY=1\nmanifest=$GUARD_RUNNER_MANIFEST\nunset GUARD_RUNNER_MANIFEST GUARD_RUNNER_ATTESTATION\nsource "$ORIGINAL/tests/test-docker-integration.sh"\ntrap - EXIT\nsource "$ORIGINAL/tests/docker-mapping-assertions.sh"\nGUARD_RUNNER_MANIFEST=$manifest\nmapping_scenario_input_facts() { printf "0 644\\n"; }\nMAPPING_MANIFEST=$GUARD_RUNNER_MANIFEST\nintegration_run_input_prepare || { printf "runner three-key input rejected\\n" >&2; exit 80; }\n' > "$WORK/source/tests/test-docker-network.sh"
export ORIGINAL=$(CDPATH= cd -- "$HERE/.." && pwd)
command=$(guard_runner_command full "$WORK/source" guard-run "$WORK/evidence" product tools "$WORK/manifest" "$WORK/attestation" "$WORK/profile")
env -u IT_MAPPING_SCENARIO -u IT_MAPPING_ORDER bash -c "$command"
file=$WORK/evidence/control/mapping-run-input.tsv
[[ -f $file ]] || { printf 'guard runner input not produced\n' >&2; exit 1; }
expected=$(printf 'run_id\tguard-run\nmanifest_sha256\t%s\ninput_sha256\t%s' "$(sha256sum "$WORK/manifest" | cut -d' ' -f1)" "$(sha256sum "$WORK/evidence/inputs.sha256" | cut -d' ' -f1)")
[[ $(cat "$file") == "$expected" ]] || { printf 'guard runner input mismatch\n' >&2; exit 1; }
printf 'GUARD_RUN_INPUT=PASS\n'
