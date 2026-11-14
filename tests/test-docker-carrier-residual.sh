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

# 构造固定 22 键状态、清理阶段核验记录、guard 三键与可替换外部边界。
new_case() {
    local run=${1:-contract}
    dir=$(mktemp -d) || return 1
    state=$dir/state/$run/state.tsv
    evidence=$dir/state/$run/evidence
    mkdir -p "$evidence/control/resources" "$dir/run" \
        "$dir/state/$run/host-before" "$dir/state/$run/host-after" || return 1
    : > "$dir/state/$run/host-before/complete"
    : > "$dir/state/$run/host-after/complete"
    : > "$evidence/control/resources/ledger.tsv"
    : > "$evidence/recorder.log"
    {
        printf 'schema_version\t1\nrun_id\t%s\n' "$run"
        printf 'host_machine_id\t%s\nhost_boot_id\t%s\n' "$(carrier_host_machine_id)" "$(carrier_host_boot_id)"
        printf 'holder_pid\t31337\nholder_start_ticks\t888\n'
        printf 'netns_device\t4\nnetns_inode\t4001\nmntns_device\t4\nmntns_inode\t4002\n'
        printf 'dockerd_pid\t31338\ndockerd_start_ticks\t889\ndaemon_id\ttest-daemon\n'
        printf 'docker_endpoint\tunix://%s/run/%s/docker.sock\n' "$dir" "$run"
        printf 'socket_realpath\t%s/run/%s/docker.sock\n' "$dir" "$run"
        printf 'socket_device\t1\nsocket_inode\t2\nsocket_uid\t0\nsocket_gid\t1000\n'
        printf 'data_root\t%s/state/%s/docker-data\nexec_root\t%s/run/%s/docker-exec\n' "$dir" "$run" "$dir" "$run"
        printf 'approval_sha256\t%s\n' "$(printf 'a%.0s' {1..64})"
    } > "$state" || return 1
    chmod 600 "$state" || return 1
    {
        printf 'run_id\t%s\ndaemon_id\ttest-daemon\n' "$run"
        printf 'enumerated_at_epoch\t1700000000\ncontainer\t0\nnetwork\t0\nvolume\t0\n'
    } > "$evidence/control/private-residual.tsv"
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

# 清理阶段的核验记录是零值的必要条件：缺失记录时即使查询成功也不得写零。
case_missing_receipt_is_unknown() {
    new_case || return 1
    rm -- "$evidence/control/private-residual.tsv"
    local rc=0
    carrier_write_final "$evidence" 0 0 0 0 "$state" || rc=$?
    [[ $rc != 0 ]] || return 1
    assert_status_field "$evidence/control/carrier-final.tsv" carrier_residual_count unknown || return 1
    assert_blocked
}

# 核验记录必须绑定当前 run 与 daemon；其他 daemon 的记录不能支撑零值。
case_receipt_bound_to_other_daemon_is_unknown() {
    new_case || return 1
    {
        printf 'run_id\tcontract\ndaemon_id\tother-daemon\n'
        printf 'enumerated_at_epoch\t1700000000\ncontainer\t0\nnetwork\t0\nvolume\t0\n'
    } > "$evidence/control/private-residual.tsv"
    local rc=0
    carrier_write_final "$evidence" 0 0 0 0 "$state" || rc=$?
    [[ $rc != 0 ]] || return 1
    assert_status_field "$evidence/control/carrier-final.tsv" carrier_residual_count unknown || return 1
    assert_blocked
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
    printf 'run_id\tcontract\ndaemon_id\ttest-daemon\nenumerated_at_epoch\t1700000000\ncontainer\t1\nnetwork\t0\nvolume\t0\n' > "$evidence/control/private-residual.tsv"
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

# holder namespace 内的进程即使命令行不含本轮路径，也必须按 namespace inode 归属计入。
case_namespace_process_without_round_path_is_counted() {
    new_case || return 1
    bash -c 'for i in {1..200}; do sleep 0.1; done' >/dev/null 2>&1 &
    ROUND_PID=$!
    local attempt result=0 count rc=0
    for ((attempt=0; attempt<100; attempt++)); do
        if [[ -s /proc/$ROUND_PID/cmdline ]]; then break; fi
        sleep 0.05
    done
    carrier_process_pids() { printf '%s\n%s\n' "$$" "$ROUND_PID"; }
    carrier_process_netns_inode() { [[ $1 == "$ROUND_PID" ]] && printf '4001\n'; return 0; }
    carrier_process_mntns_inode() { [[ $1 == "$ROUND_PID" ]] && printf '4002\n'; return 0; }
    carrier_process_cmdline() { tr '\0' ' ' < "/proc/$1/cmdline" 2>/dev/null; }
    carrier_write_final "$evidence" 0 0 0 0 "$state" || rc=$?
    [[ $rc != 0 ]] || result=1
    count=$(carrier_residual_count "$state" "$evidence") || result=1
    [[ $count == 1 ]] || { printf 'namespace count=%s\n' "$count"; result=1; }
    assert_status_field "$evidence/control/carrier-final.tsv" carrier_residual_count 1 || result=1
    assert_blocked || result=1
    kill -TERM "$ROUND_PID" 2>/dev/null || true
    wait "$ROUND_PID" 2>/dev/null || true
    ROUND_PID=''
    return "$result"
}

# run a 与并存的 run ab 不能因前缀相同而互相误计。
case_run_prefix_does_not_cross_count() {
    new_case a || return 1
    bash -c 'for i in {1..200}; do sleep 0.1; done' x "$dir/run/ab" gitdaemon-ab >/dev/null 2>&1 &
    ROUND_PID=$!
    local attempt result=0 count rc=0
    for ((attempt=0; attempt<100; attempt++)); do
        if [[ -s /proc/$ROUND_PID/cmdline ]]; then break; fi
        sleep 0.05
    done
    carrier_process_pids() { printf '%s\n%s\n' "$$" "$ROUND_PID"; }
    carrier_process_netns_inode() { printf '9001\n'; }
    carrier_process_mntns_inode() { printf '9002\n'; }
    carrier_process_cmdline() { tr '\0' ' ' < "/proc/$1/cmdline" 2>/dev/null; }
    carrier_write_final "$evidence" 0 0 0 0 "$state" || rc=$?
    [[ $rc == 0 && -f $evidence/control/mapping-full-summary.tsv ]] || result=1
    count=$(carrier_residual_count "$state" "$evidence") || result=1
    [[ $count == 0 ]] || { printf 'prefix count=%s\n' "$count"; result=1; }
    kill -TERM "$ROUND_PID" 2>/dev/null || true
    wait "$ROUND_PID" 2>/dev/null || true
    ROUND_PID=''
    return "$result"
}

# 选项值形式 --exec-root=<run_dir>/... 同样归属本轮，不能因等号而漏计。
case_option_value_round_path_is_counted() {
    new_case || return 1
    bash -c 'for i in {1..200}; do sleep 0.1; done' docker --exec-root="$dir/run/contract/docker-exec" >/dev/null 2>&1 &
    ROUND_PID=$!
    local attempt result=0 count rc=0
    for ((attempt=0; attempt<100; attempt++)); do
        if [[ -s /proc/$ROUND_PID/cmdline ]]; then break; fi
        sleep 0.05
    done
    carrier_process_pids() { printf '%s\n%s\n' "$$" "$ROUND_PID"; }
    carrier_process_netns_inode() { printf '9001\n'; }
    carrier_process_mntns_inode() { printf '9002\n'; }
    carrier_process_cmdline() { tr '\0' ' ' < "/proc/$1/cmdline" 2>/dev/null; }
    carrier_write_final "$evidence" 0 0 0 0 "$state" || rc=$?
    [[ $rc != 0 ]] || result=1
    count=$(carrier_residual_count "$state" "$evidence") || result=1
    [[ $count == 1 ]] || { printf 'option value count=%s\n' "$count"; result=1; }
    assert_status_field "$evidence/control/carrier-final.tsv" carrier_residual_count 1 || result=1
    assert_blocked || result=1
    kill -TERM "$ROUND_PID" 2>/dev/null || true
    wait "$ROUND_PID" 2>/dev/null || true
    ROUND_PID=''
    return "$result"
}

# 整 token 以本轮路径开头且后续再含等号时同样归属本轮，不能只比较等号后段。
case_round_path_token_with_equals_is_counted() {
    new_case || return 1
    bash -c 'for i in {1..200}; do sleep 0.1; done' "$dir/run/contract/docker-exec=1" >/dev/null 2>&1 &
    ROUND_PID=$!
    local attempt result=0 count rc=0
    for ((attempt=0; attempt<100; attempt++)); do
        if [[ -s /proc/$ROUND_PID/cmdline ]]; then break; fi
        sleep 0.05
    done
    carrier_process_pids() { printf '%s\n%s\n' "$$" "$ROUND_PID"; }
    carrier_process_netns_inode() { printf '9001\n'; }
    carrier_process_mntns_inode() { printf '9002\n'; }
    carrier_process_cmdline() { tr '\0' ' ' < "/proc/$1/cmdline" 2>/dev/null; }
    carrier_write_final "$evidence" 0 0 0 0 "$state" || rc=$?
    [[ $rc != 0 ]] || result=1
    count=$(carrier_residual_count "$state" "$evidence") || result=1
    [[ $count == 1 ]] || { printf 'equals token count=%s\n' "$count"; result=1; }
    assert_status_field "$evidence/control/carrier-final.tsv" carrier_residual_count 1 || result=1
    assert_blocked || result=1
    kill -TERM "$ROUND_PID" 2>/dev/null || true
    wait "$ROUND_PID" 2>/dev/null || true
    ROUND_PID=''
    return "$result"
}

# 选项值指向别的 run（a 与 ab）时不得计入本轮残留。
case_option_value_other_run_is_not_counted() {
    new_case a || return 1
    bash -c 'for i in {1..200}; do sleep 0.1; done' docker --exec-root="$dir/run/ab/docker-exec" >/dev/null 2>&1 &
    ROUND_PID=$!
    local attempt result=0 count
    for ((attempt=0; attempt<100; attempt++)); do
        if [[ -s /proc/$ROUND_PID/cmdline ]]; then break; fi
        sleep 0.05
    done
    carrier_process_pids() { printf '%s\n%s\n' "$$" "$ROUND_PID"; }
    carrier_process_netns_inode() { printf '9001\n'; }
    carrier_process_mntns_inode() { printf '9002\n'; }
    carrier_process_cmdline() { tr '\0' ' ' < "/proc/$1/cmdline" 2>/dev/null; }
    count=$(carrier_residual_count "$state" "$evidence") || result=1
    [[ $count == 0 ]] || { printf 'other run count=%s\n' "$count"; result=1; }
    kill -TERM "$ROUND_PID" 2>/dev/null || true
    wait "$ROUND_PID" 2>/dev/null || true
    ROUND_PID=''
    return "$result"
}

# 某个 kind 查询失败但其他 kind 已观察到非空对象：必须保留已观察到的 1 并阻断汇总。
case_partial_query_failure_keeps_observed_residue() {
    new_case || return 1
    carrier_private_query() {
        case $2 in
            container) printf 'object-1\n' ;;
            network) return 2 ;;
            volume) : ;;
        esac
    }
    local rc=0 count=''
    count=$(carrier_residual_count "$state" "$evidence") || rc=$?
    [[ $rc == 0 ]] || { printf 'partial rc=%s\n' "$rc"; return 1; }
    [[ $count == 1 ]] || { printf 'partial count=%s\n' "$count"; return 1; }
    rc=0
    carrier_write_final "$evidence" 0 0 0 0 "$state" || rc=$?
    [[ $rc != 0 ]] || return 1
    assert_status_field "$evidence/control/carrier-final.tsv" carrier_residual_count 1 || return 1
    assert_blocked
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

