#!/usr/bin/env bash
set -Eeuo pipefail
HERE=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$HERE/docker-mapping-probe.sh"

# 用冻结状态与模拟的 Docker inspect 输出覆盖网络身份和创建约束。
ipam_case() (
    local mode=$1 expected=$2 rc=0 actual
    MP_RUN_ID=contract MP_NETWORK_NAME=gm-contract-m-net MP_CIDR=172.30.240.0/24 MP_BRIDGE=mcontract
    MAPPING_LEDGER_SCENARIO=mapping MAPPING_LEDGER_ROLE=network
    mapping_network_id_load() { printf '%064d\n' 1; }
    mapping_fixture_docker() {
        [[ $1 == network && $2 == inspect && $3 == -f && $5 == "$(printf '%064d' 1)" ]] || return 80
        actual="$(printf '%064d' 1)|gm-contract-m-net|true|false|172.30.240.0/24|mcontract|contract|mapping|network"
        case "$mode" in
            missing) return 1 ;;
            wrong-id) actual="$(printf '%064d' 2)|${actual#*|}" ;;
            wrong-name) actual=${actual/gm-contract-m-net/other-net} ;;
            wrong-run) actual=${actual/\|contract\|mapping\|network/\|other\|mapping\|network} ;;
            wrong-scenario) actual=${actual/\|mapping\|network/\|other\|network} ;;
            wrong-role) actual=${actual/%\|network/\|other} ;;
            non-internal) actual=${actual/\|true\|false\|/\|false\|false\|} ;;
            ipv6-enabled) actual=${actual/\|true\|false\|/\|true\|true\|} ;;
            wrong-subnet) actual=${actual/172.30.240.0\/24/172.30.241.0\/24} ;;
            wrong-bridge) actual=${actual/\|mcontract\|/\|other\|} ;;
        esac
        printf '%s\n' "$actual"
    }
    mapping_probe_check_ipam || rc=$?
    [[ $rc == "$expected" ]]
)

failed=0
for spec in ok:0 missing:80 wrong-id:80 wrong-name:80 wrong-run:80 wrong-scenario:80 wrong-role:80 non-internal:80 ipv6-enabled:80 wrong-subnet:80 wrong-bridge:80; do
    ipam_case "${spec%:*}" "${spec#*:}" || { printf 'FAIL ipam %s\n' "$spec"; failed=1; }
done
exit "$failed"
