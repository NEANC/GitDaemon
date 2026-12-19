#!/usr/bin/env bash
set -Eeuo pipefail
HERE=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$HERE/docker-mapping-fixture.sh"
source "$HERE/docker-mapping-probe.sh"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# 固定已登记夹具状态，不执行实际 Docker。
mapping_fixture_state_load() { return 0; }
resource_ledger_dir() { printf '%s\n' "$WORK/ledger"; }
resource_ledger_load() {
    declare -gA RESOURCE_LEDGER_ACTIVE=(["container|$(printf '%064d' 1)"]='1|mapping-probe|probe|hash|digest|contract')
    if [[ $CASE_MODE == wrong-ledger ]]; then RESOURCE_LEDGER_ACTIVE["container|$(printf '%064d' 1)"]='1|mapping-probe|other|hash|digest|contract'; fi
}
# 核对产品探针和共享网络的 DNS 工具容器身份。
resource_verify_object() {
    [[ $* == "container $(printf '%064d' 1) mapping-probe probe digest" ||
        $* == "container dns-tool mapping-probe dns-client " ]]
}

# 工具容器只能加入已核验的产品探针网络命名空间。
mapping_fixture_run() {
    [[ $* == "mapping-probe dns-client --name gm-contract-dns-client --user 10001:10001 --read-only --cap-drop ALL --security-opt no-new-privileges --network container:$(printf '%064d' 1) --entrypoint sleep tools:stable 120" ]] || return 98
    printf 'dns-tool\n'
}

# 清理必须指向本轮登记的工具容器。
resource_remove() { [[ $* == 'container dns-tool' ]]; }

mapping_network_id_load() { printf '%064d\n' 2; }

# 仅替换受验证的 Docker 边界；逐条检验真实探针产出的原始取证。
validation_docker() {
    printf '%s\n' "$*" >> "$WORK/calls"
    if [[ $1 == image && ${2:-} == inspect && ${3:-} == -f && ${4:-} == '{{.Id}}' ]]; then
        [[ ${5:-} == product:stable ]] || return 98
        [[ ${CASE_MODE:-} != invalid-image-id ]] || { printf 'invalid-id\n'; return 0; }
        printf 'sha256:%064d\n' 4
        return 0
    fi
    if [[ $1 == inspect ]]; then
        if [[ $4 == dns-tool && $3 == '{{.HostConfig.NetworkMode}}|{{.State.Running}}|{{.Image}}' ]]; then
            printf 'container:%064d|true|tools:stable\n' 1
            return 0
        fi
        if [[ ${2:-} == -f && ${3:-} == '{{.Id}}' ]]; then printf '%064d\n' 1; return 0; fi
        if [[ ${3:-} == '{{.HostConfig.NetworkMode}}|{{.State.Running}}|{{.Image}}|{{(index .NetworkSettings.Networks "gm-contract-m-net").NetworkID}}|{{(index .NetworkSettings.Networks "gm-contract-m-net").IPAddress}}' ]]; then
            local network=$(printf '%064d' 2) state=true image
            image=$(printf 'sha256:%064d' 4)
            [[ ${CASE_MODE:-} != wrong-network-id ]] || network=$(printf '%064d' 3)
            [[ ${CASE_MODE:-} != stopped ]] || state=false
            [[ ${CASE_MODE:-} != wrong-image ]] || image=$(printf 'sha256:%064d' 5)
            [[ ${CASE_MODE:-} != wrong-attachment ]] || { printf 'other-net|true|%s|%064d|%s\n' "$image" 2 "$MP_P"; return 0; }
            printf 'gm-contract-m-net|%s|%s|%s|%s\n' "$state" "$image" "$network" "$MP_P"
            return 0
        fi
        return 98
    fi
    [[ $# == 11 && $* == "exec dns-tool dig +nocmd +noedns +noauthority +time=1 +tries=1 @$MP_D "* ]] || return 98
    local name=${10} type=${11} status=NXDOMAIN answer=0 value='' resolver=$MP_D flags='qr aa' server_suffix=' (UDP)'
    if [[ $name == gm-proxy ]]; then status=NOERROR; answer=1; value=$MP_X; fi
    case "${CASE_MODE:-ok}" in
        missing-server) printf ';; no server\n' ; return 0 ;;
        wrong-server) resolver=1.1.1.1 ;;
        servfail) [[ $name != gm-proxy ]] || status=SERVFAIL ;;
        noerror-negative) [[ $name != github.com || $type != A ]] || status=NOERROR ;;
        wrong-question) name=other.example ;;
        duplicate-answer) [[ $name != gm-proxy ]] || answer=2 ;;
        no-aa-upstream) [[ $name != github.com || $type != A ]] || flags=qr ;;
        no-aa-proxy) [[ $name != gm-proxy ]] || flags=qr ;;
        duplicate-server) server_suffix=' (UDP)' ;;
        malformed-server) server_suffix=' (SCTP)' ;;
        tcp-server) server_suffix=' (TCP)' ;;
        no-transport) server_suffix='' ;;
        *) ;;
    esac
    [[ ${CASE_MODE:-} != failure ]] || { printf 'connection timed out\n' >&2; return 9; }
    if [[ ${CASE_MODE:-} == wrong-answer && $name == gm-proxy ]]; then value=172.30.240.99; fi
    if [[ ${CASE_MODE:-} == nxdomain-with-answer && $name == github.com ]]; then answer=1; value=$MP_X; fi
    if [[ ${CASE_MODE:-} == duplicate-answer && $name == gm-proxy ]]; then answer=2; fi
    printf ';; ->>HEADER<<- opcode: QUERY, status: %s, id: 1\n;; flags: %s; QUERY: 1, ANSWER: %s, AUTHORITY: 0, ADDITIONAL: 0\n;; QUESTION SECTION:\n;%s.\tIN\t%s\n' "$status" "$flags" "$answer" "$name" "$type"
    if (( answer )); then printf ';; ANSWER SECTION:\n%s.\t30\tIN\tA\t%s\n' "$name" "$value"; fi
    if [[ ${CASE_MODE:-} == duplicate-answer && $name == gm-proxy ]]; then printf '%s.\t30\tIN\tA\t%s\n' "$name" "$value"; fi
    printf ';; SERVER: %s#53(%s)%s\n' "$resolver" "$resolver" "$server_suffix"
    [[ ${CASE_MODE:-} != duplicate-server ]] || printf ';; SERVER: %s#53(%s)%s\n' "$resolver" "$resolver" "$server_suffix"
}

