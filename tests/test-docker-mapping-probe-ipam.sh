#!/usr/bin/env bash
set -Eeuo pipefail
HERE=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$HERE/docker-mapping-probe.sh"

# 用冻结状态与模拟的 Docker inspect 输出覆盖网络身份和创建约束。
ipam_case() (
    local mode=$1 expected=$2 rc=0 actual scenario=mapping-probe
    MPF_SCENARIO=mapping-probe MPF_RUN_ID=contract
    MAPPING_GENERATION=g-current MAPPING_ACK_GENERATION=g-current
    MP_RUN_ID=contract MP_NETWORK_NAME=gm-contract-m-net MP_CIDR=172.30.240.0/24 MP_GATEWAY=172.30.240.1 MP_BRIDGE=mcontract
    [[ $mode != mutable-scenario ]] || MPF_SCENARIO=mapping
    [[ $mode != empty-fixture-scenario ]] || MPF_SCENARIO=''
    [[ $mode != wrong-profile-run ]] || MP_RUN_ID=other
    [[ $mode != mismatched-ack ]] || MAPPING_ACK_GENERATION=g-old
    [[ $mode != missing-fixture-run && $mode != load-fixture-run ]] || MPF_RUN_ID=''
    mapping_fixture_state_load() {
        [[ $mode != unreadable-fixture-state ]] || return 1
        [[ $mode != load-fixture-run ]] || MPF_RUN_ID=contract
        return 0
    }
    MAPPING_LEDGER_SCENARIO=mapping MAPPING_LEDGER_ROLE=network
    validation_docker() { return 80; }
    mapping_network_id_load() { [[ $mode != missing-network-id ]] || return 1; printf '%064d\n' 1; }
    mapping_fixture_docker() {
        [[ $1 == network && $2 == inspect && $3 == -f && $5 == "$(printf '%064d' 1)" ]] || return 80
        [[ $4 == '{{.Id}}|{{.Name}}|{{.Internal}}|{{.EnableIPv6}}|{{range .IPAM.Config}}{{.Subnet}}|{{.Gateway}}{{end}}|{{index .Options "com.docker.network.bridge.name"}}|{{index .Labels "gitdaemon.run"}}|{{index .Labels "gitdaemon.scenario"}}|{{index .Labels "gitdaemon.role"}}' ]] || return 80
        actual="$(printf '%064d' 1)|gm-contract-m-net|true|false|172.30.240.0/24|172.30.240.1|mcontract|contract|$scenario|network"
        case "$mode" in
            probe-wrong-scenario) actual=${actual/\|mapping-probe\|network/\|mapping\|network} ;;
            missing) return 1 ;;
            empty-facts) actual='' ;;
            truncated-facts) actual=${actual%|*} ;;
            empty-run-label) actual=${actual/\|contract\|mapping-probe\|network/\|\|mapping-probe\|network} ;;
            empty-role-label) actual=${actual/%\|network/\|} ;;
            missing-role-column) actual=${actual%|*} ;;
            wrong-id) actual="$(printf '%064d' 2)|${actual#*|}" ;;
            wrong-name) actual=${actual/gm-contract-m-net/other-net} ;;
            wrong-run) actual=${actual/\|contract\|mapping-probe\|network/\|other\|mapping-probe\|network} ;;
            wrong-scenario) actual=${actual/\|mapping-probe\|network/\|other\|network} ;;
            wrong-role) actual=${actual/%\|network/\|other} ;;
            non-internal) actual=${actual/\|true\|false\|/\|false\|false\|} ;;
            ipv6-enabled) actual=${actual/\|true\|false\|/\|true\|true\|} ;;
            wrong-subnet) actual=${actual/172.30.240.0\/24/172.30.241.0\/24} ;;
            wrong-gateway) actual=${actual/172.30.240.1/172.30.240.2} ;;
            wrong-bridge) actual=${actual/\|mcontract\|/\|other\|} ;;
        esac
        printf '%s\n' "$actual"
    }
    mapping_probe_check_ipam || rc=$?
    [[ $rc == "$expected" ]]
)

failed=0
for spec in ok:0 probe-wrong-scenario:1 missing:80 empty-facts:80 truncated-facts:80 empty-run-label:80 empty-role-label:80 missing-role-column:80 wrong-id:1 wrong-name:1 wrong-run:1 wrong-scenario:1 wrong-role:1 non-internal:1 ipv6-enabled:1 wrong-subnet:1 wrong-gateway:1 wrong-bridge:1; do
    ipam_case "${spec%:*}" "${spec#*:}" || { printf 'FAIL ipam %s\n' "$spec"; failed=1; }
done

# 即使夹具状态被改写，探针也只接受档案所属的本轮网络。
for spec in mutable-scenario:80 empty-fixture-scenario:80 mismatched-ack:80 wrong-profile-run:80 missing-fixture-run:80 load-fixture-run:0 unreadable-fixture-state:80 missing-network-id:80; do
    ipam_case "${spec%:*}" "${spec#*:}" || { printf 'FAIL ipam %s\n' "$spec"; failed=1; }
