#!/usr/bin/env bash
set -Eeuo pipefail
HERE=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$HERE/docker-resource-ledger.sh"
source "$HERE/docker-mapping-fixture.sh"
source "$HERE/docker-mapping-probe.sh"
WORK=$(mktemp -d)
WORK=$(cd "$WORK" && pwd -P)
trap 'rm -rf "$WORK"' EXIT
MP_RUN_ID=mtest MP_P=140.82.112.10 MP_U=140.82.112.11 MP_NETWORK_NAME=gm-mtest-m-net
MAPPING_UPSTREAM_HOST=github.com MAPPING_UPSTREAM_HEALTH=mapping-upstream-ok
MAPPING_CLIENT_UPSTREAM_CA=/ca/upstream-ca.crt
MAPPING_ACK_GENERATION=g1 MAPPING_GENERATION=g1
IT_CONTROL_DIR=$WORK/control RESOURCE_LEDGER_DIR=$WORK/ledger
PEER_ID=$(printf '%064d' 1)
NETWORK_ID=$(printf '%064d' 2)
IMAGE_ID=sha256:$(printf '%064d' 3)
validation_docker() { :; }
resource_docker() {
    [[ $1 == inspect && $2 == -f && $4 == "$PEER_ID" ]] || return 99
    case "$3" in
        '{{.Id}}') printf '%s\n' "$PEER_ID" ;;
        *gitdaemon.run*) printf 'mtest\tmapping-probe\tprobe\n' ;;
        *) return 99 ;;
    esac
}
mapping_fixture_docker() {
    printf '%s\n' "$*" >> "$WORK/commands"
    if [[ $1 == inspect && $2 == -f && $4 == gm-mtest-probe ]]; then printf '%s\n' "$PEER_ID"; return 0; fi
    if [[ $1 == image && $2 == inspect ]]; then printf '%s\n' "$IMAGE_ID"; return 0; fi
    if [[ $1 == inspect && $2 == -f && $4 == "$PEER_ID" ]]; then
        printf '%s|true|%s|%s|%s|mtest|mapping-probe|probe\n' "$MP_NETWORK_NAME" "$IMAGE_ID" "$NETWORK_ID" "$MP_P"
        return 0
    fi
    case "$*" in
        *'curl '*'health.txt'*)
            case "$*" in
                *'--cacert /ca/proxy-ca.crt'*) printf 'unable to get local issuer certificate\n' >&2; return 60 ;;
                *'wrong.github.com'*) printf 'no alternative certificate subject name matches wrong.github.com\n' >&2; return 60 ;;
            esac
            printf '%s\n' "$MAPPING_UPSTREAM_HEALTH" ;;
        *) return 99 ;;
    esac
}
mapping_negative_wrong_ca() { printf 'wrong-ca\n' >> "$WORK/mutations"; return 80; }
mapping_probe_check_ipam() { return 0; }
mapping_probe_check_internal_peer() { return 0; }
mapping_probe_check_uid_ports() { return 0; }
mapping_probe_check_volume_owner() { return 0; }
mapping_probe_check_dns() { return 0; }
mapping_probe_check_proxy_tls() { return 0; }
IT_NETWORK_GUARD_READY=1
mkdir -p "$IT_CONTROL_DIR/generations/g1" "$RESOURCE_LEDGER_DIR"
printf 'network_id\t%s\n' "$NETWORK_ID" > "$IT_CONTROL_DIR/generations/g1/mapping-network.tsv"
printf 'run_id\tmtest\nscenario\tmapping-probe\nproduct_image\tprofile-product\ntools_image\tprofile-tools\nupstream_ip\t%s\n' "$MP_U" > "$IT_CONTROL_DIR/generations/g1/mapping-fixture.tsv"
printf '1\tregister\tcontainer\t%s\tmtest\tmapping-probe\tprobe\thash\tdigest\tpath\n' "$PEER_ID" > "$RESOURCE_LEDGER_DIR/ledger.tsv"
rc=0
mapping_probe_run profile profile-product profile-tools "$WORK/entry" || rc=$?
[[ $rc == 80 && ! -e $WORK/entry/probe-summary.tsv ]] || exit 1
[[ $(cat "$WORK/entry/upstream-tls.healthy.exit") == 0 ]] || exit 1
[[ $(cat "$WORK/entry/upstream-tls.healthy.log") == "$MAPPING_UPSTREAM_HEALTH" ]] || exit 1
[[ $(wc -l < "$WORK/commands") == 7 ]] || { cat "$WORK/commands" >&2; exit 1; }
[[ $(grep -Fc -- "--resolve github.com:443:$MP_U" "$WORK/commands") == 3 ]] || exit 1
[[ $(grep -Fc -- '--noproxy *' "$WORK/commands") == 4 ]] || exit 1
if grep -E -- '--proxy |--proxytunnel|--noproxy [^*]|--insecure' "$WORK/commands"; then exit 1; fi
[[ ! -e $WORK/mutations ]] || { cat "$WORK/mutations" >&2; exit 1; }
[[ $(find "$WORK/entry" -maxdepth 1 -type f -name 'upstream-tls.*' | wc -l) == 8 ]] || exit 1
[[ $(cat "$WORK/entry/upstream-tls.ca.exit") == 60 && $(cat "$WORK/entry/upstream-tls.san.exit") == 60 ]]
[[ $(cat "$WORK/entry/upstream-tls.restored.log") == "$MAPPING_UPSTREAM_HEALTH" ]]
printf 'probe entry verified upstream TLS negative tests and recovery; incomplete probe remains blocked PASS\n'
