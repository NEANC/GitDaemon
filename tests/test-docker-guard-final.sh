#!/usr/bin/env bash
set -Eeuo pipefail
HERE=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$HERE/docker-network-guard.sh"
ROOT=$(mktemp -d)
trap 'rm -rf -- "$ROOT"' EXIT

docker() {
    case "$*" in
        *'ps -aq --filter'*|*'network ls -q --filter'*|*'volume ls -q --filter'*)
            if [[ ${QUERY_ERROR:-0} == 1 || ( ${QUERY_ERROR:-0} == network && $* == *'network ls -q --filter'* ) ]]; then return 1; fi
            [[ ${RESIDUAL:-0} == 0 ]] || printf 'owned-object\n'
            ;;
    esac
}

iptables-save() { return 0; }
resource_cleanup() { return 0; }
guard_remove_rules() { return 0; }
guard_write_recovery() { return 0; }
validation_environment_verify() { return 77; }

check_cleanup() {
    local name=$1 primary=$2 expected_exit=$3 expected_clean=$4 expected_residual=$5 rc=0
    E=$ROOT/$name RUN=guard RUNNER=gmtest CHILD='' GUARD_BOUND=0
    mkdir -p "$E/control"
    ( trap guard_cleanup EXIT; exit "$primary" ) || rc=$?
    [[ $rc == "$expected_exit" ]] || return 1
    [[ $(cat "$E/guard-final.tsv") == $(printf 'primary_exit\t%s\ncleanup_exit\t%s\nresidual_count\t%s' "$primary" "$expected_clean" "$expected_residual") ]] || return 1
    grep -qx "PRIMARY_EXIT=$primary" "$E/exit-status.txt"
    grep -qx "CLEANUP_EXIT=$expected_clean" "$E/exit-status.txt"
}

check_cleanup success 0 0 0 0
check_cleanup business_failure 17 17 0 0
RESIDUAL=1 check_cleanup residual 0 2 2 3
QUERY_ERROR=1 check_cleanup query_failure 0 2 2 unknown
QUERY_ERROR=network RESIDUAL=1 check_cleanup partial_query_failure 0 2 2 unknown
# 绑定环境漂移时不得向未知 Docker 端点枚举资源，残留状态必须为未知。
bound_environment_drift_is_unknown() {
    local rc=0
    E=$ROOT/bound_drift RUN=guard RUNNER=gmtest CHILD='' GUARD_BOUND=1
    GUARD_MANIFEST=manifest GUARD_ATTESTATION=attestation
    mkdir -p "$E/control"
    ( docker() { return 99; }; trap guard_cleanup EXIT; exit 0 ) || rc=$?
    [[ $rc == 2 ]] || return 1
    [[ $(cat "$E/guard-final.tsv") == $(printf 'primary_exit\t0\ncleanup_exit\t2\nresidual_count\tunknown') ]] || return 1
    grep -qx 'ENVIRONMENT_DRIFT=1' "$E/recovery.txt"
}
bound_environment_drift_is_unknown
E=$ROOT/integration_failure RUN=guard RUNNER=gmtest CHILD='' GUARD_BOUND=0
mkdir -p "$E/control"
printf 'INTEGRATION_CLEANUP_EXIT=2\n' > "$E/control/integration-status.txt"
rc=0
( trap guard_cleanup EXIT; exit 0 ) || rc=$?
[[ $rc == 2 && $(cat "$E/guard-final.tsv") == $(printf 'primary_exit\t0\ncleanup_exit\t2\nresidual_count\t0') ]]
printf 'guard final contract passed\n'