done

# 旧断言代次不得抢占当前网络/ACK；ACK 缺失则拒绝读取网络身份。
ipam_generation_case() (
    local mode=$1 expected=$2 rc=0 root network_read inspect_called
    root=$(mktemp -d)
    trap 'rm -rf "$root"' EXIT
    network_read=$root/network-read
    inspect_called=$root/inspect-called
    source "$HERE/docker-mapping-fixture.sh"
    IT_CONTROL_DIR=$root MAPPING_ASSERT_GENERATION=g-old MAPPING_GENERATION=g-current MAPPING_ACK_GENERATION=g-current
    MP_RUN_ID=contract MP_NETWORK_NAME=gm-contract-m-net MP_CIDR=172.30.240.0/24 MP_GATEWAY=172.30.240.1 MP_BRIDGE=mcontract
    MPF_RUN_ID=contract MPF_SCENARIO=mapping-probe
    [[ $mode != stale-ack ]] || MAPPING_ACK_GENERATION=g-old
    [[ $mode != no-ack ]] || MAPPING_ACK_GENERATION=''
    mkdir -p "$root/generations/g-old" "$root/generations/g-current"
    printf 'network_id\t%064d\n' 2 > "$root/generations/g-old/mapping-network.tsv"
    printf 'network_id\t%064d\n' 1 > "$root/generations/g-current/mapping-network.tsv"
    printf 'run_id\tcontract\nscenario\tmapping-probe\nproduct_image\tproduct\ntools_image\ttools\nupstream_ip\t172.30.240.11\n' > "$root/generations/g-current/mapping-fixture.tsv"
    mapping_network_id_load() {
        printf 'invoked\n' > "$network_read"
        local file key value
        file=$(mapping_network_state_file) || return 1
        while IFS=$'\t' read -r key value; do
            [[ $key == network_id && -n $value ]] || continue
            printf '%s\n' "$value"
            return 0
        done < "$file"
        return 1
    }
    validation_docker() {
        printf 'invoked\n' > "$inspect_called"
        [[ $1 == network && $2 == inspect && $5 == "$(printf '%064d' 1)" ]] || return 80
        printf '%064d|gm-contract-m-net|true|false|172.30.240.0/24|172.30.240.1|mcontract|contract|mapping-probe|network\n' 1
    }
    mapping_probe_check_ipam || rc=$?
    [[ $rc == "$expected" ]] || return 1
    if [[ $mode == current ]]; then
        [[ -s $network_read && -s $inspect_called ]]
    else
        [[ ! -e $network_read && ! -e $inspect_called ]]
    fi
)
for spec in current:0 stale-ack:80 no-ack:80; do
    ipam_generation_case "${spec%:*}" "${spec#*:}" || { printf 'FAIL ipam generation %s\n' "$spec"; failed=1; }
done

# 网络创建参数必须包含冻结网关，不接触任何 Docker 端点。
network_create_gateway_case() (
    source "$HERE/docker-mapping-fixture.sh"
    mapping_profile_load() {
        MP_RUN_ID=contract MP_NETWORK_NAME=gm-contract-m-net
        MP_CIDR=172.30.240.0/24 MP_GATEWAY=172.30.240.9 MP_BRIDGE=mcontract
    }
    mapping_network_state_file() { printf '%s\n' "$CASE_DIR/mapping-network.tsv"; }
    resource_create_register() {
        [[ " $* " == *' --gateway 172.30.240.9 '* ]] || return 1
        RESOURCE_CREATED_ID=network-id
    }
    local id CASE_DIR
    CASE_DIR=$(mktemp -d)
    trap 'rm -rf "$CASE_DIR"' EXIT
    id=$(mapping_network_create profile ledger) || return 1
    [[ $id == network-id ]]
)
network_create_gateway_case || { printf 'FAIL network create frozen gateway\n'; failed=1; }

# 探针缺少受验证的端点包装器时须在 Docker 调用前拒绝。
ipam_requires_validation_docker() (
    source "$HERE/docker-mapping-fixture.sh"
    MP_RUN_ID=contract MP_NETWORK_NAME=gm-contract-m-net MP_CIDR=172.30.240.0/24
    MAPPING_GENERATION=g-current MAPPING_ACK_GENERATION=g-current
    MP_GATEWAY=172.30.240.1 MP_BRIDGE=mcontract
    mapping_network_id_load() { printf '%064d\n' 1; }
    local rc=0 called
    called=$(mktemp)
    trap 'rm -f "$called"' EXIT
    command() { printf 'invoked\n' > "$called"; return 99; }
    mapping_probe_check_ipam || rc=$?
    [[ $rc == 80 && ! -s $called ]]
)
ipam_requires_validation_docker || { printf 'FAIL ipam missing validation_docker\n'; failed=1; }
exit "$failed"
