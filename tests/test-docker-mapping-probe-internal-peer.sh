#!/usr/bin/env bash
set -Eeuo pipefail
HERE=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$HERE/docker-mapping-fixture.sh"
source "$HERE/docker-mapping-probe.sh"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

mapping_fixture_docker() {
    printf '%s\n' "$*" >> "$WORK/docker.calls"
    if [[ $1 == inspect ]]; then
        case "${RESULT:-ok}" in
            wrong-network) printf '%s %s\n' other-net "$MP_P" ;;
            wrong-ip) printf '%s %s\n' "$MP_NETWORK_NAME" 172.30.240.99 ;;
            *) printf '%s %s\n' "$MP_NETWORK_NAME" "$MP_P" ;;
        esac
        return 0
    fi
    case "${RESULT:-ok}" in
        ok) printf '%s\n' "$MAPPING_UPSTREAM_HEALTH" ;;
        wrong) printf '%s\n' 'unexpected-health' ;;
        error-body-1) printf '1\n' ;;
        error) printf 'curl: (60) certificate verify failed\n' >&2; return 7 ;;
        exit-write-fail) mkdir "$WORK/internal-peer.raw.exit"; printf '%s\n' "$MAPPING_UPSTREAM_HEALTH" ;;
    esac
}

internal_peer_case() (
    local mode=$1 expected=$2 rc=0
    RESULT=$mode
    MP_RUN_ID=contract MP_P=172.30.240.10 MP_U=172.30.240.11 MP_NETWORK_NAME=gm-contract-m-net
    : > "$WORK/docker.calls"
    rm -f "$WORK/internal-peer.raw.log" "$WORK/internal-peer.raw.exit"
    mapping_probe_check_internal_peer profile product tools "$WORK" || rc=$?
    [[ $rc == "$expected" ]] || return 1
    local call
    [[ $(head -n 1 "$WORK/docker.calls") == "inspect -f "*' gm-contract-probe' ]] || return 1
    if [[ $mode == wrong-network || $mode == wrong-ip ]]; then
        [[ $(wc -l < "$WORK/docker.calls") == 1 ]]
        [[ ! -e $WORK/internal-peer.raw.log ]]
        return
    fi
    [[ $(wc -l < "$WORK/docker.calls") == 2 ]] || return 1
    call=$(tail -n 1 "$WORK/docker.calls")
    [[ $call == "exec gm-contract-probe curl "* ]] || return 1
    [[ $call == *' --noproxy * '* ]] || return 1
    [[ $call == *" --resolve $MAPPING_UPSTREAM_HOST:443:$MP_U "* ]] || return 1
    [[ $call == *" --cacert $MAPPING_CLIENT_UPSTREAM_CA "* ]] || return 1
    [[ $call == *"https://$MAPPING_UPSTREAM_HOST/health.txt" ]] || return 1
    [[ $call != *' --proxy '* && $call != *' --insecure '* ]] || return 1
    case "$mode" in
        ok) printf '%s\n' "$MAPPING_UPSTREAM_HEALTH" > "$WORK/expected" ;;
        wrong) printf 'unexpected-health\n' > "$WORK/expected" ;;
        error-body-1) printf '1\n' > "$WORK/expected" ;;
        error) printf 'curl: (60) certificate verify failed\n' > "$WORK/expected" ;;
    esac
    cmp -s "$WORK/expected" "$WORK/internal-peer.raw.log" || return 1
    [[ $(cat "$WORK/internal-peer.raw.exit") == "$( [[ $mode == error ]] && printf 7 || printf 0 )" ]]
)

failed=0
for spec in ok:0 wrong:80 error-body-1:80 error:80 wrong-network:80 wrong-ip:80; do
    ( internal_peer_case "${spec%:*}" "${spec#*:}" ) || { printf 'FAIL internal_peer %s\n' "$spec"; failed=1; }
done
for leaf in internal-peer.raw.log internal-peer.raw.exit; do
    for kind in existing symlink; do
        (
            MP_RUN_ID=contract MP_P=172.30.240.10 MP_U=172.30.240.11 MP_NETWORK_NAME=gm-contract-m-net
            : > "$WORK/docker.calls"
            rm -f "$WORK/internal-peer.raw.log" "$WORK/internal-peer.raw.exit"
            printf 'untouched\n' > "$WORK/target"
            if [[ $kind == symlink ]]; then
                ln -s "$WORK/target" "$WORK/$leaf"
            else
                printf 'untouched\n' > "$WORK/$leaf"
            fi
            rc=0
            mapping_probe_check_internal_peer profile product tools "$WORK" || rc=$?
            [[ $rc == 80 && $(wc -l < "$WORK/docker.calls") == 1 ]] || return 1
            [[ $(cat "$WORK/$leaf") == untouched && $(cat "$WORK/target") == untouched ]]
        ) || { printf 'FAIL internal_peer %s %s\n' "$leaf" "$kind"; failed=1; }
    done
done
(
    MP_RUN_ID=contract MP_P=172.30.240.10 MP_U=172.30.240.11 MP_NETWORK_NAME=gm-contract-m-net
    RESULT=exit-write-fail
    rm -f "$WORK/internal-peer.raw.log" "$WORK/internal-peer.raw.exit"
    : > "$WORK/docker.calls"
    rc=0
    mapping_probe_check_internal_peer profile product tools "$WORK" || rc=$?
    [[ $rc == 80 && -d $WORK/internal-peer.raw.exit && $(wc -l < "$WORK/docker.calls") == 2 ]]
) || { printf 'FAIL internal_peer exit write failure\n'; failed=1; }
exit "$failed"
