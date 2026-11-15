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
    if [[ $mode == existing-exit ]]; then printf 'original\n' > "$root/probe/volume-owner.raw.log.exit"; fi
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
        printf 'payload-append\nowner=10001:10001\nwrite=PASS\nfifo=PASS\n' > "$3"
        printf '0\n' > "$3.exit"
    }
    mapping_probe_check_volume_owner profile product tools "$root/probe" || rc=$?
    [[ $rc == "$expected" ]] || return 1
    if [[ $mode == current || $mode == existing-prepare ]]; then
        [[ $(head -n 1 "$root/probe/volume-owner.raw.log") == payload-append && -s $root/invocations ]] || return 1
        if [[ $mode == existing-prepare ]]; then [[ $(cat "$IT_EVIDENCE_DIR/mapping-evidence-volume.txt") == original ]]; fi
    else
        [[ ! -e $root/invocations ]] || return 1
        if [[ $mode == existing-evidence ]]; then [[ $(cat "$root/probe/volume-owner.raw.log") == original ]]; fi
        if [[ $mode == existing-exit ]]; then [[ $(cat "$root/probe/volume-owner.raw.log.exit") == original ]]; fi
    fi
)

# 仅用边界替身复核挂载对象、真实退出码与证据目标，不接触 Docker。
volume_helper_case() (
    local mode=$1 expected=$2 root rc=0
    root=$(mktemp -d)
    trap 'rm -rf "$root"' EXIT
    IT_EVIDENCE_DIR=$root
    MP_RUN_ID=contract
    mapping_evidence_volume() { printf 'gm-contract-mapping-evidence\n'; }
    mapping_fixture_run_id() { printf 'contract\n'; }
    resource_ledger_dir() { printf '%s\n' "$root/ledger"; }
    resource_create_register() { RESOURCE_CREATED_ID=container-id; }
    resource_remove() { printf '%s\n' "$*" > "$root/removed"; }
    resource_docker() {
        case $1 in
            inspect)
                [[ ${2:-} == -f && ${4:-} == container-id &&
                    $3 == '{{range .Mounts}}{{if eq .Name "gm-contract-mapping-evidence"}}{{.Name}}|{{.Destination}}|{{.RW}}{{println}}{{end}}{{end}}' ]] || return 1
                if [[ $mode == split-mount ]]; then
                    printf 'gm-contract-mapping-evidence|/else|true\n'
                else
                    printf 'gm-contract-mapping-evidence|/ev|true\n'
                fi ;;
            start)
                printf 'payload-append\nuid=10001 gid=10001\nowner=10001:10001\nwrite=PASS\nfifo=PASS\n'
                printf 'diagnostic stderr\n' >&2
                [[ $mode != failed-start ]] || return 42 ;;
        esac
    }
    if [[ $mode == existing-exit ]]; then printf 'original\n' > "$root/volume-owner.raw.log.exit"; fi
    mapping_evidence_volume_verify tools mapping-probe "$root/volume-owner.raw.log" || rc=$?
    [[ $rc == "$expected" ]] || return 1
    case $mode in
        split-mount) [[ ! -e $root/volume-owner.raw.log && -e $root/removed ]] && return 0 ;;
        failed-start)
            [[ $(cat "$root/volume-owner.raw.log.exit") == 42 ]] &&
                grep -Fxq 'diagnostic stderr' "$root/volume-owner.raw.log" &&
                [[ -e $root/removed ]] && return 0 ;;
        existing-exit)
            [[ $(cat "$root/volume-owner.raw.log.exit") == original && ! -e $root/volume-owner.raw.log && ! -e $root/removed ]] && return 0 ;;
        current)
            [[ $(cat "$root/volume-owner.raw.log.exit") == 0 && -e $root/removed ]] && return 0 ;;
    esac
    return 1
)

failed=0
for spec in current:0 wrong-ack:80 missing-ack:80 wrong-run:80 wrong-scenario:80 wrong-image:80 wrong-volume:80 absent-volume:80 existing-evidence:80 existing-exit:80 existing-prepare:0; do
    volume_owner_case "${spec%:*}" "${spec#*:}" || { printf 'FAIL volume owner %s\n' "$spec"; failed=1; }
done
for spec in split-mount:80 failed-start:80 existing-exit:80 current:0; do
    volume_helper_case "${spec%:*}" "${spec#*:}" || { printf 'FAIL volume helper %s\n' "$spec"; failed=1; }
done
exit "$failed"
