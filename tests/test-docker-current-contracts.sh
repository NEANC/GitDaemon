#!/usr/bin/env bash
set -Eeuo pipefail
HERE=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
export IT_SOURCE_ONLY=1 IT_RUN_ID=contracts IT_NETWORK=gm-contracts-net
source "$HERE/test-docker-integration.sh"
trap 'rm -rf "$TEST_ROOT"' EXIT

# 调度身份必须同时满足入口、父进程和真实及有效 UID。
test_scheduler_identity() {
    compose_scheduler_process_identity 'bash /app/git-mirror-recover.sh --repo acme/demo --sync' 'bash /app/git-mirror-scheduler.sh' 10001 10001 || return 1
    if compose_scheduler_process_identity 'bash /app/git-mirror-recover.sh --sync' 'docker-entrypoint.sh' 10001 10001; then return 1; fi
    if compose_scheduler_process_identity 'bash /app/git-mirror-recover.sh --sync-extra' 'git-mirror-scheduler.sh' 10001 10001; then return 1; fi
    if compose_scheduler_process_identity 'bash /app/git-mirror-recover.sh --sync' 'git-mirror-scheduler.sh' 10001 0; then return 1; fi
    if compose_scheduler_process_identity 'bash /app/git-mirror-recover.sh --sync' 'git-mirror-scheduler.sh' 0 10001; then return 1; fi
    return 0
}

# 普通代理场景必须显式提供两层信任，不依赖产品已隔离的 Git 全局配置。
test_proxy_ca_environment() (
    # 捕获真实调用参数，避免用预置的配置文字替代传参检查。
    docker() { printf '%s\n' "$@"; }
    local args
    args=$(fixture_exec_sync_scenario https://proxy yes acme/demo) || return 1
    grep -Fxq "GIT_PROXY_SSL_CAINFO=$FIXTURE_PRODUCT_CA" <<< "$args" || return 1
    grep -Fxq "GIT_SSL_CAINFO=$FIXTURE_PRODUCT_CA" <<< "$args" || return 1
    ! grep -q '^GIT_CONFIG_GLOBAL=' <<< "$args"
)

# 成功退出与传输路径、代理计数证据不依赖已删除的展示日志。
test_proxy_success_contract() (
    fixture_exec_sync_scenario() { printf '同步传输路径：配置的 HTTPS 代理\n'; }
    fixture_record_count() { printf '2\n' > "$1"; }
    printf '1\n' > "$TEST_ROOT/proxy-baseline"
    fixture_proxy_path_succeeds || return 1
    printf '2\n' > "$TEST_ROOT/proxy-baseline"
    if fixture_proxy_path_succeeds; then return 1; fi
    return 0
)

# 同步停止辅助证据检查持久冻结及任务登记，不冒充进程回收行为证明。
test_sync_stop_contract() (
    docker() {
        local script=${!#}
        [[ $script == *'runtime/frozen'* && $script == *'runtime/task'* ]] || return 1
        bash -c "$script"
    }
    C2_MOUNT=$TEST_ROOT/stop
    mkdir -p "$C2_MOUNT/runtime"
    if c2_assert_reclaimed_log firstsync; then return 1; fi
    printf 'stopped\n' > "$C2_MOUNT/runtime/frozen"
    c2_assert_reclaimed_log firstsync && c2_assert_reclaimed_log timedsync || return 1
    printf 'registered\n' > "$C2_MOUNT/runtime/task"
    if c2_assert_reclaimed_log timedsync; then return 1; fi
    return 0
)

# 地址刷新辅助断言必须接受实际派发标签，并拒绝缺失或失败的回收证据。
test_hosts_stop_contract() (
    source "$ROOT/scripts/git-mirror-scheduler.sh"
    C2_MOUNT=$TEST_ROOT/hosts-stop
    mkdir -p "$C2_MOUNT/logs"
    SCHEDULER_LOG_FILE=$C2_MOUNT/logs/scheduler.log
    INSTALL_ROOT=$ROOT/scripts
    docker() { bash -c "${!#}"; }
    gm_scheduler_run_task() {
        gm_scheduler_log "$1 已回收进程组全部子孙"
        GM_SCHEDULER_STOP=1
        return 1
    }
    gm_scheduler_dispatch hosts '' 0 || true
    c2_assert_reclaimed_log timedhosts || return 1
    local message
    for message in '' 'hosts 开始' 'hosts 子孙回收超时，已按组强制终止' 'hosts 停止时未能确认任务进程组，未声称回收' 'sync 已回收进程组全部子孙'; do
        printf '%s\n' "$message" > "$SCHEDULER_LOG_FILE"
        if c2_assert_reclaimed_log timedhosts; then return 1; fi
    done
    rm "$SCHEDULER_LOG_FILE"
    if c2_assert_reclaimed_log timedhosts; then return 1; fi
    return 0
)

# 采样就绪同样必须拒绝耗尽预算后才出现的 PID1。
test_sampler_budget() (
    c2_scene_read_timeline() { sleep 2; printf 'pid=1 \n' > "$C2_TIMELINE"; }
    local started=$SECONDS status=0
    c2_scene_wait_sampler 1 || status=$?
    [[ $status != 0 && $((SECONDS-started)) -lt 4 ]]
)

check '调度入口父进程与双 UID 正反例' test_scheduler_identity
check '代理与上游分别传入可信 CA' test_proxy_ca_environment
check '代理成功不依赖旧展示日志' test_proxy_success_contract
check '同步停止核对冻结与登记清理' test_sync_stop_contract
check '地址刷新停止核对实际派发标签及失败负例' test_hosts_stop_contract
check '采样就绪拒绝过期结果' test_sampler_budget
[[ $FAILURES == 0 ]]
