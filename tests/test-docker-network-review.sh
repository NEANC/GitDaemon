#!/usr/bin/env bash
set -Eeuo pipefail
HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)

check_archive_mutation_detection() {
    [[ $(id -u) == 0 ]] || return 0
    local rc=0
    cp() {
        command cp "$@"
        if [[ ${*: -1} == */source/ ]]; then
            printf 'mutation\n' >> "$HERE/../Dockerfile"
        fi
    }
    export -f cp
    bash "$HERE/test-docker-network.sh" --contract-case archived_source_is_readonly >/dev/null 2>&1 || rc=$?
    unset -f cp
    [[ $rc != 0 ]] || { printf 'FAIL: archive mutation undetected\n'; return 1; }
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
        [[ $rc != 0 ]] || { printf 'FAIL: %s contract case accepted\n' "$argument"; return 1; }
    done
    printf 'contract case arguments PASS\n'
}

check_archive_mutation_detection
check_contract_case_arguments
