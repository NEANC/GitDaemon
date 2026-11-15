#!/usr/bin/env bash
set -Eeuo pipefail
HERE=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$HERE/docker-resource-ledger.sh"
source "$HERE/docker-mapping-fixture.sh"
source "$HERE/docker-mapping-probe.sh"

volume_owner_case() (
    local mode=$1 expected=$2 rc=0 root fixture_volume
    root=$(mktemp -d)
    trap 'rm -rf "$root"' EXIT
    IT_CONTROL_DIR=$root/control IT_EVIDENCE_DIR=$root/prepare MAPPING_GENERATION=g-current
    MAPPING_ASSERT_GENERATION=g-old MAPPING_ACK_GENERATION=g-current
    MP_RUN_ID=contract MPF_RUN_ID='' MPF_SCENARIO=''
    mkdir -p "$IT_CONTROL_DIR/generations/g-current" "$IT_CONTROL_DIR/generations/g-old" "$IT_EVIDENCE_DIR" "$root/probe"
    printf 'run_id\tcontract\nscenario\tmapping-probe\nproduct_image\tproduct\ntools_image\ttools\nupstream_ip\t140.82.112.11\n' > "$IT_CONTROL_DIR/generations/g-current/mapping-fixture.tsv"
    printf 'run_id\tother\nscenario\tmapping-probe\nproduct_image\tproduct\ntools_image\ttools\nupstream_ip\t140.82.112.11\n' > "$IT_CONTROL_DIR/generations/g-old/mapping-fixture.tsv"
    [[ $mode != wrong-run ]] || MP_RUN_ID=other
    [[ $mode != wrong-ack ]] || MAPPING_ACK_GENERATION=g-old
    [[ $mode != missing-ack ]] || MAPPING_ACK_GENERATION=''
    [[ $mode != wrong-scenario ]] || printf 'run_id\tcontract\nscenario\tmapping-fallback\nproduct_image\tproduct\ntools_image\ttools\nupstream_ip\t140.82.112.11\n' > "$IT_CONTROL_DIR/generations/g-current/mapping-fixture.tsv"
    [[ $mode != wrong-image ]] || sed -i 's/tools_image\ttools/tools_image\tother/' "$IT_CONTROL_DIR/generations/g-current/mapping-fixture.tsv"
    if [[ $mode == existing-evidence ]]; then printf 'original\n' > "$root/probe/volume-owner.raw.log"; fi
    if [[ $mode == wrong-volume ]]; then fixture_volume=gm-other-mapping-evidence; else fixture_volume=gm-contract-mapping-evidence; fi
    resource_ledger_dir() { printf '%s\n' "$root/ledger"; }
    resource_ledger_load() {
        RESOURCE_LEDGER_ACTIVE=()
        [[ $mode != absent-volume ]] || return 0
        RESOURCE_LEDGER_ACTIVE["volume|$fixture_volume"]='1|mapping-probe|evidence|hash|digest|contract'
    }
    resource_verify_object() { [[ $1 == volume && $2 == gm-contract-mapping-evidence && $3 == mapping-probe && $4 == evidence && $5 == digest ]]; }
    if [[ $mode == existing-prepare ]]; then printf 'original\n' > "$IT_EVIDENCE_DIR/mapping-evidence-volume.txt"; fi
    mapping_evidence_volume_verify() {
        printf '%s\n' "$*" >> "$root/invocations"
        [[ ${1:-} == tools && ${2:-} == mapping-probe && ${3:-} == "$root/probe/volume-owner.raw.log" ]] || return 80
        printf 'fresh\nrun=contract\nscenario=mapping-probe\nvolume=gm-contract-mapping-evidence\n' > "$3"
    }
    mapping_probe_check_volume_owner profile product tools "$root/probe" || rc=$?
    [[ $rc == "$expected" ]] || return 1
    if [[ $mode == current || $mode == existing-prepare ]]; then
        [[ $(head -n 1 "$root/probe/volume-owner.raw.log") == fresh && -s $root/invocations ]] || return 1
        if [[ $mode == existing-prepare ]]; then [[ $(cat "$IT_EVIDENCE_DIR/mapping-evidence-volume.txt") == original ]]; fi
    else
        [[ ! -e $root/invocations ]] || return 1
        if [[ $mode == existing-evidence ]]; then [[ $(cat "$root/probe/volume-owner.raw.log") == original ]]; fi
    fi
)

failed=0
for spec in current:0 wrong-ack:80 missing-ack:80 wrong-run:80 wrong-scenario:80 wrong-image:80 wrong-volume:80 absent-volume:80 existing-evidence:80 existing-prepare:0; do
    volume_owner_case "${spec%:*}" "${spec#*:}" || { printf 'FAIL volume owner %s\n' "$spec"; failed=1; }
done
exit "$failed"
