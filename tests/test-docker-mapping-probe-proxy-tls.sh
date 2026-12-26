#!/usr/bin/env bash
set -Eeuo pipefail
HERE=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$HERE/docker-mapping-fixture.sh"
source "$HERE/docker-mapping-probe.sh"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# 以无 Docker 替身模拟登记 P、X 和代理接受端口的 CONNECT 计数。
mapping_fixture_state_load() { return 0; }
resource_ledger_dir() { printf '%s\n' "$WORK/ledger"; }
resource_ledger_load() { declare -gA RESOURCE_LEDGER_ACTIVE=(["container|$(printf '%064d' 1)"]='1|mapping-probe|probe|hash|digest|contract' ["container|$(printf '%064d' 3)"]="2|mapping-probe|proxy|hash|proxy-digest|$([[ $CASE_MODE == wrong-ledger ]] && printf other || printf contract)"); }
resource_verify_object() { [[ $* == "container $(printf '%064d' 1) mapping-probe probe digest" || $* == "container $(printf '%064d' 3) mapping-probe proxy proxy-digest" ]]; }
mapping_network_id_load() { printf '%064d\n' 2; }
validation_docker() {
    printf '%s\n' "$*" >> "$WORK/calls"
    if [[ $1 == inspect && ${3:-} == '{{.Id}}' ]]; then
        if [[ $4 == gm-contract-proxy ]]; then printf '%064d\n' 3; else printf '%064d\n' 1; fi
        return
    fi
    if [[ $1 == image && $2 == inspect ]]; then
        if [[ $5 == tools:stable ]]; then printf 'sha256:%064d\n' 5; else printf 'sha256:%064d\n' 4; fi
        return
    fi
    if [[ $CASE_MODE == wrong-x && $1 == inspect && ${4:-} == gm-contract-proxy ]]; then
        printf 'gm-contract-m-net|true|sha256:%064d|%064d|172.30.240.99|contract|mapping-probe|proxy\n' 5 2
        return
    fi
    if [[ $1 == inspect ]]; then
        if [[ $4 == gm-contract-proxy ]]; then
            printf 'gm-contract-m-net|true|sha256:%064d|%064d|172.30.240.12|contract|mapping-probe|proxy\n' 5 2
        else
            printf 'gm-contract-m-net|true|sha256:%064d|%064d|172.30.240.10\n' 4 2
        fi
        return
    fi
    if [[ $1 == exec && $3 == cat ]]; then
        [[ $2 == "$(printf '%064d' 3)" ]] || return 98
        case $4 in
            /var/lib/git-daemon/proxy/scenarios/mapping-probe/accept.count)
                [[ $CASE_MODE != missing-count ]] || return 9
                if [[ $CASE_MODE == invalid-count ]]; then printf 'invalid\n'; else cat "$WORK/count"; fi ;;
            /var/lib/git-daemon/proxy/scenarios/mapping-probe/connect.log) cat "$WORK/connect.log" ;;
            *) return 98 ;;
        esac
        return
    fi
    [[ $1 == exec && $2 == gm-contract-probe && $3 == curl ]] || return 98
    [[ $* == *'--proxytunnel'* && $* == *'--cacert /ca/upstream-ca.crt'* && $* == *'https://github.com/health.txt'* ]] || return 98
    [[ $* == *'--proxy-cacert /ca/proxy-ca.crt'* || $* == *'--proxy-cacert /ca/upstream-ca.crt'* ]] || return 98
    [[ $* == *'--resolve gm-proxy:8443:172.30.240.12'* || $* == *'--resolve wrong.gm-proxy:8443:172.30.240.12'* ]] || return 98
    [[ $* != *'--insecure'* && $* != *'--proxy-insecure'* && $* != *'8444'* ]] || return 98
    if [[ $* == *'--proxy-cacert /ca/upstream-ca.crt'* || $* == *'https://wrong.gm-proxy:8443'* ]]; then
        if [[ $CASE_MODE == accepted-bad-ca && $* == *'--proxy-cacert /ca/upstream-ca.crt'* ]] ||
           [[ $CASE_MODE == accepted-bad-san && $* == *'https://wrong.gm-proxy:8443'* ]]; then
            ( set +C; printf '2\n' > "$WORK/count" )
        fi
        if [[ $CASE_MODE == false-success ]]; then printf 'mapping-upstream-ok\n'; return 0; fi
        printf 'curl: (60) SSL certificate problem: certificate verify failed\n' >&2
        if [[ $CASE_MODE == wrong-exit ]]; then return 7; fi
        return 60
    fi
    if [[ $CASE_MODE == plus-two ]]; then
        ( set +C; printf '2\n' > "$WORK/count" )
        printf 'authority=github.com:443\tmode=accept\tdial_target=172.30.240.11:443\nauthority=github.com:443\tmode=accept\tdial_target=172.30.240.11:443\n' >> "$WORK/connect.log"
    else
        ( set +C; printf '1\n' > "$WORK/count" )
        printf 'authority=%s\tmode=accept\tdial_target=172.30.240.11:443\n' "$([[ $CASE_MODE == wrong-authority ]] && printf other.example:443 || printf github.com:443)" >> "$WORK/connect.log"
    fi
    if [[ $CASE_MODE == wrong-health ]]; then printf 'unrelated\n'; else printf 'mapping-upstream-ok\n'; fi
}

