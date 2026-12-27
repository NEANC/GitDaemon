#!/usr/bin/env bash
set -Eeuo pipefail
HERE=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$HERE/docker-mapping-fixture.sh"
source "$HERE/docker-mapping-assertions.sh"
source "$HERE/../scripts/git-mirror-sync.sh"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
LOG_FILE=$WORK/product.log
MAPPING_PROFILE=$WORK/profile
MAPPING_TOOLS_IMAGE=tools
MP_RUN_ID=run
MP_NETWORK_NAME=network
MP_D=140.82.112.13
MP_X=140.82.112.12
MP_U=140.82.112.11
MAPPING_ASSERT_PRODUCT=product
MAPPING_ASSERT_GENERATION=g1
MAPPING_ACK_GENERATION=g1
MAPPING_PROXY_HOST=gm-proxy
MAPPING_UPSTREAM_HOST=github.com
MAPPING_ASSERT_RESERVED_ADDR=198.18.0.1
printf 'profile\n' > "$MAPPING_PROFILE"
mapping_profile_load() { return 0; }
mapping_scenario_valid() { return 0; }
mapping_dns_container() { printf 'gm-run-dns\n'; }
mapping_fixture_wait() { return 0; }
mapping_fixture_docker() {
    printf '%s\n' "$*" >> "$WORK/docker.calls"
    case "$*" in
        *'logs product') printf '%s\n' "$MAPPING_PRODUCT_READY_MARK" ;;
        *'dig '* )
            case "$*" in
                *'gm-proxy A') printf ';; ->>HEADER<<- opcode: QUERY, status: NOERROR, id: 1\n;; flags: qr aa; QUERY: 1, ANSWER: 1\ngm-proxy. 0 IN A 140.82.112.12\n;; SERVER: 140.82.112.13#53\n' ;;
                *'github.com A')
                    if [[ -n ${MAPPING_DNS_FAKE_HOST:-} ]]; then
                        printf ';; ->>HEADER<<- opcode: QUERY, status: NOERROR, id: 1\n;; flags: qr aa; QUERY: 1, ANSWER: 1\ngithub.com. 0 IN A 140.82.112.11\n;; SERVER: 140.82.112.13#53\n'
                    else
                        printf ';; ->>HEADER<<- opcode: QUERY, status: NXDOMAIN, id: 1\n;; flags: qr aa; QUERY: 1, ANSWER: 0\n;; SERVER: 140.82.112.13#53\n'
                    fi
                    ;;
                *) printf ';; ->>HEADER<<- opcode: QUERY, status: NXDOMAIN, id: 1\n;; flags: qr aa; QUERY: 1, ANSWER: 0\n;; SERVER: 140.82.112.13#53\n' ;;
            esac
            ;;
        *'curl '*'http://github.com/') printf 'curl: (6) Could not resolve host: github.com\n' >&2; return 6 ;;
        *'curl '*'http://gm-proxy/') printf '* Trying %s:80...\ncurl: (28) Connection timed out\n' "$MP_X" >&2; return 28 ;;
        *'inspect -f {{.Id}} product') printf '%064d\n' 1 ;;
        *'inspect -f {{.HostConfig.NetworkMode}}'*) printf 'container:%064d|true|%s\n' 1 "$MAPPING_TOOLS_IMAGE" ;;
        *'inspect -f'* ) printf 'id-dns\n' ;;
    esac
}
# 记录重建的解析服务与共享产品网络的临时查询容器。
mapping_fixture_run() { printf '%s\n' "$*" >> "$WORK/created.calls"; printf 'new-%s\n' "$2"; }
# 对照模拟容器的角色核验身份。
resource_verify_object() {
    [[ $4 == dns-client && $2 == new-dns-client ]] || [[ $4 == product && $2 == "$(printf '%064d' 1)" ]]
}
resource_remove() { printf '%s\n' "$*" >> "$WORK/removed.calls"; }

