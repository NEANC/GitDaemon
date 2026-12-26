#!/usr/bin/env bash
set -Eeuo pipefail
HERE=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$HERE/docker-mapping-fixture.sh"
source "$HERE/docker-mapping-assertions.sh"
export IT_SOURCE_ONLY=1 IT_RUN_ID=run IT_NETWORK=gm-run-net
source "$HERE/test-docker-integration.sh"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
MAPPING_PROFILE=$WORK/profile.tsv
printf 'schema_version\t1\nrun_id\trun\ncidr\t140.82.112.0/24\ngateway\t140.82.112.1\nP\t140.82.112.10\nU\t140.82.112.11\nX\t140.82.112.12\nD\t140.82.112.13\nN\t140.82.112.14\nnetwork_name\tgm-run-m-net\nbridge\tmrun\n' > "$MAPPING_PROFILE"

write_evidence() {
    local case_name=$1 kind=$2 dir=$WORK/$1-$2 profile_sha
    profile_sha=$(sha256sum "$MAPPING_PROFILE")
    profile_sha=${profile_sha%% *}
    mkdir -p "$dir/control"
    printf 'run_id\trun\nscenario\tmapping-%s-%s\ngeneration\tgen-%s-%s\nnetwork_id\tnet\nimage_id\timage\nprofile_sha256\t%s\ninput_sha256\tinput\nmanifest_sha256\tmanifest\nunique_commit\tcommit\n' "$kind" "$case_name" "$case_name" "$kind" "$profile_sha" > "$dir/identity.tsv"
    printf 'commit\n' > "$dir/control/unique-commit"
    if [[ $case_name == dns-false-green ]]; then : > "$dir/control/snapshot.content"; else printf '140.82.112.14 github.com\n' > "$dir/control/snapshot.content"; fi
    printf 'commit refs/heads/main\n' > "$dir/refs.expected"
    cp "$dir/refs.expected" "$dir/refs.actual"
    printf 'commit\n' > "$dir/head.expected"
    cp "$dir/head.expected" "$dir/head.actual"
    printf '0\n' > "$dir/fsck.exit"
    printf '0\n' > "$dir/sync.exit"
    local reason='无地址快照，使用系统 DNS'
    if [[ $case_name == unreachable-map-system ]]; then reason='传输失败：直连加动态地址映射'; fi
    printf '%s\n%s\n' "$reason" "$MAPPING_ASSERT_MARK_SYSTEM" > "$dir/sync.log"
    printf 'github.com\tA\t140.82.112.11\ngithub.com\tAAAA\tNXDOMAIN\ngm-proxy\tA\t140.82.112.12\n' > "$dir/dns.txt"
    printf ';; ->>HEADER<<- opcode: QUERY, status: NOERROR, id: 1\n;; flags: qr aa; QUERY: 1, ANSWER: 1\ngithub.com. 0 IN A 140.82.112.11\n;; SERVER: 140.82.112.13#53\n' > "$dir/dig-github.com-A.txt"
    printf ';; ->>HEADER<<- opcode: QUERY, status: NXDOMAIN, id: 1\n;; flags: qr aa; QUERY: 1, ANSWER: 0\n;; SERVER: 140.82.112.13#53\n' > "$dir/dig-github.com-AAAA.txt"
    printf '0\n' > "$dir/dig-github.com-A.exit"
    printf '0\n' > "$dir/dig-github.com-AAAA.exit"
    printf 'accept\t0\nreject\t0\ntotal\t0\n' > "$dir/proxy.before"
    if [[ $kind == fallback ]]; then
        printf 'accept\t0\nreject\t1\ntotal\t1\n' > "$dir/proxy.after"
        printf 'authority=github.com:443\tmode=reject\tdial_target=-\n' > "$dir/connect.log"
    else
        cp "$dir/proxy.before" "$dir/proxy.after"
        : > "$dir/connect.log"
    fi
    : > "$dir/connect.before"
    printf '0\n' > "$dir/upstream.before"
    printf '1\n' > "$dir/upstream.after"
    if [[ $case_name == unreachable-map-system ]]; then
        printf '140.82.112.14\n' > "$dir/unreachable.txt"
        printf '7\n' > "$dir/unreachable.exit"
        printf 'curl: (7) Failed to connect to 140.82.112.14 port 443: Connection refused\n' > "$dir/unreachable.log"
    fi
    printf '1\n' > "$dir/judge.exit"
    printf 'dns\n' > "$dir/reject.layer"
}

