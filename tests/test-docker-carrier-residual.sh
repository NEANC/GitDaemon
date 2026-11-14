#!/usr/bin/env bash
# 载体外层残留判定契约：实时查询私有 daemon、进程与固定路径边界，回执只作佐证。
set -Eeuo pipefail
HERE=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$HERE/docker-validation-carrier.sh"
carrier_host_machine_id() { printf '0123456789abcdef0123456789abcdef\n'; }
carrier_host_boot_id() { printf 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee\n'; }

# 清理本轮临时目录与注入进程。
case_cleanup() {
    [[ -z ${ROUND_PID:-} ]] || kill -TERM "$ROUND_PID" 2>/dev/null || true
    [[ -z ${dir:-} ]] || rm -rf -- "$dir"
}
trap case_cleanup EXIT

# 构造固定 22 键状态、零值回执、guard 三键与可替换外部边界。
new_case() {
    dir=$(mktemp -d) || return 1
    state=$dir/state/contract/state.tsv
    evidence=$dir/state/contract/evidence
    mkdir -p "$evidence/control/resources" "$dir/run" \
        "$dir/state/contract/host-before" "$dir/state/contract/host-after" || return 1
    : > "$dir/state/contract/host-before/complete"
    : > "$dir/state/contract/host-after/complete"
    : > "$evidence/control/resources/ledger.tsv"
    : > "$evidence/recorder.log"
    {
        printf 'schema_version\t1\nrun_id\tcontract\n'
        printf 'host_machine_id\t%s\nhost_boot_id\t%s\n' "$(carrier_host_machine_id)" "$(carrier_host_boot_id)"
        printf 'holder_pid\t31337\nholder_start_ticks\t888\n'
        printf 'netns_device\t4\nnetns_inode\t4001\nmntns_device\t4\nmntns_inode\t4002\n'
        printf 'dockerd_pid\t31338\ndockerd_start_ticks\t889\ndaemon_id\ttest-daemon\n'
        printf 'docker_endpoint\tunix://%s/run/contract/docker.sock\n' "$dir"
        printf 'socket_realpath\t%s/run/contract/docker.sock\n' "$dir"
        printf 'socket_device\t1\nsocket_inode\t2\nsocket_uid\t0\nsocket_gid\t1000\n'
        printf 'data_root\t%s/state/contract/docker-data\nexec_root\t%s/run/contract/docker-exec\n' "$dir" "$dir"
        printf 'approval_sha256\t%s\n' "$(printf 'a%.0s' {1..64})"
    } > "$state" || return 1
    chmod 600 "$state" || return 1
    printf 'run_id\tcontract\ncontainer\t0\nnetwork\t0\nvolume\t0\n' > "$evidence/control/private-residual.tsv"
    printf 'primary_exit\t0\ncleanup_exit\t0\nresidual_count\t0\n' > "$evidence/guard-final.tsv"
    carrier_file_facts() { printf '0 600\n'; }
    carrier_state_root() { printf '%s/state\n' "$dir"; }
    carrier_runtime_root() { printf '%s/run\n' "$dir"; }
    carrier_process_alive() { [[ ${ALIVE_PID:-} == "$1" ]]; }
    carrier_proc_starttime() { [[ ${ALIVE_PID:-} == "$1" ]] || return 1; printf '%s\n' "${ALIVE_START:-888}"; }
    carrier_process_pids() { printf '%s\n' "$$"; }
    carrier_daemon_id() { [[ ${DAEMON_MODE:-ok} == ok ]] || return 1; printf 'test-daemon\n'; }
    carrier_private_query() {
        [[ ${QUERY_MODE:-ok} != fail ]] || return 2
        if [[ ${QUERY_MODE:-ok} == objects && $2 == container ]]; then printf 'object-1\n'; fi
    }
    carrier_finalize() { printf 'published\n' > "$evidence/control/mapping-full-summary.tsv"; }
}

# 断言最终状态文件中的精确字段。
assert_status_field() {
    grep -Fqx "$(printf '%s\t%s' "$2" "$3")" "$1"
}

# 断言未发布最终汇总且残留字段不是伪造零。
assert_blocked() {
    local status=$evidence/control/carrier-final.tsv
    [[ ! -e $evidence/control/mapping-full-summary.tsv ]] || return 1
    [[ -f $status ]] || return 1
    ! grep -Fqx $'carrier_residual_count\t0' "$status"
}

case_success_publishes_summary() {
    new_case || return 1
    local rc=0
    carrier_write_final "$evidence" 0 0 0 0 "$state" || rc=$?
    [[ $rc == 0 && -f $evidence/control/mapping-full-summary.tsv ]] || return 1
    assert_status_field "$evidence/control/carrier-final.tsv" carrier_cleanup_exit 0 || return 1
    assert_status_field "$evidence/control/carrier-final.tsv" carrier_residual_count 0 || return 1
    assert_status_field "$evidence/control/carrier-final.tsv" host_unchanged PASS
}

# 回执不是零值的决定者：缺失回执仍由实时查询与终止边界决定。
case_missing_receipt_is_not_authoritative() {
    new_case || return 1
    rm -- "$evidence/control/private-residual.tsv"
    local rc=0
    carrier_write_final "$evidence" 0 0 0 0 "$state" || rc=$?
    [[ $rc == 0 && -f $evidence/control/mapping-full-summary.tsv ]] || return 1
    assert_status_field "$evidence/control/carrier-final.tsv" carrier_residual_count 0
}

# 回执写零但私有 daemon 仍有同轮容器：必须按实时枚举计为残留并阻断汇总。
case_same_round_object_blocks_summary() {
    new_case || return 1
    QUERY_MODE=objects
    local rc=0 count
    carrier_write_final "$evidence" 0 0 0 0 "$state" || rc=$?
    [[ $rc != 0 ]] || return 1
    count=$(carrier_residual_count "$state" "$evidence") || return 1
    [[ $count == 1 ]] || { printf 'object count=%s\n' "$count"; return 1; }
    assert_status_field "$evidence/control/carrier-final.tsv" carrier_residual_count 1 || return 1
    assert_blocked
}

# 私有 daemon 存活但查询失败：不得解释为零。
case_live_daemon_query_failure_is_unknown() {
    new_case || return 1
    mkdir -p "$dir/run/contract"; : > "$dir/run/contract/docker.sock"
    ALIVE_PID=31338 ALIVE_START=889 QUERY_MODE=fail
    local rc=0
    carrier_write_final "$evidence" 0 0 0 0 "$state" || rc=$?
    [[ $rc != 0 ]] || return 1
    assert_status_field "$evidence/control/carrier-final.tsv" carrier_residual_count unknown || return 1
    assert_blocked
}

# 端点可达但 daemon 身份不是登记身份：不得解释为零。
case_daemon_identity_mismatch_is_unknown() {
    new_case || return 1
    DAEMON_MODE=wrong
    local rc=0
    carrier_write_final "$evidence" 0 0 0 0 "$state" || rc=$?
    [[ $rc != 0 ]] || return 1
    assert_status_field "$evidence/control/carrier-final.tsv" carrier_residual_count unknown || return 1
    assert_blocked
}

# 回执与实时枚举矛盾：回执不能把有对象的 daemon 说成零。
case_receipt_conflict_is_unknown() {
    new_case || return 1
    printf 'run_id\tcontract\ncontainer\t1\nnetwork\t0\nvolume\t0\n' > "$evidence/control/private-residual.tsv"
    local rc=0
    carrier_write_final "$evidence" 0 0 0 0 "$state" || rc=$?
    [[ $rc != 0 ]] || return 1
    assert_status_field "$evidence/control/carrier-final.tsv" carrier_residual_count unknown || return 1
    assert_blocked
}

# 除两个固定 PID 外，命令行携带本轮运行时根的存活进程同样计入残留。
case_round_process_residue_blocks_summary() {
    new_case || return 1
    bash -c 'for i in {1..200}; do sleep 0.1; done' carrier "$dir/run/contract" >/dev/null 2>&1 &
    ROUND_PID=$!
    local attempt result=0 count rc=0
    for ((attempt=0; attempt<100; attempt++)); do
        if [[ -s /proc/$ROUND_PID/cmdline ]]; then break; fi
        sleep 0.05
    done
    carrier_process_pids() { printf '%s\n%s\n' "$$" "$ROUND_PID"; }
    carrier_process_cmdline() { tr '\0' ' ' < "/proc/$1/cmdline" 2>/dev/null; }
    carrier_write_final "$evidence" 0 0 0 0 "$state" || rc=$?
    [[ $rc != 0 ]] || result=1
    count=$(carrier_residual_count "$state" "$evidence") || result=1
    [[ $count == 1 ]] || { printf 'process count=%s\n' "$count"; result=1; }
    assert_status_field "$evidence/control/carrier-final.tsv" carrier_residual_count 1 || result=1
    assert_blocked || result=1
    kill -TERM "$ROUND_PID" 2>/dev/null || true
    wait "$ROUND_PID" 2>/dev/null || true
    ROUND_PID=''
    return "$result"
}

# socket、运行目录与 exec-root 任一残留都必须计入，而不是只看回执。
case_socket_and_runtime_residue_are_counted() {
    new_case || return 1
    mkdir -p "$dir/run/contract/docker-exec"; : > "$dir/run/contract/docker.sock"
    local rc=0 count
    count=$(carrier_residual_count "$state" "$evidence") || return 1
    [[ $count == 3 ]] || { printf 'path count=%s\n' "$count"; return 1; }
    carrier_write_final "$evidence" 0 0 0 0 "$state" || rc=$?
    [[ $rc != 0 ]] || return 1
    assert_status_field "$evidence/control/carrier-final.tsv" carrier_residual_count 3 || return 1
    assert_blocked
}

# 状态目录中的非保留项计入残留，证据文件与 host 快照不计入。
case_unexpected_state_entry_is_counted() {
    new_case || return 1
    : > "$dir/state/contract/leftover.pid"
    local rc=0 count
    count=$(carrier_residual_count "$state" "$evidence") || return 1
    [[ $count == 1 ]] || { printf 'state count=%s\n' "$count"; return 1; }
    carrier_write_final "$evidence" 0 0 0 0 "$state" || rc=$?
    [[ $rc != 0 ]] || return 1
    assert_status_field "$evidence/control/carrier-final.tsv" carrier_residual_count 1 || return 1
    assert_blocked
}

# 固定 PID 被复用且启动时间不符，无法确认是本轮进程时必须 unknown。
case_reused_pid_start_time_is_unknown() {
    new_case || return 1
    ALIVE_PID=31337 ALIVE_START=999
    local rc=0
    carrier_write_final "$evidence" 0 0 0 0 "$state" || rc=$?
    [[ $rc != 0 ]] || return 1
    assert_status_field "$evidence/control/carrier-final.tsv" carrier_residual_count unknown || return 1
    assert_blocked
}

# daemon 已终止且 socket、data-root、exec-root 同时消失：由终止边界判定为零，
# 此时查询不可达不等于把失败解释成零。
case_retired_daemon_boundary_is_zero() {
    new_case || return 1
    QUERY_MODE=fail
    local rc=0
    carrier_write_final "$evidence" 0 0 0 0 "$state" || rc=$?
    [[ $rc == 0 && -f $evidence/control/mapping-full-summary.tsv ]] || return 1
    assert_status_field "$evidence/control/carrier-final.tsv" carrier_residual_count 0
}

# cleanup 未成功时最终字段必须保持 unknown，不得发布汇总。
case_cleanup_failure_keeps_unknown() {
    new_case || return 1
    local rc=0
    carrier_write_final "$evidence" 0 80 0 0 "$state" || rc=$?
    [[ $rc != 0 ]] || return 1
    assert_status_field "$evidence/control/carrier-final.tsv" carrier_residual_count unknown || return 1
    assert_blocked
}

# cleanup 的私有端点复核遇到对象或查询失败时必须停止且不销毁 holder。
case_cleanup_rechecks_private_endpoint() {
    local rc=0 expected=$1
    new_case || return 1
    carrier_holder_verify() { carrier_state_load "$1"; }
    carrier_effect() { printf 'internal-cleanup\n' >> "$dir/order"; }
    carrier_stop_process() { printf 'stop:%s\n' "$1" >> "$dir/order"; }
    carrier_wait_process() { :; }
    carrier_proc_starttime() { printf '888\n'; }
    carrier_private_query() {
        [[ $1 == "unix://$dir/run/contract/docker.sock" && $3 == contract ]] || return 2
        printf '%s\n' "$2" >> "$dir/queries"
        if [[ $expected == failure && $2 == network ]]; then return 2; fi
        if [[ $expected == object && $2 == network ]]; then printf 'same-round-network\n'; fi
        return 0
    }
    carrier_cleanup "$state" "$evidence" || rc=$?
    [[ $rc == 80 && -f $dir/order && $(cat "$dir/order") == internal-cleanup ]] || return 1
    [[ -f $dir/queries && $(cat "$dir/queries") == $'container\nnetwork' ]] || return 1
    carrier_write_final "$evidence" 0 "$rc" 0 0 "$state" && return 1
    assert_status_field "$evidence/control/carrier-final.tsv" carrier_residual_count unknown || return 1
    assert_blocked
}

failed=0
for name in success_publishes_summary missing_receipt_is_not_authoritative \
    same_round_object_blocks_summary live_daemon_query_failure_is_unknown \
    daemon_identity_mismatch_is_unknown receipt_conflict_is_unknown \
    round_process_residue_blocks_summary socket_and_runtime_residue_are_counted \
    unexpected_state_entry_is_counted reused_pid_start_time_is_unknown \
    retired_daemon_boundary_is_zero cleanup_failure_keeps_unknown; do
    rc=0
    ( "case_$name" ) || rc=$?
    printf '%s EXIT=%s\n' "$name" "$rc"
    [[ $rc == 0 ]] || failed=1
done
for name in object failure; do
    rc=0
    ( case_cleanup_rechecks_private_endpoint "$name" ) || rc=$?
    printf 'recheck-%s EXIT=%s\n' "$name" "$rc"
    [[ $rc == 0 ]] || failed=1
done
exit "$failed"