dns_rebuild_and_restore() {
    local dir=$WORK/rebuild rc=0
    mkdir -p "$dir"
    MAPPING_DNS_FAKE_HOST=github.com MAPPING_DNS_FAKE_IP=$MP_U
    mapping_dns_set upstream mapping-fallback "$dir" || rc=$?
    [[ $rc == 0 ]] || return 1
    MAPPING_DNS_FAKE_HOST='' MAPPING_DNS_FAKE_IP=''
    mapping_scenario_dns_restore fallback mapping-fallback "$dir" || rc=$?
    [[ $rc == 0 ]] || return 1
    [[ $(grep -c 'container id-dns$' "$WORK/removed.calls") == 2 && $(grep -c ' dns ' "$WORK/created.calls") == 2 ]] || return 1
    [[ $(grep -c 'container new-dns-client$' "$WORK/removed.calls") == 5 && $(grep -c ' dns-client ' "$WORK/created.calls") == 5 ]] || return 1
    [[ $(wc -l < "$WORK/docker.calls") -ge 8 ]] || return 1
    [[ -f $dir/dns.restore && -f $dir/dns-rebuild-upstream.tsv && -f $dir/dns-rebuild-nxdomain.tsv ]]
}

dns_query_rejects_wrong_resolver() {
    local raw=$WORK/wrong-dig rc=0
    printf ';; ->>HEADER<<- opcode: QUERY, status: NXDOMAIN, id: 1\n;; flags: qr aa; QUERY: 1, ANSWER: 0\n;; SERVER: 1.1.1.1#53\n' > "$raw"
    mapping_dns_query product "$MP_D" github.com A "$raw" 0 >/dev/null || rc=$?
    [[ $rc == 80 ]]
}

dns_restart_failure_is_fixture_80() {
    local dir=$WORK/restart-failure rc=0
    mkdir -p "$dir"
    mapping_fixture_docker() {
        case "$1" in
            inspect) printf 'id-dns\n' ;;
            restart) return 9 ;;
        esac
    }
    mapping_dns_set upstream mapping-fallback "$dir" || rc=$?
    [[ $rc == 80 ]]
}

dns_restore_requires_system_resolution_and_product_readiness() {
    local dir=$WORK/system-restore rc=0
    mkdir -p "$dir"
    mapping_dns_set() { return 0; }
    mapping_scenario_dns_state() { printf 'github.com\tA\tNXDOMAIN\ngithub.com\tAAAA\tNXDOMAIN\ngm-proxy\tA\t%s\n' "$MP_X"; }
    mapping_scenario_product_ready() { return 1; }
    mapping_fixture_docker() {
        case "$*" in
            *'curl '*'http://github.com/') printf '* Trying %s:80...\n' "$MP_U" >&2; return 28 ;;
            *'curl '*'http://gm-proxy/') printf '* Trying %s:80...\n' "$MP_X" >&2; return 28 ;;
        esac
    }
    MAPPING_ASSERT_PRODUCT=product
    mapping_scenario_dns_restore fallback mapping-fallback "$dir" || rc=$?
    [[ $rc == 80 ]] || return 1
    mapping_scenario_product_ready() { return 0; }
    rc=0
    mapping_scenario_dns_restore fallback mapping-fallback "$dir" || rc=$?
    [[ $rc == 80 ]] || return 1
    mapping_fixture_docker() {
        case "$*" in
            *'curl '*'http://github.com/') printf 'curl: (6) Could not resolve host: github.com\n' >&2; return 6 ;;
            *'curl '*'http://gm-proxy/') printf '* Trying %s:80...\n' "$MP_X" >&2; return 28 ;;
        esac
    }
    rc=0
    mapping_scenario_dns_restore fallback mapping-fallback "$dir" || rc=$?
    [[ $rc == 0 ]]
}