# carrier_run 允许放在 state_dir 的 manifest、attestation 与 profile 是合法输入，不得计为残留。
case_declared_state_inputs_are_not_residue() {
    new_case || return 1
    : > "$dir/state/contract/manifest.tsv"
    : > "$dir/state/contract/attestation"
    : > "$dir/state/contract/profile"
    local rc=0 count
    count=$(carrier_residual_count "$state" "$evidence") || return 1
    [[ $count == 0 ]] || { printf 'input count=%s\n' "$count"; return 1; }
    carrier_write_final "$evidence" 0 0 0 0 "$state" || rc=$?
    [[ $rc == 0 && -f $evidence/control/mapping-full-summary.tsv ]] || return 1
    assert_status_field "$evidence/control/carrier-final.tsv" carrier_residual_count 0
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

# daemon 已终止且固定路径全部消失，但没有清理阶段核验记录：路径缺席不得解释为零。
case_retired_boundary_without_receipt_is_unknown() {
    new_case || return 1
    QUERY_MODE=fail
    rm -- "$evidence/control/private-residual.tsv"
    local rc=0
    carrier_write_final "$evidence" 0 0 0 0 "$state" || rc=$?
    [[ $rc != 0 ]] || return 1
    assert_status_field "$evidence/control/carrier-final.tsv" carrier_residual_count unknown || return 1
    assert_blocked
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

# cleanup 在停止 daemon 与删除路径之前写下绑定 run、daemon 与枚举时间的零值核验记录。
case_cleanup_writes_bound_receipt_before_teardown() {
    new_case || return 1
    rm -f -- "$evidence/control/private-residual.tsv"
    carrier_holder_verify() { carrier_state_load "$1"; }
    carrier_effect() { printf 'internal-cleanup\n' >> "$dir/order"; }
    carrier_private_query() { [[ $1 == "unix://$dir/run/contract/docker.sock" && $3 == contract ]] || return 2; printf '%s\n' "$2" >> "$dir/queries"; }
    carrier_daemon_id() { printf 'test-daemon\n'; }
    carrier_stop_process() { printf 'stop:%s\n' "$1" >> "$dir/order"; }
    carrier_wait_process() { :; }
    carrier_proc_starttime() { printf '888\n'; }
    carrier_process_pids() { printf '%s\n' "$$"; }
    carrier_now_epoch() { printf '1700000000\n'; }
    local rc=0 receipt=$evidence/control/private-residual.tsv
    carrier_cleanup "$state" "$evidence" || rc=$?
    [[ $rc == 0 && -f $receipt ]] || { printf 'cleanup rc=%s\n' "$rc"; return 1; }
    grep -Fqx $'run_id\tcontract' "$receipt" || return 1
    grep -Fqx $'daemon_id\ttest-daemon' "$receipt" || return 1
    grep -Fqx $'enumerated_at_epoch\t1700000000' "$receipt" || return 1
    grep -Fqx $'container\t0' "$receipt" || return 1
    grep -Fqx $'network\t0' "$receipt" || return 1
    grep -Fqx $'volume\t0' "$receipt" || return 1
    [[ $(cat "$dir/order") == $'internal-cleanup\nstop:31338\nstop:31337' ]]
}

failed=0
for name in success_publishes_summary missing_receipt_is_unknown \
    receipt_bound_to_other_daemon_is_unknown \
    same_round_object_blocks_summary live_daemon_query_failure_is_unknown \
    daemon_identity_mismatch_is_unknown receipt_conflict_is_unknown \
    round_process_residue_blocks_summary namespace_process_without_round_path_is_counted \
    run_prefix_does_not_cross_count option_value_round_path_is_counted \
    round_path_token_with_equals_is_counted option_value_other_run_is_not_counted \
    partial_query_failure_keeps_observed_residue \
    socket_and_runtime_residue_are_counted \
    unexpected_state_entry_is_counted declared_state_inputs_are_not_residue \
    reused_pid_start_time_is_unknown retired_boundary_without_receipt_is_unknown \
    cleanup_failure_keeps_unknown cleanup_writes_bound_receipt_before_teardown; do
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
