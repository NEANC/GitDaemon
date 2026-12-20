#!/usr/bin/env bash
# 仅在 --network none 的一次性镜像内运行，验证真实 TLS 和 Git，不代替隔离拓扑验收。
set -Eeuo pipefail
source "$(dirname "$0")/docker-mapping-fixture.sh"
source "$(dirname "$0")/docker-mapping-probe.sh"
[[ $(busybox ls /sys/class/net | grep -vx bonding_masters) == lo && $EUID == 10001 ]] || exit 77
work=$(mktemp -d)
cd "$work"
export HOME=$work MAPPING_ASSET_ROOT=$work MAPPING_EVIDENCE_ROOT=$work/evidence
export MAPPING_UPSTREAM_HOST MAPPING_PROXY_HOST MAPPING_UPSTREAM_HEALTH MAPPING_UPSTREAM_PATH MAPPING_UPSTREAM_REF
MP_U=127.0.0.1 MP_X=127.0.0.1 MP_RUN_ID=local MPF_SCENARIO=mapping-probe
MAPPING_CLIENT_PROXY_CA=$work/proxy/tls/ca.crt
MAPPING_CLIENT_UPSTREAM_CA=$work/upstream/tls/ca.crt
MAPPING_UPSTREAM_REQUESTS=$work/evidence/requests.log
mapping_asset_script | sh
mapping_upstream_git_script | sh -s init
mapping_upstream_git_script | sh -s commit loopback >/dev/null
mapping_upstream_serve_script > serve
mapping_proxy_script > proxy.sh
chmod 700 proxy.sh
mkdir -p "$(mapping_proxy_scenario_dir mapping-probe)"
: > "$(mapping_proxy_log_path mapping-probe)"
# wait 被信号中断时，Bash 会清除 -p 的目标变量。
(
    # 模拟等待首个中继进程时收到信号。
    wait() { if [[ $1 == -n ]]; then unset completed; return 143; fi; builtin wait "$@"; }
    rc=0
    mapping_proxy_relay </dev/null 3>/dev/null 4>/dev/null 5</dev/null || rc=$?
    [[ $rc == 80 ]]
)
sh serve &
for port in 8443 8444; do
    mode=accept
    [[ $port == 8443 ]] || mode=reject
    "$work/proxy.sh" "$port" proxy/tls/srv.crt proxy/tls/srv.key "$(mapping_proxy_count_path mapping-probe "$port")" "$MP_U" "$mode" &
done
trap 'kill $(jobs -p) 2>/dev/null || :' EXIT
for ((i=0;i<50;i++)); do
    [[ -s $(mapping_proxy_count_path mapping-probe 8444) && -s $(mapping_proxy_count_path mapping-probe 8443) && -f evidence/requests.log ]] && break
    sleep 0.1
done
# 只替换容器调用边界，客户端、服务、计数及字节流均为真实进程。
mapping_fixture_docker() {
    [[ $1 == exec ]] || return 80
    shift 2
    "$@"
}
curl -fsS --retry 3 --retry-connrefused --max-time 5 --proxy-cacert "$MAPPING_CLIENT_PROXY_CA" --cacert "$MAPPING_CLIENT_UPSTREAM_CA" \
    --resolve gm-proxy:8443:127.0.0.1 --proxy https://gm-proxy:8443 https://github.com/health.txt | grep -Fx mapping-upstream-ok
printf 'TLS relay OK\n'

# 断网容器内三个端点共用回环网络。
mapping_probe_endpoints() {
    MP_PROBE_PEER=client MP_PROBE_PROXY=proxy MP_PROBE_UPSTREAM=server
}
# 在当前命名空间直接执行上游脚本。
mapping_upstream_git_run() {
    shift
    mapping_upstream_git_script | sh -s "$@"
}
mkdir proof
mapping_probe_upstream_tls_request client proof
[[ $(cat proof/upstream-tls.ca.exit) == 60 && $(cat proof/upstream-tls.san.exit) == 60 ]]
[[ $(cat proof/upstream-tls.restored.log) == "$MAPPING_UPSTREAM_HEALTH" ]]
printf 'Upstream TLS CA, SAN and recovery OK\n'
mapping_probe_check_connect_dial profile product tools proof
mapping_probe_check_git_resolve profile product tools proof
[[ $(cat proof/git-resolve/refs) == "$(git -C upstream/web/gitdaemon/fixture.git for-each-ref --format='%(objectname)%09%(refname)')" ]]
printf 'Git resolve and proxy checks OK\n'