dns_false_green_requires_refs_head_before_dns() {
    local dir=$WORK/false-green rc=0
    mkdir -p "$dir"
    printf '0\n' > "$dir/sync.exit"
    printf '0\n' > "$dir/fsck.exit"
    printf '传输失败：直连加动态地址映射\n%s\n' "$MAPPING_ASSERT_MARK_SYSTEM" > "$dir/sync.log"
    mkdir -p "$dir/control"
    : > "$dir/control/snapshot.content"
    printf 'abc\n' > "$dir/control/unique-commit"
    printf 'run_id\trun\nscenario\tmapping-fallback-dns-false-green\ngeneration\tg1\nnetwork_id\tid\nimage_id\timage\nprofile_sha256\thash\ninput_sha256\thash\nmanifest_sha256\thash\nunique_commit\tabc\n' > "$dir/identity.tsv"
    printf 'abc\trefs/heads/main\n' > "$dir/refs.expected"
    printf 'wrong\trefs/heads/main\n' > "$dir/refs.actual"
    printf 'abc\n' > "$dir/head.expected"
    printf 'wrong\n' > "$dir/head.actual"
    printf 'accept\t0\nreject\t0\ntotal\t0\n' > "$dir/proxy.before"
    printf 'accept\t0\nreject\t1\ntotal\t1\n' > "$dir/proxy.after"
    printf '0\n' > "$dir/upstream.before"
    printf '1\n' > "$dir/upstream.after"
    : > "$dir/connect.log"
    printf 'github.com\tA\t%s\ngithub.com\tAAAA\tNXDOMAIN\ngm-proxy\tA\t%s\n' "$MP_U" "$MP_X" > "$dir/dns.txt"
    printf ';; ->>HEADER<<- opcode: QUERY, status: NOERROR, id: 1\n;; flags: qr aa; QUERY: 1, ANSWER: 1\ngithub.com. 0 IN A %s\n;; SERVER: %s#53\n' "$MP_U" "$MP_D" > "$dir/dig-github.com-A.txt"
    printf ';; ->>HEADER<<- opcode: QUERY, status: NXDOMAIN, id: 1\n;; flags: qr aa; QUERY: 1, ANSWER: 0\n;; SERVER: %s#53\n' "$MP_D" > "$dir/dig-github.com-AAAA.txt"
    printf '0\n' > "$dir/dig-github.com-A.exit"
    printf '0\n' > "$dir/dig-github.com-AAAA.exit"
    : > "$dir/connect.before"
    printf 'authority=github.com:443\tmode=reject\tdial_target=-\n' > "$dir/connect.log"
    mapping_negative_rejected dns-false-green fallback "$dir" || rc=$?
    [[ $rc == 80 ]] || return 1
    printf 'abc\trefs/heads/main\n' > "$dir/refs.actual"
    printf 'abc\n' > "$dir/head.actual"
    rc=0
    mapping_negative_rejected dns-false-green fallback "$dir" || rc=$?
    [[ $rc == 0 && $MAPPING_ASSERT_REJECT_LAYER == dns && $MAPPING_ASSERT_JUDGE == 1 ]]
}

