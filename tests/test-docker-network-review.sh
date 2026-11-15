#!/usr/bin/env bash
set -Eeuo pipefail
HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)

check_archive_mutation_detection() {
    [[ $(id -u) == 0 ]] || return 0
    local mutation rc repository_before repository_after
    repository_before=$(sha256sum "$HERE/../Dockerfile")
    for mutation in rewrite add; do
        rc=0
        ARCHIVE_MUTATION=$mutation bash "$HERE/test-docker-network.sh" --contract-case archived_source_is_readonly >/dev/null 2>&1 || rc=$?
        [[ $rc == 1 ]] || { printf 'FAIL: archive %s undetected (exit=%s)\n' "$mutation" "$rc"; return 1; }
    done
    repository_after=$(sha256sum "$HERE/../Dockerfile")
    [[ $repository_before == "$repository_after" ]] || { printf 'FAIL: repository Dockerfile modified\n'; return 1; }
    printf 'archive mutation detection PASS\n'
}

check_contract_case_arguments() {
    local argument rc
    for argument in missing unknown; do
        rc=0
        if [[ $argument == missing ]]; then
            bash "$HERE/test-docker-network.sh" --contract-case >/dev/null 2>&1 || rc=$?
        else
            bash "$HERE/test-docker-network.sh" --contract-case not-a-contract >/dev/null 2>&1 || rc=$?
        fi
        [[ $rc == 2 ]] || { printf 'FAIL: %s contract case exit=%s\n' "$argument" "$rc"; return 1; }
    done
    printf 'contract case arguments PASS\n'
}

check_archive_mutation_detection
check_contract_case_arguments