# 冻结代次及 P 地址建立后执行三次查询，不继承已有证据。
dns_case() (
    local mode=$1 expected=$2 rc=0 file
    CASE_MODE=$mode IT_NETWORK_GUARD_READY=1
    MAPPING_GENERATION=g-current MAPPING_ACK_GENERATION=g-current
    [[ $mode != no-ack ]] || MAPPING_ACK_GENERATION=stale
    [[ $mode != no-ready ]] || IT_NETWORK_GUARD_READY=0
    MP_RUN_ID=contract MP_P=172.30.240.10 MP_D=172.30.240.13 MP_X=172.30.240.12 MP_NETWORK_NAME=gm-contract-m-net
    MAPPING_UPSTREAM_HOST=github.com MAPPING_PROXY_HOST=gm-proxy
    MPF_RUN_ID=contract MPF_SCENARIO=mapping-probe MPF_PRODUCT_IMAGE=product:stable MPF_TOOLS_IMAGE=tools:stable
    : > "$WORK/calls"
    for file in "$WORK"/dns-*; do [[ ! -e $file && ! -L $file ]] || rm -f "$file"; done
    if [[ $mode == existing ]]; then printf 'untouched\n' > "$WORK/dns-github.com-A.stdout"; fi
    mapping_probe_check_dns profile product:stable tools:stable "$WORK" || rc=$?
    [[ $rc == "$expected" ]] || { printf 'mode=%s expected=%s actual=%s\n' "$mode" "$expected" "$rc"; return 1; }
    if [[ $mode == no-ack || $mode == no-ready ]]; then [[ ! -s $WORK/calls && ! -e $WORK/dns-github.com-A.stdout ]]; return; fi
    if [[ $mode == wrong-ledger ]]; then [[ $(wc -l < "$WORK/calls") == 1 && ! -e $WORK/dns-github.com-A.stdout ]]; return; fi
    if [[ $mode == invalid-image-id ]]; then [[ $(wc -l < "$WORK/calls") == 2 && ! -e $WORK/dns-github.com-A.stdout ]]; return; fi
    if [[ $mode == wrong-attachment || $mode == wrong-network-id || $mode == stopped || $mode == wrong-image ]]; then [[ $(wc -l < "$WORK/calls") == 3 && ! -e $WORK/dns-github.com-A.stdout ]]; return; fi
    if [[ $mode == existing ]]; then [[ $(cat "$WORK/dns-github.com-A.stdout") == untouched && $(wc -l < "$WORK/calls") == 4 ]]; return; fi
    [[ $(wc -l < "$WORK/calls") -ge 4 ]] || return 1
    if [[ $mode == ok ]]; then
        [[ $(wc -l < "$WORK/calls") == 7 ]] || return 1
        [[ $(sed -n '2p' "$WORK/calls") == 'image inspect -f {{.Id}} product:stable' ]] || return 1
        local -a expected_calls=(
            "exec dns-tool dig +nocmd +noedns +noauthority +time=1 +tries=1 @$MP_D github.com A"
            "exec dns-tool dig +nocmd +noedns +noauthority +time=1 +tries=1 @$MP_D github.com AAAA"
            "exec dns-tool dig +nocmd +noedns +noauthority +time=1 +tries=1 @$MP_D gm-proxy A"
        )
        local index=0
        for file in github.com-A github.com-AAAA gm-proxy-A; do
            [[ -s $WORK/dns-$file.stdout && -f $WORK/dns-$file.stderr && $(cat "$WORK/dns-$file.exit") == 0 ]] || return 1
            [[ $(sed -n "$((index + 5))p" "$WORK/calls") == "${expected_calls[index]}" ]] || return 1
            index=$((index + 1))
        done
        [[ ! -e $WORK/probe-summary.tsv && ! -e $WORK/mapping-full-summary.tsv ]]
    fi
)

failed=0
for spec in ok:0 tcp-server:0 no-transport:0 wrong-ledger:80 invalid-image-id:80 wrong-attachment:80 wrong-network-id:80 stopped:80 wrong-image:80 existing:80 wrong-server:1 wrong-answer:1 wrong-question:80 duplicate-answer:1 missing-server:80 duplicate-server:80 malformed-server:80 no-aa-upstream:1 no-aa-proxy:0 servfail:1 noerror-negative:1 failure:80 nxdomain-with-answer:1; do
    dns_case "${spec%:*}" "${spec#*:}" || { printf 'FAIL dns %s\n' "$spec"; failed=1; }
done
( dns_case no-ack 80 ) || { printf 'FAIL dns stale ACK\n'; failed=1; }
( dns_case no-ready 80 ) || { printf 'FAIL dns missing READY\n'; failed=1; }
exit "$failed"