missing_invalid_and_unreachable_keep_distinct_causes() {
    local dir=$WORK/causes case_name rc
    mkdir -p "$dir"
    mapping_assert_require_files() { return 0; }
    printf 'run_id\trun\nscenario\tmapping-direct\ngeneration\tg1\nnetwork_id\tid\nimage_id\timage\nprofile_sha256\thash\ninput_sha256\thash\nmanifest_sha256\thash\nunique_commit\tabc\n' > "$dir/identity.tsv"
    printf 'abc\trefs/heads/main\n' > "$dir/refs.expected"
    cp "$dir/refs.expected" "$dir/refs.actual"
    printf 'abc\n' > "$dir/head.expected"
    cp "$dir/head.expected" "$dir/head.actual"
    printf '0\n' > "$dir/sync.exit"
    printf '0\n' > "$dir/fsck.exit"
    printf '传输失败：直连加动态地址映射\n%s\n' "$MAPPING_ASSERT_MARK_SYSTEM" > "$dir/sync.log"
    printf 'github.com\tA\t%s\ngithub.com\tAAAA\tNXDOMAIN\ngm-proxy\tA\t%s\n' "$MP_U" "$MP_X" > "$dir/dns.txt"
    printf ';; ->>HEADER<<- opcode: QUERY, status: NOERROR, id: 1\n;; flags: qr aa; QUERY: 1, ANSWER: 1\ngithub.com. 0 IN A %s\n;; SERVER: %s#53\n' "$MP_U" "$MP_D" > "$dir/dig-github.com-A.txt"
    printf ';; ->>HEADER<<- opcode: QUERY, status: NXDOMAIN, id: 1\n;; flags: qr aa; QUERY: 1, ANSWER: 0\n;; SERVER: %s#53\n' "$MP_D" > "$dir/dig-github.com-AAAA.txt"
    printf '0\n' > "$dir/dig-github.com-A.exit"
    printf '0\n' > "$dir/dig-github.com-AAAA.exit"
    printf 'accept\t0\nreject\t0\ntotal\t0\n' > "$dir/proxy.before"
    cp "$dir/proxy.before" "$dir/proxy.after"
    MAPPING_ASSERT_SNAPSHOT_MODE=unallocated MP_N=140.82.112.14
    mkdir -p "$dir/control"
    printf 'run_id\trun\nscenario\tmapping-direct-unreachable-map-system\ngeneration\tg1\nnetwork_id\tid\nimage_id\timage\nprofile_sha256\thash\ninput_sha256\thash\nmanifest_sha256\thash\nunique_commit\tabc\n' > "$dir/identity.tsv"
    printf 'abc\n' > "$dir/control/unique-commit"
    printf '%s github.com\n' "$MP_N" > "$dir/control/snapshot.content"
    : > "$dir/connect.before"
    : > "$dir/connect.log"
    rc=0
    mapping_negative_rejected unreachable-map-system direct "$dir" || rc=$?
    [[ $rc == 80 ]] || return 1
    printf '%s\n' "$MP_N" > "$dir/unreachable.txt"
    printf 'curl: (7) Failed to connect to %s port 443: Connection refused\n' "$MP_N" > "$dir/unreachable.log"
    printf '7\n' > "$dir/unreachable.exit"
    rc=0
    mapping_negative_rejected unreachable-map-system direct "$dir" || rc=$?
    [[ $rc == 0 && $MAPPING_ASSERT_REJECT_LAYER == dns ]] || return 1
    for evidence in '' 'curl: (7) Failed to connect to unrelated.example port 443: Connection refused' \
        "curl: (7) Failed to connect to $MP_N port 80: Connection refused" \
        "curl: (7) Failed to connect to $MP_N port 4430: Connection refused" \
        "curl: (7) Failed to connect to $MP_N port 443x: Connection refused" \
        "curl: (7) Failed to connect to $MP_N:4430: Connection refused" \
        "curl: (7) Failed to connect to $MP_N:443x: Connection refused" \
        "curl: (6) Could not resolve host: $MP_N"; do
        printf '%s\n' "$evidence" > "$dir/unreachable.log"
        rc=0
        mapping_negative_rejected unreachable-map-system direct "$dir" || rc=$?
        [[ $rc == 80 ]] || return 1
    done
    for evidence in "curl: (7) Failed to connect to $MP_N port 443: Connection refused" \
        "curl: (7) Failed to connect to $MP_N port 443, Connection refused" \
        "curl: (7) Failed to connect to $MP_N:443 (Connection refused)" \
        "curl: (7) Failed to connect to $MP_N port 443"; do
        printf '%s\n' "$evidence" > "$dir/unreachable.log"
        rc=0
        mapping_negative_rejected unreachable-map-system direct "$dir" || rc=$?
        [[ $rc == 0 && $MAPPING_ASSERT_REJECT_LAYER == dns ]] || return 1
    done
    printf 'curl: (7) Failed to connect to %s port 443: Connection refused\n' "$MP_N" > "$dir/unreachable.log"
    printf '1\n' > "$dir/sync.exit"
    printf 'snapshot\tabsent\nresolve_count\t0\n' > "$dir/validator.tsv"
    printf '无地址快照，使用系统 DNS\n' > "$dir/validator.log"
    printf 'HEAD\n' > "$dir/head.actual"
    : > "$dir/refs.actual"
    printf '128\n' > "$dir/head.exit"
    printf '0\n' > "$dir/upstream.before"
    printf '0\n' > "$dir/upstream.after"
    : > "$dir/connect.log"
    : > "$dir/connect.before"
    printf 'github.com\tA\tNXDOMAIN\ngithub.com\tAAAA\tNXDOMAIN\ngm-proxy\tA\t%s\n' "$MP_X" > "$dir/dns.txt"
    for case_name in missing-map invalid-map; do
        printf 'run_id\t%s\nscenario\tmapping-direct-%s\ngeneration\t%s\nnetwork_id\tid\nimage_id\timage\nprofile_sha256\thash\ninput_sha256\thash\nmanifest_sha256\thash\nunique_commit\tabc\n' "$MP_RUN_ID" "$case_name" "$MAPPING_ASSERT_GENERATION" > "$dir/identity.tsv"
        if [[ $case_name == missing-map ]]; then MAPPING_ASSERT_SNAPSHOT_MODE=none; else MAPPING_ASSERT_SNAPSHOT_MODE=reserved; fi
        if [[ $case_name == missing-map ]]; then
            printf '无地址快照，使用系统 DNS\n' > "$dir/validator.log"
            printf 'snapshot\tabsent\nresolve_count\t0\n' > "$dir/validator.tsv"
            : > "$dir/control/snapshot.content"
        else
            printf '地址快照无效，忽略动态映射\n' > "$dir/validator.log"
            printf 'snapshot\tpresent\nresolve_count\t0\n' > "$dir/validator.tsv"
            printf '%s github.com\n' "$MAPPING_ASSERT_RESERVED_ADDR" > "$dir/control/snapshot.content"
        fi
        printf '%s\n传输失败：直连系统 DNS\nfatal: unable to access '\''https://%s/%s/%s.git/'\'': Could not resolve host: %s\n' "$(cat "$dir/validator.log")" "$MAPPING_UPSTREAM_HOST" "$MAPPING_UPSTREAM_OWNER" "$MAPPING_UPSTREAM_REPO" "$MAPPING_UPSTREAM_HOST" > "$dir/sync.log"
        rc=0
        mapping_negative_rejected "$case_name" direct "$dir" || rc=$?
        if [[ $case_name == missing-map ]]; then
            [[ $rc == 0 && $MAPPING_ASSERT_REJECT_LAYER == sync ]] || return 1
        else
            [[ $rc == 0 && $MAPPING_ASSERT_JUDGE == 1 && $MAPPING_ASSERT_REJECT_LAYER == sync ]] || return 1
        fi
        printf '%s\n' "$MAPPING_ASSERT_MARK_MAPPING" >> "$dir/sync.log"
        rc=0
        mapping_negative_rejected "$case_name" direct "$dir" || rc=$?
        [[ $rc == 1 ]] || return 1
    done
}

