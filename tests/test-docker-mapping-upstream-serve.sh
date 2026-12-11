#!/usr/bin/env bash
set -Eeuo pipefail
HERE=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$HERE/docker-mapping-fixture.sh"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

upstream_serve_records_completed_connection() (
    local rc=0
    mkdir -p "$WORK/healthy/assets/upstream/web" "$WORK/healthy/evidence" "$WORK/healthy/bin"
    printf '#!/bin/sh\nif [ ! -e "$MAPPING_EVIDENCE_ROOT/once" ]; then : > "$MAPPING_EVIDENCE_ROOT/once"; exit 0; fi\nexit 42\n' > "$WORK/healthy/bin/openssl"
    chmod +x "$WORK/healthy/bin/openssl"
    mapping_upstream_serve_script > "$WORK/healthy/serve.sh"
    PATH="$WORK/healthy/bin:$PATH" MAPPING_ASSET_ROOT="$WORK/healthy/assets" MAPPING_EVIDENCE_ROOT="$WORK/healthy/evidence" \
        timeout 1 sh "$WORK/healthy/serve.sh" >/dev/null 2>&1 || rc=$?
    [[ $rc == 80 && $(cat "$WORK/healthy/evidence/requests.log") == connection ]]
)

upstream_serve_does_not_count_failed_server() (
    local rc=0
    mkdir -p "$WORK/failed/assets/upstream/web" "$WORK/failed/evidence" "$WORK/failed/bin"
    printf '#!/bin/sh\nexit 42\n' > "$WORK/failed/bin/openssl"
    chmod +x "$WORK/failed/bin/openssl"
    mapping_upstream_serve_script > "$WORK/failed/serve.sh"
    PATH="$WORK/failed/bin:$PATH" MAPPING_ASSET_ROOT="$WORK/failed/assets" MAPPING_EVIDENCE_ROOT="$WORK/failed/evidence" \
        timeout 1 sh "$WORK/failed/serve.sh" >/dev/null 2>&1 || rc=$?
    [[ $rc == 80 ]] || { printf 'failed server returned %s, expected 80\n' "$rc" >&2; return 1; }
    [[ -f $WORK/failed/evidence/requests.log && ! -s $WORK/failed/evidence/requests.log ]]
)

failed=0
for test in upstream_serve_records_completed_connection upstream_serve_does_not_count_failed_server; do
    rc=0
    "$test" || rc=$?
    printf '%s EXIT=%s\n' "$test" "$rc"
    [[ $rc == 0 ]] || failed=1
done
exit "$failed"
