#!/usr/bin/env bash
set -Eeuo pipefail
HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)

check_nonroot() {
    id() { printf '1000\n'; }
    export -f id
    local rc=0
    command bash "$HERE/test-docker-network-review.sh" >/dev/null 2>&1 || rc=$?
    unset -f id
    [[ $rc == 77 ]] || { printf 'FAIL: nonroot exit=%s\n' "$rc"; return 1; }
}

check_unrelated_exit_one() {
    id() { printf '0\n'; }
    bash() {
        if [[ ${1:-} == */test-docker-network.sh ]]; then
            [[ $# == 3 && $3 == archived_source_is_readonly ]] || return 2
            [[ -n ${ARCHIVE_MUTATION:-} ]] || return 0
            printf 'unrelated failure\n'
            return 1
        fi
        command bash "$@"
    }
    export -f id bash
    local rc=0 output
    output=$(command bash "$HERE/test-docker-network-review.sh" 2>&1) || rc=$?
    unset -f id bash
    [[ $rc != 0 ]] || { printf 'FAIL: unrelated exit 1 accepted: %s\n' "$output"; return 1; }
}

check_failed_baseline() {
    id() { printf '0\n'; }
    bash() {
        if [[ ${1:-} == */test-docker-network.sh ]]; then
            [[ $# == 3 && $3 == archived_source_is_readonly ]] || return 2
            if [[ -z ${ARCHIVE_MUTATION:-} ]]; then return 1; fi
            printf 'archive source digest changed: evidence=/tmp/example\n'
            return 1
        fi
        command bash "$@"
    }
    export -f id bash
    local rc=0
    command bash "$HERE/test-docker-network-review.sh" >/dev/null 2>&1 || rc=$?
    unset -f id bash
    [[ $rc != 0 ]] || { printf 'FAIL: failed baseline accepted\n'; return 1; }
}

check_unrelated_guard_failure() {
    id() { printf '0\n'; }
    bash() {
        if [[ ${1:-} == */test-docker-network.sh ]]; then
            [[ $# == 3 && $3 == archived_source_is_readonly ]] || return 2
            [[ -n ${ARCHIVE_MUTATION:-} ]] || return 0
            printf 'archive guard failed: exit=9 evidence=/tmp/example\n'
            return 1
        fi
        command bash "$@"
    }
    export -f id bash
    local rc=0
    command bash "$HERE/test-docker-network-review.sh" >/dev/null 2>&1 || rc=$?
    unset -f id bash
    [[ $rc != 0 ]] || { printf 'FAIL: unrelated guard failure accepted\n'; return 1; }
}

check_ambiguous_diagnostic() {
    id() { printf '0\n'; }
    bash() {
        if [[ ${1:-} == */test-docker-network.sh ]]; then
            [[ $# == 3 ]] || return 2
            [[ $3 == archived_source_is_readonly ]] || return 2
            [[ -n ${ARCHIVE_MUTATION:-} ]] || return 0
            printf 'archive source modified or guard failed: exit=7 evidence=/tmp/example\n'
            return 1
        fi
        command bash "$@"
    }
    export -f id bash
    local rc=0 output
    output=$(command bash "$HERE/test-docker-network-review.sh" 2>&1) || rc=$?
    unset -f id bash
    [[ $rc != 0 ]] || { printf 'FAIL: ambiguous diagnostic accepted: %s\n' "$output"; return 1; }
}

check_nonroot
check_unrelated_exit_one
check_failed_baseline
check_unrelated_guard_failure
check_ambiguous_diagnostic
printf 'network review contract PASS\n'