missing_invalid_require_real_judge() {
    local dir=$WORK/false-green case_name rc
    [[ -f $dir/identity.tsv ]] || return 1
    printf '1\n' > "$dir/sync.exit"
    printf 'snapshot\tabsent\nresolve_count\t0\n' > "$dir/validator.tsv"
    printf '无地址快照，使用系统 DNS\n' > "$dir/validator.log"
    printf 'HEAD\n' > "$dir/head.actual"
    : > "$dir/refs.actual"
    printf '128\n' > "$dir/head.exit"
    printf '0\n' > "$dir/upstream.before"
    printf '0\n' > "$dir/upstream.after"
    : > "$dir/connect.before"
    printf 'authority=github.com:443\tmode=reject\tdial_target=-\n' > "$dir/connect.log"
    printf 'github.com\tA\tNXDOMAIN\ngithub.com\tAAAA\tNXDOMAIN\ngm-proxy\tA\t%s\n' "$MP_X" > "$dir/dns.txt"
    for case_name in missing-map invalid-map; do
        printf 'run_id\t%s\nscenario\tmapping-fallback-%s\ngeneration\t%s\nnetwork_id\tid\nimage_id\timage\nprofile_sha256\thash\ninput_sha256\thash\nmanifest_sha256\thash\nunique_commit\tabc\n' "$MP_RUN_ID" "$case_name" "$MAPPING_ASSERT_GENERATION" > "$dir/identity.tsv"
        if [[ $case_name == invalid-map ]]; then
            printf '%s github.com\n' "$MAPPING_ASSERT_RESERVED_ADDR" > "$dir/control/snapshot.content"
            printf '地址快照无效，忽略动态映射\n' > "$dir/validator.log"
            printf 'snapshot\tpresent\nresolve_count\t0\n' > "$dir/validator.tsv"
        else
            : > "$dir/control/snapshot.content"
            printf '无地址快照，使用系统 DNS\n' > "$dir/validator.log"
            printf 'snapshot\tabsent\nresolve_count\t0\n' > "$dir/validator.tsv"
        fi
        printf '传输失败：配置的 HTTPS 代理\n%s\n传输失败：直连系统 DNS\nfatal: unable to access '\''https://%s/%s/%s.git/'\'': Could not resolve host: %s\n' "$(cat "$dir/validator.log")" "$MAPPING_UPSTREAM_HOST" "$MAPPING_UPSTREAM_OWNER" "$MAPPING_UPSTREAM_REPO" "$MAPPING_UPSTREAM_HOST" > "$dir/sync.log"
        printf 'accept\t0\nreject\t1\ntotal\t1\n' > "$dir/proxy.after"
        MAPPING_ASSERT_JUDGE=0 rc=0
        mapping_negative_rejected "$case_name" fallback "$dir" || rc=$?
        if [[ $case_name == missing-map ]]; then
            [[ $rc == 0 && $MAPPING_ASSERT_JUDGE == 1 && $MAPPING_ASSERT_REJECT_LAYER == sync ]] || return 1
        else
            [[ $rc == 0 && $MAPPING_ASSERT_JUDGE == 1 && $MAPPING_ASSERT_REJECT_LAYER == sync ]] || return 1
        fi
    done
}

