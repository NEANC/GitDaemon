#!/usr/bin/env bash
set -Eeuo pipefail
if [[ $- == *x* ]]; then exec 3>&2; BASH_XTRACEFD=3; fi
HERE=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$HERE/docker-mapping-probe.sh"
source "$HERE/docker-wrong-upstream-san.sh"
WORK=$(mktemp -d "$HERE/../.test-tmp/upstream-tls.XXXXXXXX")
trap 'rm -rf "$WORK"' EXIT
MP_P=140.82.112.10 MP_U=140.82.112.11 MP_NETWORK_NAME=gm-mtest-m-net
MAPPING_UPSTREAM_HOST=github.com MAPPING_UPSTREAM_HEALTH=mapping-upstream-ok
MAPPING_CLIENT_UPSTREAM_CA=/ca/upstream-ca.crt
MAPPING_ACK_GENERATION=g1 MAPPING_GENERATION=g1
MAPPING_PRODUCT_IMAGE=product
MAPPING_ASSET_ROOT=/assets
mapping_probe_container() { printf 'gm-mtest-probe\n'; }
mapping_upstream_container() { printf 'gm-mtest-upstream\n'; }
mapping_negative_wrong_ca() { : > "$WORK/wrong-ca"; }
mapping_negative_upstream_ca_restore() { rm -f "$WORK/wrong-ca"; }
mapping_upstream_san_replace() { : > "$WORK/wrong-san"; }
mapping_upstream_san_restore() { rm -f "$WORK/wrong-san"; }
mapping_upstream_san_restart() { :; }
mapping_upstream_san_leaf() { printf '%s\n' "$2" > "$1/leaf.$2"; }
mapping_tls_client_upstream_ca_hash() {
    if [[ -f $WORK/wrong-ca ]]; then printf '%064d\n' 1; else printf '%064d\n' 0; fi
}
mapping_fixture_docker() {
    printf '%s\n' "$*" >> "$WORK/commands"
    if [[ $1 == inspect ]]; then printf '%s %s\n' "$MP_NETWORK_NAME" "$MP_P"; return 0; fi
    if [[ $1 == exec && $3 == sha256sum ]]; then printf '%064d  %s\n' 2 "$4"; return 0; fi
    case "$*" in
        *'curl '*'health.txt'*)
            if [[ -f $WORK/wrong-ca ]]; then printf 'curl: (60) SSL certificate problem: unable to get local issuer certificate\n' >&2; return 60; fi
            if [[ -f $WORK/wrong-san ]]; then printf 'curl: (60) SSL: no alternative certificate subject name matches target host name\n' >&2; return 60; fi
            printf '%s\n' "$MAPPING_UPSTREAM_HEALTH" ;;
        *) return 99 ;;
    esac
}
mapping_probe_check_upstream_tls profile product tools "$WORK" || rc=$?
[[ ${rc:-0} == 0 ]] || { printf 'closed loop returned %s\n' "$rc" >&2; cat "$WORK"/upstream-tls.*.log >&2; exit 1; }
for row in 'healthy 0 mapping-upstream-ok' 'wrong-ca 60 certificate' 'wrong-san 60 alternative' 'restored 0 mapping-upstream-ok'; do
    read -r phase expected marker <<< "$row"
    [[ $(cat "$WORK/upstream-tls.$phase.exit") == "$expected" ]] || exit 1
    [[ $(cat "$WORK/upstream-tls.$phase.log") == *"$marker"* ]] || exit 1
done
[[ $(wc -l < "$WORK/commands") == 7 ]] || { cat "$WORK/commands" >&2; exit 1; }
if grep -E -- '--proxy |--proxytunnel|--noproxy [^*]|--insecure' "$WORK/commands"; then exit 1; fi
[[ $(grep -Fc -- "--resolve github.com:443:$MP_U" "$WORK/commands") == 4 ]] || exit 1
[[ $(grep -Fc -- "--noproxy *" "$WORK/commands") == 4 ]] || exit 1
printf 'upstream TLS direct probe PASS\n'
mapping_probe_check_ipam() { return 0; }
mapping_probe_check_internal_peer() { return 0; }
mapping_probe_check_uid_ports() { return 0; }
mapping_probe_check_volume_owner() { return 0; }
mapping_probe_check_dns() { return 0; }
mapping_probe_check_proxy_tls() { return 0; }
IT_NETWORK_GUARD_READY=1
rc=0
mapping_probe_run profile product tools "$WORK/entry" || rc=$?
[[ $rc == 80 && ! -e $WORK/entry/probe-summary.tsv ]] || exit 1
for phase in healthy wrong-ca wrong-san restored; do
    [[ -s $WORK/entry/upstream-tls.$phase.log && -s $WORK/entry/upstream-tls.$phase.exit ]] || exit 1
done
[[ $(cat "$WORK/entry/upstream-tls.healthy.exit") == 0 && $(cat "$WORK/entry/upstream-tls.restored.exit") == 0 ]] || exit 1
[[ $(cat "$WORK/entry/upstream-tls.wrong-ca.exit") == 60 && $(cat "$WORK/entry/upstream-tls.wrong-san.exit") == 60 ]] || exit 1
[[ $(grep -Fc -- '--resolve github.com:443:140.82.112.11' "$WORK/commands") == 8 ]] || exit 1
printf 'probe entry reached upstream TLS; later check remains 80 PASS\n'
