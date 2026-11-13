#!/usr/bin/env bash
set -Eeuo pipefail
HERE=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$HERE/docker-mapping-assertions.sh"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
MAPPING_PROXY_AUTHORITY=github.com:443
before=$WORK/connect.before
after=$WORK/connect.log
valid=$'authority=github.com:443\tmode=reject\tdial_target=-\n'
printf 'previous\n' > "$before"

reject_connect_case() {
    local name=$1 expected=$2 suffix=$3 rc=0
    printf 'previous\n%s' "$suffix" > "$after"
    mapping_assert_reject_connect "$before" "$after" 1 || rc=$?
    if [[ $rc != "$expected" ]]; then
        printf '%s: expected %s got %s\n' "$name" "$expected" "$rc" >&2
        return 1
    fi
}

reject_connect_case valid-single 0 "$valid"
reject_connect_case trailing-empty-line 1 "${valid}"$'\n'
reject_connect_case trailing-many-empty-lines 1 "${valid}"$'\n\n'
reject_connect_case trailing-spaces 1 "${valid}"$'  \n'
reject_connect_case trailing-tabs 1 "${valid}"$'\t\n'
reject_connect_case count-mismatch 1 "${valid}${valid}"
printf 'previous\n%s%s' "$valid" "$valid" > "$after"
mapping_assert_reject_connect "$before" "$after" 2
