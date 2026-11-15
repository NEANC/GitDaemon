#!/usr/bin/env bash
# 网络编排行为契约与受控宿主探针入口。
set -Eeuo pipefail
HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$HERE/docker-validation-environment.sh"
# 运行真实 guard 入口；仅替换授权宿主、Docker、su 与规则等外部边界。
contract_guard_driver() {
    source "$HERE/docker-network-guard.sh"
    mkdir "$SCRATCH/source"
    cp -R "$HERE/../tests" "$SCRATCH/source/tests"
    cp "$HERE/../Dockerfile" "$HERE/../compose.yml" "$SCRATCH/source/"
    printf 'archived contract source\n' > "$SCRATCH/source/input-git-state.txt"
    id() { if [[ $# == 1 ]]; then printf '0\n'; else printf '10001\n'; fi; }
    ip() { [[ $* != '-4 addr show' ]] || printf 'inet 192.168.10.9/24\n'; return 0; }
    chown() { return 0; }
    docker() {
        case "$*" in
            'network create '*) printf 'business\n' >> "$SCRATCH/business"; return 7 ;;
            'network ls -q') [[ $WINDOW != conflict ]] || printf 'existing\n'; return 0 ;;
            'network inspect '*) [[ $WINDOW != conflict ]] || printf '172.30.240.0/20\n'; return 0 ;;
            'ps -aq '*) [[ $WINDOW != cleanup7 ]] || printf 'owned\n'; return 0 ;;
            'rm -f '*) [[ $WINDOW != cleanup7 ]] || return 9 ;;
            'ps -a '*|'network ls --format '*|'volume ls --format '*|'network ls -q '*|'volume ls -q '*) return 0 ;;
            'image inspect '*) printf '{}\n' ;;
            *) return 0 ;;
        esac
    }
    iptables-save() { return 0; }
    iptables() { printf '%s\n' "$*" >> "$SCRATCH/rules"; }
    # 资源账本边界沿用同一 docker 身份替身，避免触碰真实 daemon。
    resource_docker() { docker "$@"; }
    su() { sleep 0.1; bash -c 'id() { printf "10001\n"; }; export -f id; eval "$1"' _ "${@: -1}"; }
    setsid() { "$@"; }
    export -f docker su resource_docker
    local driver_pid=$BASHPID injected=0
    set -T
    # DEBUG 在实际命令执行前同步送 TERM，精确命中调用成功后及后台 PID 登记前。
    trap 'if [[ $BASHPID == "${driver_pid:-}" && ${injected:-1} == 0 ]]; then case "$WINDOW:$BASH_COMMAND" in rule:OWN_RULES+=*|chain:OWN_CHAINS+=*|spawn:CHILD=*) injected=1; kill -TERM "$BASHPID" ;; esac; fi' DEBUG
    guard_main --run-id timing --evidence-dir "$SCRATCH/evidence" --source-dir "$SCRATCH/source" --runner-user gmtest --mode probe --product-image product --tools-image tools
}
# 契约通过替身记录外部边界，断言实际函数行为而不是搜索源码。
contracts() {
    local failed=0 name rc
    for name in guard_missing_blocks_start archived_source_is_readonly subnet_conflict_preserves_existing secondary_network_rejected cleanup_preserves_primary_status cleanup_writes_recovery_binding interrupt_removes_owned_rules cleanup_failure_keeps_isolation preflight_query_failure_blocks_start conditional_library_failure_stops counter_evidence_rejects_invalid reusable_generation_dns_contract independent_status_capture mapping_entry_mode_dispatch single_mapping_entry_runs_one_scenario full_binds_mapping_group runner_checks_manifest_and_socket secondary_integration_binds_private_endpoint secondary_runner_revalidates_before_integration integration_process_loads_own_binding bound_integration_empty_endpoint_rejected mapping_state_write_rejects_replaceable_leaf mapping_state_write_rejects_generation_parent_replacement mapping_state_is_runner_readonly_and_readable mapping_ack_rejects_preexisting_targets mapping_ack_is_runner_readonly_and_readable mapping_ack_rechecks_control_identity mapping_actions_consume_real_ack_publisher full_dispatches_mapping_control full_mapping_ready_uses_safe_state_handler mapping_sequence_order_is_closed stale_ready_rejected release_verifies_ledger_and_endpoint release_failure_retains_active_rules release_success_marks_released timeout_is_thirty_seconds; do
        rc=0
        ( contract_case "$name" ) || rc=$?
        printf '%s EXIT=%s\n' "$name" "$rc"
        if (( rc != 0 )); then failed=1; fi
    done
    return "$failed"
}
# 每个隔离子 shell 装载真实实现并替换不可在本机执行的 Docker/规则边界。
contract_case() {
    local name=$1 calls=0 result=0 removed='' IT_NETWORK=n IT_WITNESS_NETWORK=w
    [[ -f $HERE/docker-network-guard.sh && -f $HERE/docker-network-fixture.sh ]] || { printf 'FAIL: network implementation absent\n'; return 1; }
    source "$HERE/docker-network-guard.sh"
    source "$HERE/docker-network-fixture.sh"
    case "$name" in
        archived_source_is_readonly)
            local WINDOW=exit7 SCRATCH actual=0 before after
            SCRATCH=$(mktemp -d "$HOME/gd-network-contract.XXXXXXXX")
            mkdir "$SCRATCH/archive"
            cp -R "$HERE/../tests" "$SCRATCH/archive/tests"
            cp "$HERE/../Dockerfile" "$HERE/../compose.yml" "$SCRATCH/archive/"
            before=$(cd "$SCRATCH/archive" && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum | sha256sum)
            HERE=$SCRATCH/archive/tests
            chmod -R a-w "$SCRATCH/archive"
            export HERE WINDOW SCRATCH
            export -f contract_guard_driver
            bash -c contract_guard_driver > "$SCRATCH/output" 2>&1 || actual=$?
            case "${ARCHIVE_MUTATION:-}" in
                rewrite) printf 'mutation\n' >> "$SCRATCH/archive/Dockerfile" ;;
                add) printf 'mutation\n' > "$SCRATCH/archive/injected.txt" ;;
            esac
            after=$(cd "$SCRATCH/archive" && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum | sha256sum)
            [[ $actual == 7 ]] || { printf 'archive guard failed: exit=%s evidence=%s\n' "$actual" "$SCRATCH"; return 1; }
            [[ $before == "$after" ]] || { printf 'archive source digest changed: evidence=%s\n' "$SCRATCH"; return 1; }
            grep -qx 'archived contract source' "$SCRATCH/evidence/git-state.txt" || return 1
            chmod -R u+w "$SCRATCH/archive"
            chmod -R u+w "$SCRATCH/source"
            rm -rf "$SCRATCH"
            ;;
        guard_missing_blocks_start)
            unset IT_NETWORK_GUARD_READY
            docker() { calls=$((calls + 1)); }
            network_fixture_start || result=$?
            [[ $result != 0 && $calls == 0 ]]
            ;;
        subnet_conflict_preserves_existing)
            local WINDOW=conflict SCRATCH actual=0
            SCRATCH=$(mktemp -d "$HOME/gd-network-contract.XXXXXXXX")
            export HERE WINDOW SCRATCH
            export -f contract_guard_driver
            bash -c contract_guard_driver > "$SCRATCH/output" 2>&1 || actual=$?
            [[ $actual == 70 && ! -e $SCRATCH/business && ! -e $SCRATCH/rules && ! -e $SCRATCH/evidence ]] || return 1
            rm -rf "$SCRATCH"
            ;;
        secondary_network_rejected)
            local IT_NETWORK_GUARD_READY=1 IT_DNS_IP=172.30.243.53
            docker() { printf 'n other '; }
            assert_container_network_policy product && return 1
            return 0
            ;;
        cleanup_preserves_primary_status)
            local WINDOW=cleanup7 SCRATCH actual=0
            SCRATCH=$(mktemp -d "$HOME/gd-network-contract.XXXXXXXX")
            export HERE WINDOW SCRATCH
            export -f contract_guard_driver
            bash -c contract_guard_driver > "$SCRATCH/output" 2>&1 || actual=$?
            [[ $actual == 7 ]] || return 1
            grep -qx 'RUNNER_EXIT=7' "$SCRATCH/evidence/control/runner-status.txt" || return 1
            grep -qx 'PRIMARY_EXIT=7' "$SCRATCH/evidence/exit-status.txt" || return 1
            grep -qx 'CLEANUP_EXIT=2' "$SCRATCH/evidence/exit-status.txt" || return 1
            grep -q -- '-D\|-X' "$SCRATCH/rules" && return 1
            [[ -s $SCRATCH/evidence/recover.sh ]] || return 1
            rm -rf "$SCRATCH"
            ;;
        cleanup_writes_recovery_binding)
            local E RUN=contract RUNNER=gmtest digest
            E=$(mktemp -d)
            GUARD_SOURCE=$(cd "$HERE/.." && pwd)
            GUARD_MANIFEST=''
            GUARD_ATTESTATION=''
            guard_write_recovery || return 1
            [[ -f $E/recover.sh && -f $E/recovery-binding.tsv ]] || return 1
            digest=$(sha256sum "$E/recover.sh" | cut -d' ' -f1)
            [[ $(wc -l < "$E/recovery-binding.tsv") == 2 ]] || return 1
            grep -Fqx $'run_id\tcontract' "$E/recovery-binding.tsv" || return 1
            grep -Fqx $'recover_sha256\t'"$digest" "$E/recovery-binding.tsv" || return 1
            rm -rf "$E"
            ;;
        cleanup_failure_keeps_isolation)
            local E RUN=contract RUNNER=gmtest primary actual fault fault_kind phase expected
            for fault_kind in container network volume; do
                for phase in enumerate delete residual-query residual; do
                    fault=$fault_kind-$phase
                    for primary in 0 7; do
                        E=$(mktemp -d)
                        actual=0
                        (
                            OWN_RULES=('raw|-I PREROUTING -i gcontract -j Econtract')
                            OWN_CHAINS=('raw|Econtract')
                            GUARD_SOURCE=$(cd "$HERE/.." && pwd)
                            # 任一故障都让目标 kind 的枚举失败或暴露未登记对象，账本必须拒绝清理。
                            docker() {
                                local target=$1
                                [[ $target != ps ]] || target=container
                                if [[ $1 == ps || ${2:-} == ls ]]; then
                                    if [[ $target == "$fault_kind" ]]; then
                                        [[ $phase != enumerate ]] || return 9
                                        [[ $phase != residual-query ]] || return 9
                                        printf '%s-owned\n' "$target"
                                    fi
                                fi
                                return 0
                            }
                            # 资源账本边界沿用同一身份替身，避免触碰真实 daemon。
                            resource_docker() { docker "$@"; }
                            guard_gm() { return 9; }
                            iptables-save() { return 0; }
                            # 若误撤规则则留下标记，同时保留真正的恢复函数正文。
                            iptables() { printf 'removed\n' > "$E/removed"; }
                            trap guard_cleanup EXIT
                            exit "$primary"
                        ) || actual=$?
                        expected=$(guard_result "$primary" 2)
                        [[ ! -e $E/removed && $actual == "$expected" ]] || return 1
                        grep -qx "PRIMARY_EXIT=$primary" "$E/exit-status.txt" || return 1
                        grep -qx 'CLEANUP_EXIT=2' "$E/exit-status.txt" || return 1
                        [[ -s $E/recover.sh ]] || { printf 'missing precise recovery: %s primary=%s\n' "$fault" "$primary"; return 1; }
                        bash -n "$E/recover.sh" || return 1
                        grep -Fq 'gcontract' "$E/recover.sh" || return 1
                        grep -Fq 'Econtract' "$E/recover.sh" || return 1
                        # 人工恢复未确认 runner 停止时不得操作；确认后查询失败仍不得撤规则。
                        actual=0
                        bash "$E/recover.sh" >/dev/null 2>&1 || actual=$?
                        [[ $actual == 64 ]] || return 1
                        mkdir -p "$E/bin"
                        printf '#!/usr/bin/env bash\nexit 9\n' > "$E/bin/docker"
                        chmod +x "$E/bin/docker"
                        (
                            actual=0
                            PATH="$E/bin:$PATH" bash "$E/recover.sh" --runner-stopped >/dev/null 2>&1 || actual=$?
                            [[ $actual == 2 && ! -e $E/removed ]]
                        ) || return 1
                        printf 'cleanup fault=%s primary=%s cleanup=2 exit=%s PASS\n' "$fault" "$primary" "$expected"
                        rm -rf "$E"
                    done
                done
            done
            ;;
        independent_status_capture)
            local WINDOW=exit7 SCRATCH actual
            SCRATCH=$(mktemp -d "$HOME/gd-network-contract.XXXXXXXX")
            export HERE WINDOW SCRATCH
            export -f contract_guard_driver
            actual=0; bash -c contract_guard_driver > "$SCRATCH/output" 2>&1 || actual=$?
            [[ $actual == 7 ]] || { printf 'runner fixture exit=%s evidence=%s\n' "$actual" "$SCRATCH"; return 1; }
            grep -qx 'RUNNER_EXIT=7' "$SCRATCH/evidence/control/runner-status.txt" || return 1
            grep -qx 'BUSINESS_SU_EXIT=7' "$SCRATCH/evidence/business-su-status.txt" || return 1
            grep -qx 'SETSID_WAIT_EXIT=7' "$SCRATCH/evidence/exit-status.txt" || return 1
            grep -qx 'PRIMARY_EXIT=7' "$SCRATCH/evidence/exit-status.txt" || return 1
            grep -qx 'CLEANUP_EXIT=0' "$SCRATCH/evidence/exit-status.txt" || return 1
            local IT_EVIDENCE_DIR=$SCRATCH/evidence pipe_rc=0
            timeout() { printf 'r2-published\n'; return 7; }
            network_published_check || pipe_rc=$?
            [[ $pipe_rc == 7 ]] || return 1
            grep -qx 'PUBLISHED_PIPESTATUS=0 7' "$IT_EVIDENCE_DIR/control/pipeline-status.txt" || return 1
            rm -rf "$SCRATCH"
            ;;
        reusable_generation_dns_contract)
            local IT_RUN_ID=reuse IT_TOOLS_IMAGE=tools actual product_address=172.30.243.5 DNS_CALIBRATED=1 DNS_BASELINE=$'0\n0\n0' DNS_GENERATION='' negative_calls='' generation
            assert_container_network_policy() { return 0; }
            docker() {
                case "$*" in
                    *'.IPAddress'*) printf '%s' "$product_address" ;;
                    *'.HostConfig.NetworkMode'*) printf 'container:product-id 10001:10001' ;;
                    *'.Id'*product) printf 'product-id' ;;
                    *'.Id'*) printf 'tool' ;;
                    *'id -ru'*) printf '10001 10001' ;;
                esac
                return 0
            }
            network_negative() { negative_calls+="$1 "; }
            network_run() { return 0; }
            network_control() { CONTROL_SEQ=$((CONTROL_SEQ + 1)); }
            network_witness() { printf '0\n0\n0\n'; }
            actual=0; assert_product_egress product wrong || actual=$?
            [[ $actual != 0 && -z $negative_calls ]] || { printf 'wrong product address accepted\n'; return 1; }
            product_address=172.30.243.4
            for generation in one two; do
                negative_calls=''
                assert_product_egress product "$generation" || return 1
                [[ $negative_calls == 'cross-network host-published host-input dns-udp dns-tcp ' ]] || return 1
                assert_dns_witness "$generation" || return 1
            done
            actual=0; assert_dns_witness stale || actual=$?
            [[ $actual != 0 ]] || return 1
            ;;
        counter_evidence_rejects_invalid)
            local IT_EVIDENCE_DIR IT_RUN_ID=counttest fault file actual spec label dest proto port count
            IT_EVIDENCE_DIR=$(mktemp -d)
            for fault in missing empty duplicate protocol integer negative; do
                file=$IT_EVIDENCE_DIR/snapshot-1.witness
                rm -f "$file"
                if [[ $fault != missing ]]; then
                    : > "$file"
                    if [[ $fault != empty ]]; then
                        for spec in 'tcp 19419' 'udp 53' 'tcp 53'; do
                            read -r proto port <<< "$spec"; count=0
                            [[ $fault != protocol ]] || proto=icmp
                            [[ $fault != integer ]] || count=1.5
                            [[ $fault != negative ]] || count=-1
                            printf '%s 0 RETURN %s -- * * 0.0.0.0/0 0.0.0.0/0 %s dpt:%s\n' "$count" "$proto" "$proto" "$port" >> "$file"
                        done
                        [[ $fault != duplicate ]] || printf '0 0 RETURN udp -- * * 0.0.0.0/0 0.0.0.0/0 udp dpt:53\n' >> "$file"
                    fi
                fi
                actual=0; network_witness 1 >/dev/null 2>&1 || actual=$?
                [[ $actual != 0 ]] || { printf 'witness accepted %s\n' "$fault"; return 1; }
            done
            for fault in missing empty duplicate protocol integer negative; do
                file=$IT_EVIDENCE_DIR/snapshot-1.rules
                rm -f "$file"
                if [[ $fault != missing ]]; then
                    : > "$file"
                    if [[ $fault != empty ]]; then
                        for spec in 'cross-network 172.30.244.53 tcp 19419' 'host-published 172.30.243.1 tcp 49382' 'host-input 172.30.243.1 tcp 49383' 'dns-udp 172.30.244.53 udp 53' 'dns-tcp 172.30.244.53 tcp 53'; do
                            read -r label dest proto port <<< "$spec"; count=0
                            [[ $fault != protocol ]] || proto=icmp
                            [[ $fault != integer ]] || count=1.5
                            [[ $fault != negative ]] || count=-1
                            printf '[%s:0] -A Ecounttest -s 172.30.243.4/32 -d %s/32 -p %s -m %s --dport %s -m comment --comment counttest-%s -j DROP\n' "$count" "$dest" "$proto" "$proto" "$port" "$label" >> "$file"
                        done
                        [[ $fault != duplicate ]] || printf '[0:0] -A Ecounttest -s 172.30.243.4/32 -d 172.30.244.53/32 -p tcp -m tcp --dport 19419 -m comment --comment counttest-cross-network -j DROP\n' >> "$file"
                    fi
                fi
                actual=0; network_count 1 cross-network >/dev/null 2>&1 || actual=$?
                [[ $actual != 0 ]] || { printf 'drop accepted %s\n' "$fault"; return 1; }
            done
            network_witness_delta $'0\n0\n0' $'0\n1\n0' udp || return 1
            network_witness_delta $'0\n0\n0' $'0\n0\n1' tcp || return 1
            network_witness_delta $'0\n0\n0' $'0\n0\n1' udp && return 1
            network_witness_delta $'0\n0\n0' $'0\n1\n1' udp && return 1
            rm -rf "$IT_EVIDENCE_DIR"
            ;;
        conditional_library_failure_stops)
            local fault actual scratch IT_RUN_ID=conditional IT_DNS_IP=172.30.243.53 IT_TOOLS_IMAGE=tools IT_NETWORK_GUARD_READY=1
            scratch=$(mktemp -d)
            for fault in 1 2 3 4 5 6 7 8 9; do
                (
                    # 文件记录跨命令替换调用；每一个前置步骤失败后不得继续。
                    docker() {
                        local n=0
                        [[ ! -f $scratch/count ]] || read -r n < "$scratch/count"
                        n=$((n + 1)); printf '%s\n' "$n" > "$scratch/count"
                        [[ $n != "$fault" ]] || return 9
                        printf 'status: NXDOMAIN\n'
                    }
                    id() { printf '10001\n'; }
                    network_control() { docker control; }
                    actual=0; network_fixture_start || actual=$?
                    read -r calls < "$scratch/count"
                    [[ $actual == 9 && $calls == "$fault" ]]
                ) || { printf 'conditional start fault=%s FAILED\n' "$fault"; return 1; }
                rm "$scratch/count"
            done
            (
                assert_container_network_policy() { return 9; }
                network_negative() { calls=$((calls + 1)); }
                actual=0; assert_product_egress product generation || actual=$?
                [[ $actual == 9 && $calls == 0 ]]
            ) || return 1
            (
                network_control() { return 9; }
                actual=0; network_negative dns-udp false || actual=$?
                [[ $actual == 9 ]]
            ) || return 1
            (
                # 执行真实容器内 shell 片段，仅替换内核文件读取。
                docker() {
                    case "$*" in
                        *'.NetworkSettings.Networks'*) printf 'n ' ;;
                        *'.HostConfig.Dns'*) printf '[172.30.243.53]' ;;
                        *'.Config.User'*) printf '10001:10001 true false [ALL] [no-new-privileges]' ;;
                        *'.EnableIPv6'*) printf 'false' ;;
                        *'.HostConfig.Sysctls'*) printf '1' ;;
                        *'.HostConfig.ExtraHosts'*) printf '[] []' ;;
                        *'.Destination'*) printf 'gm-conditional-ca false' ;;
                        *'.Mounts'*) return 0 ;;
                        *'id -ru'*) printf '10001 10001' ;;
                        exec*) bash -c "${@: -1}" ;;
                        *) return 99 ;;
                    esac
                }
                cat() { if [[ $1 == /proc/* ]]; then printf '0'; else printf 'nameserver 127.0.0.11\n'; fi; }
                export -f cat
                actual=0; assert_container_network_policy product || actual=$?
                [[ $actual != 0 ]]
            ) || { printf 'IPv6 runtime rejection FAILED\n'; return 1; }
            rm -rf "$scratch"
            ;;
        preflight_query_failure_blocks_start)
            local fault actual scratch
            scratch=$(mktemp -d)
            for fault in network-list inspect route containers networks volumes links rules; do
                actual=0
                (
                    # 模拟已授权宿主，查询故障必须在任何资源操作之前返回。
                    id() { if [[ $# == 1 ]]; then printf '0\n'; else printf '10001\n'; fi; }
                    ip() {
                        case "$*" in
                            '-4 addr show') printf 'inet 192.168.10.9/24\n' ;;
                            '-4 route show') [[ $fault != route ]] || return 9 ;;
                            'link show') [[ $fault != links ]] || return 9 ;;
                            *) return 1 ;;
                        esac
                    }
                    docker() {
                        case "$*" in
                            'network ls -q') [[ $fault != network-list ]] || return 9; printf 'existing\n' ;;
                            'network inspect '*) [[ $fault != inspect ]] || return 9 ;;
                            'ps -a '*) [[ $fault != containers ]] || return 9 ;;
                            'network ls --format '*) [[ $fault != networks ]] || return 9 ;;
                            'volume ls --format '*) [[ $fault != volumes ]] || return 9 ;;
                            *) printf 'business\n' >> "$scratch/business" ;;
                        esac
                        return 0
                    }
                    iptables-save() { [[ $fault != rules ]] || return 9; }
                    # 到达资源准备也算错误；防止红灯测试真实写宿主目录。
                    mkdir() { printf 'business\n' >> "$scratch/business"; exit 91; }
                    guard_main --run-id querytest --evidence-dir /nonexistent-r2-query-contract --source-dir /source --runner-user gmtest --mode probe --product-image product --tools-image tools
                ) || actual=$?
                [[ $actual == 9 && ! -e $scratch/business ]] || { printf 'preflight fault=%s exit=%s FAILED\n' "$fault" "$actual"; return 1; }
                printf 'preflight fault=%s business=0 exit=9 PASS\n' "$fault"
            done
            rm -rf "$scratch"
            ;;
        interrupt_removes_owned_rules)
            local WINDOW SCRATCH actual installed deleted
            export HERE WINDOW SCRATCH
            export -f contract_guard_driver
            for WINDOW in chain rule spawn; do
                SCRATCH=$(mktemp -d "$HOME/gd-network-contract.XXXXXXXX"); actual=0
                bash -c contract_guard_driver > "$SCRATCH/output" 2>&1 || actual=$?
                installed=$(awk '$3=="-A" || $3=="-I" || $3=="-N" {n++} END {print n+0}' "$SCRATCH/rules")
                deleted=$(awk '$3=="-D" || $3=="-X" {n++} END {print n+0}' "$SCRATCH/rules")
                [[ $actual == 143 && $installed == "$deleted" && ! -e $SCRATCH/business ]] || { printf 'window=%s exit=%s installed=%s deleted=%s evidence=%s FAIL\n' "$WINDOW" "$actual" "$installed" "$deleted" "$SCRATCH"; return 1; }
                printf 'window=%s owned=%s exit=143 PASS\n' "$WINDOW" "$installed"
                rm -rf "$SCRATCH"
            done
            ;;
        mapping_entry_mode_dispatch)
            # 三种 mapping 模式必须各自生成独立入口，且不得复用旧业务断言。
            local a b c entry_rc=0 scratch cmd
            a=$(guard_runner_command mapping-fallback /src run1 /ev img tools man att prof) || return 1
            b=$(guard_runner_command mapping-direct /src run1 /ev img tools man att prof) || return 1
            c=$(guard_runner_command mapping-probe /src run1 /ev img tools man att prof) || return 1
            [[ $a == *'--mapping-fallback'* && $b == *'--mapping-direct'* && $c == *'--mapping-probe'* ]] \
                || { printf 'mapping entry flags missing\n'; return 1; }
            [[ $a != "$b" && $b != "$c" && $a != "$c" ]] || { printf 'mapping entries not distinct\n'; return 1; }
            for cmd in "$a" "$b" "$c"; do
                [[ $cmd != *'--integration'* ]] || { printf 'mapping entry reused legacy integration\n'; return 1; }
            done
            # probe 入口必须进入专用编排，不得复用集成断言。
            scratch=$(mktemp -d)
            mkdir -p "$scratch/evidence/control"
            grep -q -- '--mapping-probe' <<< "$c" || return 1
            rm -rf "$scratch"
            ;;
        single_mapping_entry_runs_one_scenario)
            # 单场景入口接线到集成入口：只按所属场景设置 IT_MAPPING_SCENARIO 并运行一次集成，
            # 不产生 full 汇总；probe 入口运行专用编排且不运行集成。
            local scratch rc=0 mode record
            scratch=$(mktemp -d)
            record=$scratch/integration-scenario
            mkdir -p "$scratch/evidence/control"
            : > "$scratch/evidence/control/start"
            id() { printf '10001\n'; }
            bash() {
                case "$1" in
                    *test-docker-integration.sh)
                        printf '%s\n' "${IT_MAPPING_SCENARIO:-}" > "$INTEGRATION_RECORD"
                        return 0
                        ;;
                    *) command bash "$@" ;;
                esac
            }
            export -f id bash
            INTEGRATION_RECORD=$record
            export INTEGRATION_RECORD
            for mode in fallback direct; do
                : > "$record"
                rc=0
                IT_EVIDENCE_DIR=$scratch/evidence IT_NETWORK_GUARD_READY=1 \
                    command bash "$HERE/test-docker-network.sh" "--mapping-$mode" > "$scratch/out-$mode" 2>&1 || rc=$?
                [[ $rc == 0 ]] || { printf 'single mapping entry %s exit=%s\n' "$mode" "$rc"; cat "$scratch/out-$mode"; return 1; }
                [[ $(command cat "$record") == "$mode" ]] || { printf 'entry %s ran scenario %s\n' "$mode" "$(command cat "$record")"; return 1; }
                [[ ! -e $scratch/evidence/control/mapping-full-summary.tsv ]] \
                    || { printf 'single entry %s produced a full summary\n' "$mode"; return 1; }
            done
            rm -rf "$scratch"
            ;;
        full_binds_mapping_group)
            # full 入口绑定映射档案并清除旧过滤变量，且只出现唯一本地端点、不携带单项模式开关。
            local cmd
            cmd=$(guard_runner_command full /src run1 /ev img tools man att prof) || return 1
            [[ $cmd == *'-u IT_FILTER'* ]] || { printf 'full did not clear IT_FILTER\n'; return 1; }
            [[ $cmd == *'IT_MAPPING_PROFILE=prof'* ]] || { printf 'full did not bind mapping profile\n'; return 1; }
            [[ $cmd == *'test-docker-network.sh'* && $cmd == *'--integration'* ]] || { printf 'full entry not fixed integration runner\n'; return 1; }
            [[ $cmd != *'IT_MAPPING_SCENARIO='* ]] || { printf 'full leaked single mapping toggle\n'; return 1; }
            [[ $cmd == *'validation_environment_verify'* && $cmd == *'validation_docker'* ]] || return 1
            [[ $cmd != *'unix:///var/run/docker.sock'* ]] || return 1
            ;;
        runner_checks_manifest_and_socket)
            local cmd
            cmd=$(guard_runner_command mapping-direct /src run1 /ev img tools man att prof) || return 1
            [[ $cmd == *'docker-validation-environment.sh'* ]] || return 1
            [[ $cmd == *'validation_environment_verify'* ]] || return 1
            [[ $cmd == *'validation_docker'* ]] || return 1
            [[ $cmd != *'unix:///var/run/docker.sock'* ]] || return 1
            ;;
        secondary_integration_binds_private_endpoint)
            local cmd
            cmd=$(guard_runner_command mapping-direct /src run1 /ev img tools man att prof) || return 1
            [[ $cmd == *'GUARD_RUNNER_MANIFEST=man'* ]] || return 1
            [[ $cmd == *'GUARD_RUNNER_ATTESTATION=att'* ]] || return 1
            ;;
        secondary_runner_revalidates_before_integration)
            local scratch calls rc=0
            scratch=$(mktemp -d)
            calls=$scratch/calls
            IT_NETWORK_GUARD_READY=1 IT_MAPPING_SCENARIO=direct GUARD_RUNNER_MANIFEST=manifest GUARD_RUNNER_ATTESTATION=attestation VE_DOCKER_ENDPOINT=unix:///private/docker.sock
            id() { printf '10001\n'; }
            validation_environment_verify() { printf 'verify %s %s\n' "$1" "$2" >> "$calls"; }
            bash() { printf 'integration\n' >> "$calls"; }
            export -f id validation_environment_verify bash
            ( runner_integration ) || rc=$?
            [[ $rc == 0 ]] || return 1
            [[ $(cat "$calls") == $'verify manifest attestation\nintegration' ]] || return 1
            rm -rf "$scratch"
            ;;
        integration_process_loads_own_binding)
            local scratch cmd rc=0
            scratch=$(mktemp -d)
            mkdir -p "$scratch/source/tests"
            cp "$HERE/docker-integration-startup.sh" "$scratch/source/tests/"
            : > "$scratch/source/tests/docker-network-fixture.sh"
            cat > "$scratch/source/tests/docker-validation-environment.sh" <<'STUB'
printf 'source pid=%s\n' "$BASHPID" >> "$PROCESS_BINDING_LOG"
validation_environment_verify() {
    printf 'verify pid=%s manifest=%s attestation=%s endpoint=%s\n' "$BASHPID" "$1" "$2" "${VE_DOCKER_ENDPOINT:-}" >> "$PROCESS_BINDING_LOG"
    VE_DOCKER_ENDPOINT=unix:///process/docker.sock
}
validation_docker() {
    printf 'docker pid=%s endpoint=%s argv=%s\n' "$BASHPID" "${VE_DOCKER_ENDPOINT:-}" "$*" >> "$PROCESS_BINDING_LOG"
}
STUB
            cat > "$scratch/source/tests/test-docker-network.sh" <<'STUB'
#!/usr/bin/env bash
set -Eeuo pipefail
source "$(dirname -- "${BASH_SOURCE[0]}")/docker-integration-startup.sh"
integration_docker info
STUB
            chmod +x "$scratch/source/tests/test-docker-network.sh"
            PROCESS_BINDING_LOG=$scratch/calls
            export PROCESS_BINDING_LOG
            cmd=$(guard_runner_command mapping-direct "$scratch/source" run1 /ev img tools manifest attestation profile) || return 1
            VE_DOCKER_ENDPOINT=unix:///inherited/docker.sock
            export VE_DOCKER_ENDPOINT
            ( eval "$cmd" ) || rc=$?
            [[ $rc == 0 ]] || return 1
            [[ $(grep -c '^source pid=' "$scratch/calls") == 2 ]] || return 1
            [[ $(grep -c '^verify pid=' "$scratch/calls") == 2 ]] || return 1
            [[ $(grep -c '^verify .* endpoint=$' "$scratch/calls") == 2 ]] || return 1
            grep -q '^docker .* endpoint=unix:///process/docker.sock argv=info$' "$scratch/calls" || return 1
            rm -rf "$scratch"
            ;;
        bound_integration_empty_endpoint_rejected)
            local scratch calls rc=0
            scratch=$(mktemp -d)
            calls=$scratch/calls
            GUARD_RUNNER_MANIFEST=manifest GUARD_RUNNER_ATTESTATION=attestation
            unset VE_DOCKER_ENDPOINT
            source "$HERE/docker-integration-startup.sh" || rc=$?
            command() { printf '%s\n' "$*" >> "$calls"; }
            [[ $rc == 77 && ! -s $calls ]] || return 1
            rm -rf "$scratch"
            ;;
        mapping_state_write_rejects_replaceable_leaf)
            local scratch state outside rc=0
            scratch=$(mktemp -d)
            state=$scratch/generations/generation-1/mapping-network.tsv
            outside=$scratch/outside
            mkdir -p "${state%/*}"
            printf 'unchanged\n' > "$outside"
            ln -s "$outside" "$state"
            mapping_path_is_symlink() { [[ $1 == "$state" ]]; }
            guard_mapping_state_write "$state" generation-1 net-1 profile >/dev/null 2>&1 || rc=$?
            [[ $rc == 80 ]] || return 1
            [[ $(cat "$outside") == unchanged ]] || return 1
            rm -rf "$scratch"
            ;;
        # generation 父目录身份在收权后漂移时，必须在原子替换前拒绝。
        mapping_state_write_rejects_generation_parent_replacement)
            local scratch state count moves rc=0
            scratch=$(mktemp -d)
            state=$scratch/generations/generation-1/mapping-network.tsv
            count=$scratch/stat-count
            moves=$scratch/moves
            mkdir -p "${state%/*}"
            printf '0\n' > "$count"
            RUNNER=gmtest
            id() { printf '10001\n'; }
            chown() { return 0; }
            chmod() { return 0; }
            stat() {
                local current
                current=$(cat "$count")
                current=$((current + 1))
                printf '%s\n' "$current" > "$count"
                if (( current == 1 )); then printf '9 101\n'; else printf '9 202\n'; fi
            }
            mv() { printf 'mv\n' >> "$moves"; command mv "$@"; }
            guard_mapping_state_write "$state" generation-1 net-1 profile >/dev/null 2>&1 || rc=$?
            [[ $rc == 80 && ! -e $state && ! -e $moves ]] || return 1
            rm -rf "$scratch"
            ;;
        # root 写入后的目录不可由 runner 替换，state 仅向 runner 提供只读访问。
        mapping_state_is_runner_readonly_and_readable)
            local scratch state permissions owners runner_calls rc=0
            scratch=$(mktemp -d)
            state=$scratch/generations/generation-1/mapping-network.tsv
            permissions=$scratch/permissions
            owners=$scratch/owners
            runner_calls=$scratch/runner-calls
            mkdir -p "${state%/*}"
            RUNNER=gmtest
            id() { printf '10001\n'; }
            chown() { printf '%s\n' "$*" >> "$owners"; }
            chmod() { printf '%s\n' "$*" >> "$permissions"; command chmod "$@"; }
            guard_gm() { printf '%s\n' "$*" >> "$runner_calls"; [[ $1 == test && $2 == -r && -r $3 ]]; }
            guard_mapping_state_write "$state" generation-1 net-1 profile >/dev/null 2>&1 || rc=$?
            [[ $rc == 0 ]] || return 1
            grep -Fqx -- "-h 0:10001 ${state%/*}" "$owners" || return 1
            grep -Fqx -- "-h 0:10001 $state" "$owners" || return 1
            grep -Fqx -- "750 ${state%/*}" "$permissions" || return 1
            grep -Fqx -- "640 $state" "$permissions" || return 1
            grep -Fqx -- "test -r $state" "$runner_calls" || return 1
            [[ $(cat "$state") == $'generation\tgeneration-1\nnetwork_id\tnet-1\nprofile_sha256\tprofile' ]] || return 1
            rm -rf "$scratch"
            ;;
        mapping_ack_rejects_preexisting_targets)
            local scratch control target outside kind rc
            scratch=$(mktemp -d)
            control=$scratch/control
            mkdir "$control"
            for kind in leaf symlink; do
                target=$control/ack-1
                outside=$scratch/outside-$kind
                printf 'unchanged-%s\n' "$kind" > "$outside"
                if [[ $kind == leaf ]]; then
                    cp "$outside" "$target"
                else
                    ln -s "$outside" "$target"
                fi
                rc=0
                guard_mapping_ack_publish "$control" "$(guard_mapping_directory_identity "$control")" 1 nonce generation >/dev/null 2>&1 || rc=$?
                [[ $rc == 80 && $(cat "$outside") == "unchanged-$kind" ]] || return 1
                if [[ $kind == leaf ]]; then
                    [[ $(cat "$target") == unchanged-leaf ]] || return 1
                else
                    [[ $(cat "$target") == unchanged-symlink ]] || return 1
                fi
                rm -f "$target"
            done
            rm -rf "$scratch"
            ;;
        mapping_ack_is_runner_readonly_and_readable)
            local scratch control owners modes links runner_calls identity
            scratch=$(mktemp -d)
            control=$scratch/control
            owners=$scratch/owners
            modes=$scratch/modes
            links=$scratch/links
            runner_calls=$scratch/runner-calls
            mkdir "$control"
            RUNNER=gmtest E=$scratch/evidence
            mkdir "$E"
            identity=$(guard_mapping_directory_identity "$control") || return 1
            id() { printf '10001\n'; }
            chown() { printf '%s\n' "$*" >> "$owners"; }
            chmod() { printf '%s\n' "$*" >> "$modes"; command chmod "$@"; }
            ln() { printf '%s\n' "$*" >> "$links"; command ln "$@"; }
            guard_gm() {
                printf '%s\n' "$*" >> "$runner_calls"
                case "$*" in
                    "test -r $control/ack-1"|"test ! -w $control/ack-1") return 0 ;;
                    *) return 1 ;;
                esac
            }
            guard_mapping_ack_publish "$control" "$identity" 1 nonce generation || return 1
            grep -Eq '^-h 0:10001 .*/\.ack-1\.[^/]+$' "$owners" || return 1
            grep -Eq '^640 .*/\.ack-1\.[^/]+$' "$modes" || return 1
            grep -Eq '^-- .*/\.ack-1\.[^/]+ .*/ack-1$' "$links" || return 1
            grep -Fqx -- "test -r $control/ack-1" "$runner_calls" || return 1
            grep -Fqx -- "test ! -w $control/ack-1" "$runner_calls" || return 1
            [[ $(cat "$control/ack-1") == 'nonce generation' ]] || return 1
            [[ -z $(find "$control" -maxdepth 1 -name '.ack-1.*' -print -quit) ]] || return 1
            rm -rf "$scratch"
            ;;
        mapping_ack_rechecks_control_identity)
            local scratch calls rc=0
            scratch=$(mktemp -d)
            E=$scratch/evidence
            mkdir -p "$E/control"
            calls=$scratch/identity-calls
            printf '0\n' > "$calls"
            seq=1 last_nonce=''
            GUARD_MAPPING_CONTROL_IDENTITY=$'1\t1\t'"$E/control"
            guard_mapping_ready_activate() { return 0; }
            guard_mapping_directory_identity() {
                local count
                count=$(cat "$calls")
                count=$((count + 1))
                printf '%s\n' "$count" > "$calls"
                if (( count == 1 )); then printf '1\t1\t%s\n' "$E/control"; else printf '1\t2\t%s\n' "$E/control"; fi
            }
            guard_mapping_request_handle mapping-ready generation-1 net-1 profile nonce-1 >/dev/null 2>&1 || rc=$?
            [[ $rc == 80 && ! -e $E/control/ack-1 ]] || return 1
            rm -rf "$scratch"
            ;;
        mapping_actions_consume_real_ack_publisher)
            local action scratch owners modes runner_calls
            for action in mapping-ready mapping-snapshot mapping-release; do
                (
                    scratch=$(mktemp -d)
                    E=$scratch/evidence
                    mkdir -p "$E/control"
                    owners=$scratch/owners
                    modes=$scratch/modes
                    runner_calls=$scratch/runner-calls
                    RUNNER=gmtest
                    seq=1 last_nonce='' rules_start=0
                    GUARD_MAPPING_CONTROL_IDENTITY=$(guard_mapping_directory_identity "$E/control") || return 1
                    id() { printf '10001\n'; }
                    chown() { printf '%s\n' "$*" >> "$owners"; }
                    chmod() { printf '%s\n' "$*" >> "$modes"; command chmod "$@"; }
                    guard_gm() {
                        printf '%s\n' "$*" >> "$runner_calls"
                        case "$*" in
                            "test -r $E/control/ack-1"|"test ! -w $E/control/ack-1") return 0 ;;
                            *) return 1 ;;
                        esac
                    }
                    guard_mapping_ready_activate() { return 0; }
                    guard_mapping_generation() { return 0; }
                    guard_mapping_snapshot() { [[ $5 == host-input ]]; }
                    guard_mapping_release() { return 0; }
                    guard_mapping_request_handle "$action" generation-1 net-1 profile nonce-1 host-input || return 1
                    [[ $(cat "$E/control/ack-1") == 'nonce-1 generation-1' ]] || return 1
                    grep -Eq '^-h 0:10001 .*/\.ack-1\.[^/]+$' "$owners" || return 1
                    grep -Eq '^640 .*/\.ack-1\.[^/]+$' "$modes" || return 1
                    grep -Fqx -- "test -r $E/control/ack-1" "$runner_calls" || return 1
                    grep -Fqx -- "test ! -w $E/control/ack-1" "$runner_calls" || return 1
                    [[ -z $(find "$E/control" -maxdepth 1 -name '*.tmp' -o -name '.ack-*' -print -quit) ]] || return 1
                    rm -rf "$scratch"
                ) || return 1
            done
            ;;
        full_dispatches_mapping_control)
            local cmd
            cmd=$(guard_runner_command full /src run1 /ev img tools man att prof) || return 1
            [[ $cmd == *'IT_CONTROL_DIR=/ev/control'* ]] || return 1
            [[ $cmd == *'RESOURCE_LEDGER_DIR=/ev/control/resources'* ]] || return 1
            [[ $cmd == *'IT_MAPPING=1'* ]] || return 1
            ;;
        full_mapping_ready_uses_safe_state_handler)
            local scratch rc=0
            scratch=$(mktemp -d)
            FULL_READY_TRACE=$scratch/trace
            RUN=fullrun E=$scratch/evidence RUNNER=gmtest
            GUARD_MAPPING_STATE=PREPARING GUARD_MAPPING_LAST_GENERATION=''
            MP_PROFILE_SHA256=profile
            mkdir -p "$E/control"
            GUARD_MAPPING_CONTROL_IDENTITY=$(guard_mapping_directory_identity "$E/control") || return 1
            guard_mapping_rules() { printf 'rules\n' >> "$FULL_READY_TRACE"; }
            guard_mapping_witness_install() { printf 'witness\n' >> "$FULL_READY_TRACE"; }
            guard_mapping_state_write() { printf 'state %s %s %s %s\n' "$@" >> "$FULL_READY_TRACE"; }
            guard_mapping_ack_publish() { printf 'ack\n' >> "$FULL_READY_TRACE"; printf '%s %s\n' "$4" "$5" > "$1/ack-$3"; }
            export FULL_READY_TRACE
            seq=1 last_nonce=''
            guard_full_mapping_request 'mapping-ready generation-1 net-1 profile nonce-1' || rc=$?
            [[ $rc == 0 ]] || return 1
            [[ $(cat "$FULL_READY_TRACE") == $'rules\nwitness\nstate '"$E/control/generations/generation-1/mapping-network.tsv"$' generation-1 net-1 profile\nack' ]] || return 1
            [[ $GUARD_MAPPING_STATE == ACTIVE && ${rules_start:-} == 0 && -f $E/control/ack-1 ]] || return 1
            : > "$FULL_READY_TRACE"
            rm -rf "$E/control"
            id() { printf '10001\n'; }
            chown() { printf 'owner %s\n' "$*" >> "$FULL_READY_TRACE"; }
            chmod() { printf 'mode %s\n' "$*" >> "$FULL_READY_TRACE"; }
            guard_mapping_control_prepare || return 1
            [[ $(cat "$FULL_READY_TRACE") == $'owner 0:10001 '"$E/control"$'\nmode 1770 '"$E/control" ]] || return 1
            rm -rf "$scratch"
            ;;
        mapping_sequence_order_is_closed)
            local cmd rc=0
            IT_MAPPING_ORDER=fallback,direct
            cmd=$(guard_runner_command mapping-sequence /src run1 /ev img tools man att prof) || return 1
            [[ $cmd == *'IT_MAPPING_ORDER='* && $cmd == *'fallback'* && $cmd == *'direct'* && $cmd == *'--mapping-sequence'* ]] || return 1
            IT_MAPPING_ORDER=direct,fallback
            guard_runner_command mapping-sequence /src run1 /ev img tools man att prof >/dev/null || return 1
            IT_MAPPING_ORDER=fallback,fallback
            guard_runner_command mapping-sequence /src run1 /ev img tools man att prof >/dev/null || rc=$?
            [[ $rc == 2 ]]
            ;;
        stale_ready_rejected)
            local MP_PROFILE_SHA256=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa rc=0
            GUARD_MAPPING_STATE=PREPARING
            GUARD_MAPPING_LAST_GENERATION=''
            guard_mapping_generation mapping-ready generation-1 net-1 "$MP_PROFILE_SHA256" || return 1
            guard_mapping_generation mapping-ready generation-1 net-1 "$MP_PROFILE_SHA256" >/dev/null 2>&1 || rc=$?
            [[ $rc == 65 ]] || return 1
            guard_mapping_generation mapping-release generation-1 net-1 "$MP_PROFILE_SHA256" || return 1
            rc=0
            guard_mapping_generation mapping-ready generation-1 net-1 "$MP_PROFILE_SHA256" >/dev/null 2>&1 || rc=$?
            [[ $rc == 65 ]] || return 1
            rc=0
            guard_mapping_generation mapping-ready generation-2 net-1 bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb >/dev/null 2>&1 || rc=$?
            [[ $rc == 65 ]]
            ;;
        release_verifies_ledger_and_endpoint)
            local MP_PROFILE_SHA256=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa calls=''
            GUARD_MAPPING_STATE=ACTIVE GUARD_MAPPING_GENERATION=generation-1 GUARD_MAPPING_NETWORK_ID=net-1
            guard_mapping_release_verify() { calls+=$'verify\n'; return 2; }
            guard_remove_rules_since() { calls+="remove\n"; }
            rc=0
            guard_mapping_release generation-1 net-1 "$MP_PROFILE_SHA256" 0 >/dev/null 2>&1 || rc=$?
            [[ $rc == 2 && $calls == $'verify\n' && $GUARD_MAPPING_STATE == ACTIVE ]]
            ;;
        release_failure_retains_active_rules)
            local MP_PROFILE_SHA256=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa rc=0
            GUARD_MAPPING_STATE=ACTIVE GUARD_MAPPING_GENERATION=generation-1 GUARD_MAPPING_NETWORK_ID=net-1
            OWN_RULES=('filter|-A BASE -j ACCEPT' 'filter|-A GEN-OK -j ACCEPT' 'filter|-A GEN-FAIL -j ACCEPT')
            guard_mapping_release_verify() { return 0; }
            iptables() { [[ $* != *GEN-FAIL* ]]; }
            guard_mapping_release generation-1 net-1 "$MP_PROFILE_SHA256" 1 >/dev/null 2>&1 || rc=$?
            [[ $rc == 2 && $GUARD_MAPPING_STATE == ACTIVE ]] || return 1
            [[ ${OWN_RULES[*]} == 'filter|-A BASE -j ACCEPT filter|-A GEN-FAIL -j ACCEPT' ]]
            ;;
        release_success_marks_released)
            local MP_PROFILE_SHA256=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
            GUARD_MAPPING_STATE=ACTIVE GUARD_MAPPING_GENERATION=generation-1 GUARD_MAPPING_NETWORK_ID=net-1
            OWN_RULES=('filter|-A BASE -j ACCEPT' 'filter|-A GEN -j ACCEPT')
            guard_mapping_release_verify() { return 0; }
            iptables() { return 0; }
            guard_mapping_release generation-1 net-1 "$MP_PROFILE_SHA256" 1 || return 1
            [[ $GUARD_MAPPING_STATE == RELEASED && $GUARD_MAPPING_LAST_GENERATION == generation-1 ]] || return 1
            [[ ${OWN_RULES[*]} == 'filter|-A BASE -j ACCEPT' ]]
            ;;
        timeout_is_thirty_seconds)
            [[ ${MAPPING_CONTROL_TIMEOUT_SECONDS:-} == 30 ]]
            ;;
        *) printf 'unknown contract case: %s\n' "$name" >&2; return 2 ;;
    esac
}
# 降权 runner 握手：登记 PID、等待启动许可、离开管理员私有工作目录。
runner_handshake() {
    local control manifest_hash start_ticks
    control=${IT_CONTROL_DIR:-$IT_EVIDENCE_DIR/control}
    trap 'runner_rc=$?; printf "RUNNER_EXIT=%s\n" "$runner_rc" > "${IT_CONTROL_DIR:-$IT_EVIDENCE_DIR/control}/runner-status.txt"' EXIT
    trap 'exit 143' TERM
    trap 'exit 130' INT
    if [[ -z ${GUARD_RUNNER_MANIFEST:-} ]]; then
        printf '%s\n' "$$" > "$control/runner.pid"
        while [[ ! -f $control/start ]]; do
            [[ ! -f $control/stop ]] || exit 143
            sleep 0.1
        done
        cd -- "$HERE/.." || exit $?
        return 0
    fi
    start_ticks=$(validation_proc_starttime "$$") || exit 77
    manifest_hash=$(validation_manifest_digest "$GUARD_RUNNER_MANIFEST") || exit 77
    printf 'pid\t%s\nstart_ticks\t%s\nboot_id\t%s\nmanifest_sha256\t%s\n' \
        "$$" "$start_ticks" "$(validation_host_boot_id)" "$manifest_hash" > "$control/runner-handshake.tsv.tmp" || exit 80
    mv "$control/runner-handshake.tsv.tmp" "$control/runner-handshake.tsv" || exit 80
    while [[ ! -f $control/prepare-start ]]; do
        [[ ! -f $control/stop ]] || exit 143
        sleep 0.1
    done
    [[ ! -f $control/stop ]] || exit 143
    # 降权后切换到可访问的源码目录，不继承管理员的私有工作目录。
    cd -- "$HERE/.." || exit $?
}