# 每种变异单独取证，核查原始退出码、外层证书限制和拒绝前零 CONNECT。
proxy_tls_case() (
    local mode=$1 expected=$2 rc=0
    CASE_MODE=$mode IT_NETWORK_GUARD_READY=1 MAPPING_GENERATION=g1 MAPPING_ACK_GENERATION=g1
    MP_RUN_ID=contract MP_P=172.30.240.10 MP_U=172.30.240.11 MP_X=172.30.240.12 MP_NETWORK_NAME=gm-contract-m-net
    MPF_RUN_ID=contract MPF_SCENARIO=mapping-probe MPF_PRODUCT_IMAGE=product:stable MPF_TOOLS_IMAGE=tools:stable MPF_UPSTREAM_IP=172.30.240.11
    MAPPING_PROXY_HOST=gm-proxy MAPPING_PROXY_ACCEPT_PORT=8443 MAPPING_UPSTREAM_HOST=github.com
    MAPPING_CLIENT_PROXY_CA=/ca/proxy-ca.crt MAPPING_CLIENT_UPSTREAM_CA=/ca/upstream-ca.crt
    printf '0\n' > "$WORK/count"
    : > "$WORK/connect.log"
    : > "$WORK/calls"
    local evidence=$WORK/$mode
    mkdir -p "$evidence"
    mapping_probe_check_proxy_tls profile product:stable tools:stable "$evidence" || rc=$?
    [[ $rc == "$expected" ]] || { printf '%s expected %s got %s\n' "$mode" "$expected" "$rc"; return 1; }
    if [[ $mode == ok ]]; then
        [[ $(cat "$evidence/proxy-tls-good.exit") == 0 && $(cat "$evidence/proxy-tls-ca.exit") == 60 && $(cat "$evidence/proxy-tls-san.exit") == 60 ]] || return 1
        [[ $(cat "$evidence/proxy-tls-good.before") == 0 && $(cat "$evidence/proxy-tls-good.after") == 1 ]] || return 1
        [[ $(cat "$evidence/proxy-tls-ca.before") == 1 && $(cat "$evidence/proxy-tls-ca.after") == 1 ]] || return 1
        [[ $(cat "$evidence/proxy-tls-san.before") == 1 && $(cat "$evidence/proxy-tls-san.after") == 1 ]] || return 1
        [[ $(cat "$evidence/proxy-tls-good.stdout") == mapping-upstream-ok && -s $evidence/proxy-tls-ca.stderr && -s $evidence/proxy-tls-san.stderr ]] || return 1
        [[ $(cat "$evidence/proxy-tls-good.connect.raw.log") == $'authority=github.com:443\tmode=accept\tdial_target=172.30.240.11:443' ]] || return 1
        [[ $(cat "$evidence/proxy-tls-good.connect.binding.tsv") == $'request\thttps://github.com/health.txt\nauthority\tgithub.com:443\tcount_before\t0\tcount_after\t1\tattribution\twindow-only' ]] || return 1
        [[ $(wc -l < "$WORK/calls") == 21 ]] || return 1
        [[ $(awk -v id="$(printf '%064d' 3)" '$1 == "exec" && $2 == id && $3 == "cat" && $4 == "/var/lib/git-daemon/proxy/scenarios/mapping-probe/accept.count" { count++ } $1 == "exec" && $2 == id && $3 == "cat" && $4 == "/var/lib/git-daemon/proxy/scenarios/mapping-probe/connect.log" { logs++ } END { print count+0, logs+0 }' "$WORK/calls") == '6 6' ]] || return 1
    fi
    if [[ $mode == wrong-x || $mode == wrong-ledger ]]; then
        [[ ! -e $evidence/proxy-tls-good.before && ! -s $WORK/connect.log ]] || return 1
        [[ $(awk '$1 == "exec" { n++ } END { print n+0 }' "$WORK/calls") == 0 ]] || return 1
        if [[ $mode == wrong-x ]]; then
            [[ $(wc -l < "$WORK/calls") == 6 ]] || return 1
        else
            [[ $(wc -l < "$WORK/calls") == 4 ]] || return 1
        fi
    fi
    if [[ $mode == plus-two || $mode == wrong-authority ]]; then
        [[ -s $evidence/proxy-tls-good.connect.raw.log && ! -e $evidence/proxy-tls-good.connect.binding.tsv ]] || return 1
    fi
    return 0
)

failed=0
for spec in ok:0 wrong-x:80 wrong-ledger:80 plus-two:80 wrong-authority:80 accepted-bad-ca:1 accepted-bad-san:1 false-success:1 wrong-exit:1 wrong-health:80 missing-count:80 invalid-count:80; do
    proxy_tls_case "${spec%:*}" "${spec#*:}" || { printf 'FAIL proxy_tls %s\n' "$spec"; failed=1; }
done
exit "$failed"
