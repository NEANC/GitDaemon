#!/usr/bin/env bash
set -Eeuo pipefail
HERE=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$HERE/docker-mapping-probe.sh"
WORK=$(mktemp -d "$HERE/../.test-tmp/upstream-tls.XXXXXXXX")
trap 'rm -rf "$WORK"' EXIT
MP_P=140.82.112.10 MP_U=140.82.112.11 MP_NETWORK_NAME=gm-mtest-m-net
MAPPING_UPSTREAM_HOST=github.com MAPPING_UPSTREAM_HEALTH=mapping-upstream-ok
MAPPING_CLIENT_UPSTREAM_CA=/ca/upstream-ca.crt
MAPPING_ACK_GENERATION=g1 MAPPING_GENERATION=g1
mapping_probe_container() { printf 'gm-mtest-probe\n'; }
mapping_tls_client_upstream_ca_hash() { printf '%064d\n' 0; }
mapping_negative_wrong_ca() { printf 'wrong-ca\n' >> "$WORK/mutations"; return 80; }
mapping_fixture_docker() {
    printf '%s\n' "$*" >> "$WORK/commands"
    if [[ $1 == inspect ]]; then printf '%s %s\n' "$MP_NETWORK_NAME" "$MP_P"; return 0; fi
    case "$*" in
        *'curl '*'health.txt'*)
            printf '%s\n' "$MAPPING_UPSTREAM_HEALTH" ;;
        *) return 99 ;;
    esac
}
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
[[ $(cat "$WORK/entry/upstream-tls.healthy.exit") == 0 ]] || exit 1
[[ $(cat "$WORK/entry/upstream-tls.healthy.log") == "$MAPPING_UPSTREAM_HEALTH" ]] || exit 1
[[ $(wc -l < "$WORK/commands") == 2 ]] || { cat "$WORK/commands" >&2; exit 1; }
[[ $(grep -Fc -- "--resolve github.com:443:$MP_U" "$WORK/commands") == 1 ]] || exit 1
[[ $(grep -Fc -- '--noproxy *' "$WORK/commands") == 1 ]] || exit 1
if grep -E -- '--proxy |--proxytunnel|--noproxy [^*]|--insecure' "$WORK/commands"; then exit 1; fi
[[ ! -e $WORK/mutations ]] || { cat "$WORK/mutations" >&2; exit 1; }
[[ $(find "$WORK/entry" -maxdepth 1 -type f -name 'upstream-tls.*' | wc -l) == 2 ]] || exit 1
printf 'probe entry reached healthy upstream TLS only; later check remains 80 PASS\n'