check() {
    local case_name=$1 kind=$2 expected=$3 rc=0 dir=$WORK/$1-$2
    mapping_negative_case_evidence_accept "$case_name/$kind" run "mapping-$kind-$case_name" "gen-$case_name-$kind" manifest input "$dir" || rc=$?
    [[ $rc == "$expected" ]] || { printf '%s/%s expected=%s actual=%s\n' "$case_name" "$kind" "$expected" "$rc" >&2; return 1; }
}

case_contract() (
    local case_name=$1 kind=$2 dir=$WORK/$1-$2 name
    write_evidence "$case_name" "$kind"
    check "$case_name" "$kind" 0 || return 1
    for name in identity.tsv control/unique-commit sync.exit dig-github.com-A.exit dig-github.com-AAAA.txt refs.actual head.actual fsck.exit proxy.after judge.exit reject.layer; do
        mv "$dir/$name" "$dir/$name.saved"
        check "$case_name" "$kind" 80 || return 1
        mv "$dir/$name.saved" "$dir/$name"
    done
    printf '1\n' > "$dir/dig-github.com-A.exit"
    check "$case_name" "$kind" 80 || return 1
    write_evidence "$case_name" "$kind"
    printf '140.82.112.99\n' > "$dir/dig-github.com-A.txt"
    check "$case_name" "$kind" 80 || return 1
    write_evidence "$case_name" "$kind"
    printf '1\n' > "$dir/sync.exit"
    check "$case_name" "$kind" 1 || return 1
    write_evidence "$case_name" "$kind"
    printf 'other\n' > "$dir/head.actual"
    check "$case_name" "$kind" 1 || return 1
    write_evidence "$case_name" "$kind"
    printf 'other refs/heads/main\n' > "$dir/refs.actual"
    check "$case_name" "$kind" 1 || return 1
    write_evidence "$case_name" "$kind"
    printf '1\n' > "$dir/fsck.exit"
    check "$case_name" "$kind" 1 || return 1
    write_evidence "$case_name" "$kind"
    printf '0\n' > "$dir/judge.exit"
    check "$case_name" "$kind" 1 || return 1
    write_evidence "$case_name" "$kind"
    printf 'mapping\n' > "$dir/reject.layer"
    check "$case_name" "$kind" 1 || return 1
    write_evidence "$case_name" "$kind"
    if [[ $kind == fallback ]]; then
        : > "$dir/connect.log"
    else
        printf 'accept\t0\nreject\t1\ntotal\t1\n' > "$dir/proxy.after"
    fi
    check "$case_name" "$kind" 1 || return 1
    if [[ $case_name == unreachable-map-system ]]; then
        write_evidence "$case_name" "$kind"
        printf '28\n' > "$dir/unreachable.exit"
        check "$case_name" "$kind" 1 || return 1
        write_evidence "$case_name" "$kind"
        printf '140.82.112.99 github.com\n' > "$dir/control/snapshot.content"
        check "$case_name" "$kind" 1 || return 1
        mv "$dir/unreachable.exit" "$dir/unreachable.exit.saved"
        check "$case_name" "$kind" 80 || return 1
    fi
    write_evidence "$case_name" "$kind"
    printf 'other\n' > "$dir/control/unique-commit"
    check "$case_name" "$kind" 1 || return 1
    write_evidence "$case_name" "$kind"
    MAPPING_ASSERT_GENERATION=other MAPPING_ASSERT_PRODUCT=other
    check "$case_name" "$kind" 0
)