reserved_snapshots_never_generate_resolve() {
    local addr snap=$WORK/reserved-snapshot
    for addr in 10.0.0.9 172.16.0.9 192.168.0.9 192.0.2.9 198.51.100.9 203.0.113.9 198.18.0.9 198.19.255.9; do
        printf '%s github.com\n' "$addr" > "$snap"
        GM_CONFIG[ENABLE_HOSTS_UPDATE]=yes GITHUB_HOST=github.com GM_RESOLVE_ARGS=()
        load_resolve_args "$snap" >/dev/null || return 1
        (( ${#GM_RESOLVE_ARGS[@]} == 0 )) || return 1
    done
}

missing_snapshot_never_generates_resolve() {
    local snap=$WORK/absent-snapshot
    GM_CONFIG[ENABLE_HOSTS_UPDATE]=yes GITHUB_HOST=github.com GM_RESOLVE_ARGS=()
    load_resolve_args "$snap" >/dev/null || return 1
    (( ${#GM_RESOLVE_ARGS[@]} == 0 ))
}

unreachable_probe_rejects_empty_and_unrelated_failure() {
    local dir=$WORK/probe rc=0
    mkdir -p "$dir"
    MP_N=140.82.112.14
    mapping_fixture_docker() { return 7; }
    mapping_scenario_unreachable_probe product "$dir" || rc=$?
    [[ $rc == 80 ]] || return 1
    [[ $(cat "$dir/unreachable.exit") == 7 ]] || return 1
    mapping_fixture_docker() { printf 'curl: (7) Failed to connect to unrelated.example:443\n'; return 7; }
    rc=0
    mapping_scenario_unreachable_probe product "$dir" || rc=$?
    [[ $rc == 80 ]] || return 1
    mapping_fixture_docker() { printf 'curl: (7) Failed to connect to %s port 443: Connection refused\n' "$MP_N"; return 7; }
    rc=0
    mapping_scenario_unreachable_probe product "$dir" || rc=$?
    [[ $rc == 0 && -s $dir/unreachable.log && $(cat "$dir/unreachable.exit") == 7 ]] || return 1
    # 新旧 curl 超时文案都必须绑定最近一次拨号的目标和退出码。
    local message
    for message in 'Connection timed out after 2001 milliseconds' 'Connection timeout after 2001 ms'; do
        printf '*   Trying %s:443...\ncurl: (28) %s\n' "$MP_N" "$message" > "$dir/unreachable.log"
        mapping_assert_unreachable_log "$dir/unreachable.log" 28 || return 1
        if mapping_assert_unreachable_log "$dir/unreachable.log" 7; then return 1; fi
        printf '*   Trying %s:443...\n*   Trying %s:443...\ncurl: (28) %s\n' "$MP_N" "$MP_U" "$message" > "$dir/unreachable.log"
        if mapping_assert_unreachable_log "$dir/unreachable.log" 28; then return 1; fi
    done
    mapping_fixture_docker() { printf 'curl: (7) Failed to connect to %s port 443: Connection refused\n' "$MP_N"; return 28; }
    rc=0
    mapping_scenario_unreachable_probe product "$dir" || rc=$?
    [[ $rc == 80 && $(cat "$dir/unreachable.exit") == 28 ]]
}

dns_negative_four_cases_require_complete_evidence() {
    local case_name kind dir rc value file
    for case_name in dns-false-green unreachable-map-system; do
        for kind in fallback direct; do
            dir=$WORK/$case_name-$kind
            mkdir -p "$dir/control"
            printf 'run_id\trun\nscenario\tmapping-%s-%s\ngeneration\tg1\nnetwork_id\tid\nimage_id\timage\nprofile_sha256\thash\ninput_sha256\thash\nmanifest_sha256\thash\nunique_commit\tabc\n' "$kind" "$case_name" > "$dir/identity.tsv"
            printf 'abc\trefs/heads/main\n' > "$dir/refs.expected"
            cp "$dir/refs.expected" "$dir/refs.actual"
            printf 'abc\n' > "$dir/head.expected"
            cp "$dir/head.expected" "$dir/head.actual"
            printf 'abc\n' > "$dir/control/unique-commit"
            printf '0\n' > "$dir/fsck.exit"
            printf '0\n' > "$dir/sync.exit"
            printf '传输失败：直连加动态地址映射\n%s\n' "$MAPPING_ASSERT_MARK_SYSTEM" > "$dir/sync.log"
            printf 'github.com\tA\t%s\ngithub.com\tAAAA\tNXDOMAIN\ngm-proxy\tA\t%s\n' "$MP_U" "$MP_X" > "$dir/dns.txt"
            printf ';; ->>HEADER<<- opcode: QUERY, status: NOERROR, id: 1\n;; flags: qr aa; QUERY: 1, ANSWER: 1\ngithub.com. 0 IN A %s\n;; SERVER: %s#53\n' "$MP_U" "$MP_D" > "$dir/dig-github.com-A.txt"
            printf ';; ->>HEADER<<- opcode: QUERY, status: NXDOMAIN, id: 1\n;; flags: qr aa; QUERY: 1, ANSWER: 0\n;; SERVER: %s#53\n' "$MP_D" > "$dir/dig-github.com-AAAA.txt"
            printf '0\n' > "$dir/dig-github.com-A.exit"
            printf '0\n' > "$dir/dig-github.com-AAAA.exit"
            printf '0\n' > "$dir/upstream.before"
            printf '1\n' > "$dir/upstream.after"
            : > "$dir/connect.before"
            : > "$dir/connect.log"
            if [[ $kind == fallback ]]; then
                printf 'accept\t0\nreject\t0\ntotal\t0\n' > "$dir/proxy.before"
                printf 'accept\t0\nreject\t1\ntotal\t1\n' > "$dir/proxy.after"
                : > "$dir/connect.before"
                printf 'authority=github.com:443\tmode=reject\tdial_target=-\n' > "$dir/connect.log"
            else
                printf 'accept\t0\nreject\t0\ntotal\t0\n' > "$dir/proxy.before"
                cp "$dir/proxy.before" "$dir/proxy.after"
            fi
            if [[ $case_name == unreachable-map-system ]]; then
                MP_N=140.82.112.14
                printf '%s github.com\n' "$MP_N" > "$dir/control/snapshot.content"
                printf '%s\n' "$MP_N" > "$dir/unreachable.txt"
                printf 'curl: (7) Failed to connect to %s port 443: Connection refused\n' "$MP_N" > "$dir/unreachable.log"
                printf '7\n' > "$dir/unreachable.exit"
            else
                : > "$dir/control/snapshot.content"
            fi
            MAPPING_ASSERT_JUDGE=0 rc=0
            mapping_negative_rejected "$case_name" "$kind" "$dir" || rc=$?
            [[ $rc == 0 && $MAPPING_ASSERT_JUDGE == 1 && $MAPPING_ASSERT_REJECT_LAYER == dns ]] || return 1
            for file in dig-github.com-A.exit dig-github.com-AAAA.exit; do
                printf '9\n' > "$dir/$file"
                rc=0; mapping_negative_rejected "$case_name" "$kind" "$dir" || rc=$?
                [[ $rc == 80 ]] || return 1
                printf '0\n' > "$dir/$file"
            done
            if [[ $kind == fallback ]]; then
                : > "$dir/connect.log"
                rc=0; mapping_negative_rejected "$case_name" "$kind" "$dir" || rc=$?
                [[ $rc == 1 ]] || return 1
                printf 'authority=github.com:443\tmode=accept\tdial_target=140.82.112.11:443\n' > "$dir/connect.log"
                rc=0; mapping_negative_rejected "$case_name" "$kind" "$dir" || rc=$?
                [[ $rc == 1 ]] || return 1
                printf 'authority=other:443\tmode=reject\tdial_target=-\n' > "$dir/connect.log"
                rc=0; mapping_negative_rejected "$case_name" "$kind" "$dir" || rc=$?
                [[ $rc == 1 ]] || return 1
                printf 'authority=github.com:443\tmode=reject\tdial_target=-\n' > "$dir/connect.log"
            fi
            printf 'other\n' > "$dir/head.expected"
            printf 'other\n' > "$dir/head.actual"
            rc=0; mapping_negative_rejected "$case_name" "$kind" "$dir" || rc=$?
            [[ $rc == 80 ]] || return 1
            printf 'abc\n' > "$dir/head.expected"
            printf 'abc\n' > "$dir/head.actual"
            if [[ $kind == fallback ]]; then
                printf 'accept\t1\nreject\t0\ntotal\t1\n' > "$dir/proxy.after"
                rc=0; mapping_negative_rejected "$case_name" "$kind" "$dir" || rc=$?
                [[ $rc == 1 ]] || return 1
                printf 'accept\t0\nreject\t1\ntotal\t1\n' > "$dir/proxy.after"
            fi
            for file in control/unique-commit dns.txt; do
                cp "$dir/$file" "$dir/$file.saved"
                if [[ $file == dns.txt ]]; then
                    printf 'github.com\tA\t%s\ngithub.com\tAAAA\tNXDOMAIN\ngm-proxy\tA\t%s\n' "$MP_U" "$MP_X" >> "$dir/$file"
                else
                    printf 'other\n' > "$dir/$file"
                fi
                rc=0; mapping_negative_rejected "$case_name" "$kind" "$dir" || rc=$?
                [[ $rc == 80 ]] || return 1
                cp "$dir/$file.saved" "$dir/$file"
            done
            cp "$dir/identity.tsv" "$dir/identity.saved"
            printf 'run_id\tother\n' > "$dir/identity.tsv"
            rc=0; mapping_negative_rejected "$case_name" "$kind" "$dir" || rc=$?
            [[ $rc == 80 ]] || return 1
            cp "$dir/identity.saved" "$dir/identity.tsv"
            cp "$dir/dig-github.com-AAAA.txt" "$dir/dig-aaaa.saved"
            printf ';; ->>HEADER<<- opcode: QUERY, status: SERVFAIL, id: 1\n;; SERVER: %s#53\n' "$MP_D" > "$dir/dig-github.com-AAAA.txt"
            rc=0; mapping_negative_rejected "$case_name" "$kind" "$dir" || rc=$?
            [[ $rc == 80 ]] || return 1
            cp "$dir/dig-aaaa.saved" "$dir/dig-github.com-AAAA.txt"
            cp "$dir/proxy.after" "$dir/proxy.saved"
            if [[ $kind == fallback ]]; then cp "$dir/proxy.before" "$dir/proxy.after"; else printf 'accept\t0\nreject\t1\ntotal\t1\n' > "$dir/proxy.after"; fi
            rc=0; mapping_negative_rejected "$case_name" "$kind" "$dir" || rc=$?
            [[ $rc == 1 ]] || return 1
            cp "$dir/proxy.saved" "$dir/proxy.after"
            if [[ $case_name == unreachable-map-system ]]; then
                for value in 0 6 9; do
                    printf '%s\n' "$value" > "$dir/unreachable.exit"
                    rc=0; mapping_negative_rejected "$case_name" "$kind" "$dir" || rc=$?
                    [[ $rc == 80 ]] || return 1
                done
                printf '28\n' > "$dir/unreachable.exit"
                rc=0; mapping_negative_rejected "$case_name" "$kind" "$dir" || rc=$?
                [[ $rc == 80 ]] || return 1
                printf 'curl: (28) Failed to connect to %s port 443: Connection timed out\n' "$MP_N" > "$dir/unreachable.log"
                rc=0; mapping_negative_rejected "$case_name" "$kind" "$dir" || rc=$?
                [[ $rc == 0 ]] || return 1
                printf '7\n' > "$dir/unreachable.exit"
            fi
            printf '1\n' > "$dir/sync.exit"
            rc=0; mapping_negative_rejected "$case_name" "$kind" "$dir" || rc=$?
            [[ $rc == 80 ]] || return 1
        done
    done
}

product_dns_has_no_host_search_suffix() {
    local dir=$WORK/product-dns rc=0
    mkdir -p "$dir"
    MAPPING_PROFILE=$WORK/profile MAPPING_PRODUCT_IMAGE=product MP_P=140.82.112.10
    MAPPING_ASSERT_GENERATION=g1 MAPPING_ASSERT_CALIBRATED_GENERATION=g1 MAPPING_ACK_GENERATION=g1
    mapping_scenario_release_probe() { return 0; }
    resource_create_register() { return 0; }
    mapping_scenario_data_write() { return 0; }
    mapping_ca_volume() { printf 'ca\n'; }
    mapping_fixture_create() {
        printf '%s\n' "$*" > "$WORK/product.create"
        return 80
    }
    mapping_scenario_product_up direct mapping-direct "$dir" || rc=$?
    [[ $rc == 80 ]] || return 1
    grep -Fq -- '--dns-search=.' "$WORK/product.create"
}

failed=0
for name in dns_rebuild_and_restore dns_query_rejects_wrong_resolver dns_restart_failure_is_fixture_80 dns_restore_requires_system_resolution_and_product_readiness dns_false_green_requires_refs_head_before_dns missing_invalid_and_unreachable_keep_distinct_causes missing_invalid_require_real_judge reserved_snapshots_never_generate_resolve missing_snapshot_never_generates_resolve unreachable_probe_rejects_empty_and_unrelated_failure dns_negative_four_cases_require_complete_evidence product_dns_has_no_host_search_suffix; do
    rc=0
    ( "$name" ) || rc=$?
    printf '%s EXIT=%s\n' "$name" "$rc"
    [[ $rc == 0 ]] || failed=1
done
exit "$failed"
