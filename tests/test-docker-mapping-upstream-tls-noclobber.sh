#!/usr/bin/env bash
set -Eeuo pipefail
HERE=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$HERE/docker-mapping-probe.sh"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
MAPPING_UPSTREAM_HOST=github.com MAPPING_CLIENT_UPSTREAM_CA=/ca/upstream-ca.crt
MAPPING_UPSTREAM_HEALTH=mapping-upstream-ok MP_U=140.82.112.11
mapping_fixture_docker() {
    if [[ ${CURL_RC:-0} == 0 ]]; then
        printf '%s\n' "$MAPPING_UPSTREAM_HEALTH"
    else
        printf 'original curl output\n'
    fi
    return "${CURL_RC:-0}"
}
for kind in file symlink dangling; do
    for field in log exit; do
        evidence=$WORK/$kind-$field
        mkdir "$evidence"
        target=$evidence/upstream-tls.healthy.$field
        if [[ $kind == symlink ]]; then
            printf 'untouched\n' > "$evidence/outside"
            ln -s outside "$target"
        elif [[ $kind == dangling ]]; then
            ln -s absent "$target"
        else
            printf 'untouched\n' > "$target"
        fi
        rc=0
        mapping_probe_upstream_tls_request peer "$evidence" || rc=$?
        [[ $rc == 80 ]] || exit 1
        [[ ! -e $evidence/upstream-tls.healthy.log || $field == log ]] || exit 1
        [[ ! -e $evidence/upstream-tls.healthy.exit || $field == exit ]] || exit 1
        if [[ $kind == symlink ]]; then
            [[ -L $target && $(cat "$evidence/outside") == untouched ]] || exit 1
        elif [[ $kind == dangling ]]; then
            [[ -L $target && ! -e $target ]] || exit 1
        else
            [[ $(cat "$target") == untouched ]] || exit 1
        fi
    done
done
mkdir "$WORK/failed"
CURL_RC=7
rc=0
mapping_probe_upstream_tls_request peer "$WORK/failed" || rc=$?
[[ $rc == 80 && $(cat "$WORK/failed/upstream-tls.healthy.log") == 'original curl output' && $(cat "$WORK/failed/upstream-tls.healthy.exit") == 7 ]] || exit 1
printf 'upstream TLS noclobber and original failure evidence PASS\n'