raw_contract() (
    local case_name=$1 kind=$2 dir=$WORK/$1-$2
    write_evidence "$case_name" "$kind"
    printf '%s\n' "$MAPPING_ASSERT_MARK_SYSTEM" > "$dir/sync.log"
    check "$case_name" "$kind" 1 || return 1
    write_evidence "$case_name" "$kind"
    printf '%s\n' '传输失败：直连加动态地址映射' "$MAPPING_ASSERT_MARK_MAPPING" "$MAPPING_ASSERT_MARK_SYSTEM" > "$dir/sync.log"
    check "$case_name" "$kind" 1 || return 1
    write_evidence "$case_name" "$kind"
    printf '1\n' > "$dir/dig-github.com-A.exit"
    check "$case_name" "$kind" 80 || return 1
    write_evidence "$case_name" "$kind"
    printf ';; ->>HEADER<<- opcode: QUERY, status: NOERROR, id: 1\n;; flags: qr aa; QUERY: 1, ANSWER: 1\ngithub.com. 0 IN A 140.82.112.99\n;; SERVER: 140.82.112.13#53\n' > "$dir/dig-github.com-A.txt"
    check "$case_name" "$kind" 1 || return 1
    write_evidence "$case_name" "$kind"
    printf 'github.com\tA\t140.82.112.99\ngithub.com\tAAAA\tNXDOMAIN\ngm-proxy\tA\t140.82.112.12\n' > "$dir/dns.txt"
    check "$case_name" "$kind" 1 || return 1
    write_evidence "$case_name" "$kind"
    printf 'other refs/heads/main\n' > "$dir/refs.expected"
    check "$case_name" "$kind" 1 || return 1
    write_evidence "$case_name" "$kind"
    printf 'other\n' > "$dir/head.expected"
    check "$case_name" "$kind" 1 || return 1
    write_evidence "$case_name" "$kind"
    printf '0\n' > "$dir/judge.exit"
    printf 'dns\n' > "$dir/reject.layer"
    check "$case_name" "$kind" 1 || return 1
    write_evidence "$case_name" "$kind"
    printf '1\n' > "$dir/judge.exit"
    printf 'mapping\n' > "$dir/reject.layer"
    check "$case_name" "$kind" 1 || return 1
    if [[ $kind == direct ]]; then
        write_evidence "$case_name" "$kind"
        printf 'authority=github.com:443\tmode=reject\tdial_target=-\n' > "$dir/connect.log"
        check "$case_name" "$kind" 1 || return 1
        write_evidence "$case_name" "$kind"
        printf 'authority=github.com:443\tmode=reject\tdial_target=-\n' > "$dir/connect.before"
        check "$case_name" "$kind" 1 || return 1
    fi
    write_evidence "$case_name" "$kind"
    printf 'generation\told\n' >> "$dir/identity.tsv"
    check "$case_name" "$kind" 80 || return 1
    write_evidence "$case_name" "$kind"
    printf 'generation\tgen-old\n' > "$dir/identity.tsv"
    check "$case_name" "$kind" 80 || return 1
    write_evidence "$case_name" "$kind"
    check "$case_name" "$kind" 0 || return 1
    local rc=0
    mapping_negative_case_evidence_accept "$case_name/$kind" run "mapping-$kind-$case_name" gen-old manifest input "$dir" || rc=$?
    [[ $rc == 80 ]]
)

check_binding() (
    local case_name=$1 kind=$2 dir=$WORK/$1-$2 rc=0
    mapping_negative_case_evidence_accept "$case_name/$kind" run "mapping-$kind-$case_name" "gen-$case_name-$kind" other input "$dir" || rc=$?
    [[ $rc == 80 ]] || return 1
    rc=0
    mapping_negative_case_evidence_accept "$case_name/$kind" run "mapping-$kind-$case_name" "gen-$case_name-$kind" manifest other "$dir" || rc=$?
    [[ $rc == 80 ]]
)