runner_integration() {
    local rc=0
    [[ $(id -u) != 0 && ${IT_NETWORK_GUARD_READY:-} == 1 ]] || exit 77
    if [[ -n ${GUARD_RUNNER_MANIFEST:-} || -n ${GUARD_RUNNER_ATTESTATION:-} ]]; then
        [[ -n ${GUARD_RUNNER_MANIFEST:-} && -n ${GUARD_RUNNER_ATTESTATION:-} ]] || exit 77
        validation_environment_verify "$GUARD_RUNNER_MANIFEST" "$GUARD_RUNNER_ATTESTATION" || exit $?
        [[ -n ${VE_DOCKER_ENDPOINT:-} ]] || exit 77
    fi
    bash "$HERE/test-docker-integration.sh" || rc=$?
    if (( rc == 0 )) && [[ -z ${IT_MAPPING_SCENARIO:-} && -z ${IT_FILTER:-} && -z ${IT_MAPPING_ORDER:-} ]]; then
        source "$HERE/docker-mapping-assertions.sh"
        integration_business_accept "$IT_EVIDENCE_DIR/control/mapping-business-summary.tsv" || rc=1
    fi
    exit "$rc"
}

case "${1:-}" in
    --contracts) contracts ;;
    --contract-case) [[ $# == 2 && -n $2 ]] || exit 2; contract_case "$2" ;;
    --mapping-fallback|--mapping-direct)
        # 单场景映射入口接线到集成入口：按所属场景设置 IT_MAPPING_SCENARIO，只运行对应场景。
        IT_MAPPING_SCENARIO=${1#--mapping-}
        export IT_MAPPING_SCENARIO
        runner_handshake
        runner_integration
        ;;
    --mapping-sequence)
        case "${IT_MAPPING_ORDER:-}" in fallback,direct|direct,fallback) ;; *) exit 2 ;; esac
        runner_handshake
        runner_integration
        ;;
    --mapping-probe)
        runner_handshake
        [[ ${IT_NETWORK_GUARD_READY:-} == 1 && -n ${GUARD_RUNNER_MANIFEST:-} && -n ${GUARD_RUNNER_ATTESTATION:-} ]] || exit 77
        validation_environment_verify "$GUARD_RUNNER_MANIFEST" "$GUARD_RUNNER_ATTESTATION" || exit $?
        [[ -n ${VE_DOCKER_ENDPOINT:-} ]] || exit 77
        source "$HERE/docker-mapping-probe.sh"
        source "$HERE/docker-network-fixture.sh"
        MAPPING_GENERATION=mapping-probe-1
        MPF_SCENARIO=mapping-probe
        unset MAPPING_ACK_GENERATION MAPPING_ASSERT_GENERATION
        mapping_prepare "$IT_MAPPING_PROFILE" mapping-probe "$IT_PRODUCT_IMAGE" "$IT_TOOLS_IMAGE" || exit $?
        mapping_probe_network=$(mapping_network_id_load) || exit 80
        mapping_ready "$IT_MAPPING_PROFILE" "$mapping_probe_network" "$MAPPING_GENERATION" || exit $?
        mapping_activate "$MAPPING_GENERATION" || exit $?
        mapping_fixture_start "$IT_MAPPING_PROFILE" mapping-probe "$IT_PRODUCT_IMAGE" "$IT_TOOLS_IMAGE" || exit 80
        mapping_probe_run "$IT_MAPPING_PROFILE" "$IT_PRODUCT_IMAGE" "$IT_TOOLS_IMAGE" "$IT_EVIDENCE_DIR"
        ;;
    --live|--integration|--startup-integration)
        runner_handshake
        if [[ $1 == --live ]]; then
            source "$HERE/docker-network-fixture.sh"
            network_probe
        elif [[ $1 == --startup-integration ]]; then
            [[ $(id -u) != 0 && ${IT_NETWORK_GUARD_READY:-} == 1 ]] || exit 77
            bash "$HERE/test-docker-startup-integration.sh"
        else
            # 子进程保留自己的清理 trap，外层握手 runner 独立采集退出码。
            runner_integration
        fi
        ;;
    *) printf 'usage: %s --contracts|--live\n' "$0" >&2; exit 2 ;;
esac
