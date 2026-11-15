#!/usr/bin/env bash
set -Eeuo pipefail
HERE=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$HERE/docker-mapping-probe.sh"

# 用冻结状态与模拟的 Docker inspect 输出覆盖网络身份和创建约束。
ipam_case() (
    local mode=$1 expected=$2 rc=0 actual scenario=mapping
    [[ $mode != probe-label && $mode != probe-wrong-scenario ]] || scenario=mapping-probe
    MPF_SCENARIO=$scenario
    MP_RUN_ID=contract MP_NETWORK_NAME=gm-contract-m-net MP_CIDR=172.30.240.0/24 MP_GATEWAY=172.30.240.1 MP_BRIDGE=mcontract
    MAPPING_LEDGER_SCENARIO=mapping MAPPING_LEDGER_ROLE=network
    validation_docker() { return 80; }
    mapping_network_id_load() { printf '%064d\n' 1; }
    mapping_fixture_docker() {
        [[ $1 == network && $2 == inspect && $3 == -f && $5 == "$(printf '%064d' 1)" ]] || return 80
        [[ $4 == '{{.Id}}|{{.Name}}|{{.Internal}}|{{.EnableIPv6}}|{{range .IPAM.Config}}{{.Subnet}}|{{.Gateway}}{{end}}|{{index .Options "com.docker.network.bridge.name"}}|{{index .Labels "gitdaemon.run"}}|{{index .Labels "gitdaemon.scenario"}}|{{index .Labels "gitdaemon.role"}}' ]] || return 80
        actual="$(printf '%064d' 1)|gm-contract-m-net|true|false|172.30.240.0/24|172.30.240.1|mcontract|contract|$scenario|network"
        case "$mode" in
            probe-wrong-scenario) actual=${actual/\|mapping-probe\|network/\|mapping\|network} ;;
            missing) return 1 ;;
            wrong-id) actual="$(printf '%064d' 2)|${actual#*|}" ;;
            wrong-name) actual=${actual/gm-contract-m-net/other-net} ;;
            wrong-run) actual=${actual/\|contract\|mapping\|network/\|other\|mapping\|network} ;;
            wrong-scenario) actual=${actual/\|mapping\|network/\|other\|network} ;;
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
for spec in ok:0 probe-label:0 probe-wrong-scenario:80 missing:80 wrong-id:80 wrong-name:80 wrong-run:80 wrong-scenario:80 wrong-role:80 non-internal:80 ipv6-enabled:80 wrong-subnet:80 wrong-gateway:80 wrong-bridge:80; do
    ipam_case "${spec%:*}" "${spec#*:}" || { printf 'FAIL ipam %s\n' "$spec"; failed=1; }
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