dispatch() (
    local case_name=$1 kind=$2 name rc=0 called=$IT_EVIDENCE_DIR/called-$1-$2
    IT_NEGATIVE_SEEN=()
    integration_run_input_prepare || return 1
    [[ $IT_EVIDENCE_DIR == "$WORK/dispatch" && $IT_CONTROL_DIR == "$WORK/dispatch/control" ]] || return 1
    printf 'run_id\t%s\nmanifest_sha256\t%s\ninput_sha256\t%s\n' "$IT_RUN_ID" "$DISPATCH_MANIFEST_SHA" "$DISPATCH_INPUT_SHA" | cmp -s - "$IT_CONTROL_DIR/mapping-run-input.tsv" || return 1
    mapping_negative_run() {
        [[ $1 == "$case_name" && $2 == "$kind" ]] || return 80
        printf '%s\n' "$*" > "$called"
        return 80
    }
    for name in manifest inputs.sha256 inputs.sha256.digest; do
        mv "$IT_EVIDENCE_DIR/$name" "$IT_EVIDENCE_DIR/$name.saved"
        IT_NEGATIVE_SEEN=()
        FIXTURE_FAILURES=0
        check_mapping_negative "$case_name" "$case_name/$kind" "$kind" || return 1
        [[ ! -e $called && ! -e $IT_CONTROL_DIR/mapping-negative-matrix.tsv && ${IT_NEGATIVE_SEEN[$case_name/$kind]:-} == 1 && $FIXTURE_FAILURES == 1 ]] || return 1
        mv "$IT_EVIDENCE_DIR/$name.saved" "$IT_EVIDENCE_DIR/$name"
    done
    IT_NEGATIVE_SEEN=()
    FIXTURE_FAILURES=0
    check_mapping_negative "$case_name" "$case_name/$kind" "$kind" || rc=$?
    [[ $rc == 0 && -s $called && ! -e $IT_CONTROL_DIR/mapping-negative-matrix.tsv && ${IT_NEGATIVE_SEEN[$case_name/$kind]:-} == 1 && $FIXTURE_FAILURES == 1 ]] || return 1
    printf 'run_id\t%s\nmanifest_sha256\t%s\ninput_sha256\t%s\n' "$IT_RUN_ID" "$DISPATCH_MANIFEST_SHA" "$DISPATCH_INPUT_SHA" | cmp -s - "$IT_CONTROL_DIR/mapping-run-input.tsv"
)

failed=0
IT_EVIDENCE_DIR=$WORK/dispatch
IT_CONTROL_DIR=$IT_EVIDENCE_DIR/control
GUARD_RUNNER_MANIFEST=$IT_EVIDENCE_DIR/manifest
MAPPING_MANIFEST=$GUARD_RUNNER_MANIFEST
VE_RUN_ID=$IT_RUN_ID
mkdir -p "$IT_CONTROL_DIR"
printf 'manifest\n' > "$GUARD_RUNNER_MANIFEST"
sha256sum "$GUARD_RUNNER_MANIFEST" > "$IT_EVIDENCE_DIR/inputs.sha256"
sha256sum "$IT_EVIDENCE_DIR/inputs.sha256" | cut -d' ' -f1 > "$IT_EVIDENCE_DIR/inputs.sha256.digest"
mapping_scenario_input_facts() { printf '0 644\n'; }
integration_run_input_prepare
DISPATCH_MANIFEST_SHA=$(mapping_scenario_hash_of "$GUARD_RUNNER_MANIFEST")
DISPATCH_INPUT_SHA=$(mapping_scenario_frozen_input_hash "$IT_EVIDENCE_DIR")
for case_name in dns-false-green unreachable-map-system; do
    for kind in fallback direct; do
        (unset MAPPING_MANIFEST; case_contract "$case_name" "$kind") || failed=1
        (unset MAPPING_MANIFEST; raw_contract "$case_name" "$kind") || failed=1
        (unset MAPPING_MANIFEST; check_binding "$case_name" "$kind") || failed=1
        dispatch "$case_name" "$kind" || failed=1
    done
done
exit "$failed"
