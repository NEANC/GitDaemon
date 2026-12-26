#!/usr/bin/env bash

MAPPING_PROBE_KEYS='ipam internal_peer uid_ports volume_owner dns proxy_tls upstream_tls connect_dial git_resolve bridge_drop input_drop witness_negative offline'
MAPPING_PROBE_FAILURE=80
MAPPING_PROBE_REJECT=1

mapping_probe_key_valid() {
    case " $MAPPING_PROBE_KEYS " in
        *" ${1:-} "*) return 0 ;;
        *) return 1 ;;
    esac
}

mapping_probe_accept() {
    local file=${1:-} key value seen='' count=0
    [[ -f $file && ! -L $file && -r $file ]] || return "$MAPPING_PROBE_REJECT"
    while IFS=$'\t' read -r key value extra; do
        [[ -n $key && $value == PASS && -z $extra ]] || return "$MAPPING_PROBE_REJECT"
        mapping_probe_key_valid "$key" || return "$MAPPING_PROBE_REJECT"
        case " $seen " in *" $key "*) return "$MAPPING_PROBE_REJECT" ;; esac
        seen+=" $key"
        count=$((count + 1))
    done < "$file"
    [[ $count == 13 ]] || return "$MAPPING_PROBE_REJECT"
    for key in $MAPPING_PROBE_KEYS; do case " $seen " in *" $key "*) ;; *) return "$MAPPING_PROBE_REJECT" ;; esac; done
    return 0
}

mapping_probe_run() {
    local profile=${1:-} product_image=${2:-} tools_image=${3:-} evidence=${4:-}
    local key rc=0 summary
    [[ $# == 4 && -n $profile && -n $product_image && -n $tools_image && -n $evidence ]] || return 2
    [[ ${IT_NETWORK_GUARD_READY:-} == 1 && -n ${MAPPING_ACK_GENERATION:-} ]] || return 77
    [[ ! -e $evidence || ( -d $evidence && ! -L $evidence ) ]] || return "$MAPPING_PROBE_FAILURE"
    mkdir -p "$evidence" || return "$MAPPING_PROBE_FAILURE"
    summary=$evidence/probe-summary.tsv
    [[ ! -e $summary ]] || return "$MAPPING_PROBE_FAILURE"
    [[ ! -e $summary.tmp && ! -L $summary.tmp ]] || return "$MAPPING_PROBE_FAILURE"
    ( set -C; : > "$summary.tmp" ) || return "$MAPPING_PROBE_FAILURE"
    for key in $MAPPING_PROBE_KEYS; do
        "mapping_probe_check_$key" "$profile" "$product_image" "$tools_image" "$evidence" || rc=$?
        if (( rc != 0 )); then
            rm -f "$summary.tmp"
            (( rc == MAPPING_PROBE_FAILURE )) && return "$MAPPING_PROBE_FAILURE"
            return "$MAPPING_PROBE_REJECT"
        fi
        printf '%s\tPASS\n' "$key" >> "$summary.tmp" || { rm -f "$summary.tmp"; return "$MAPPING_PROBE_FAILURE"; }
    done
    mv "$summary.tmp" "$summary" || return "$MAPPING_PROBE_FAILURE"
    mapping_probe_accept "$summary"
}

# 按冻结 ID 在受验证的 Docker 端点核对网络身份与创建约束。
mapping_probe_check_ipam() {
    local id facts field
    local MAPPING_ASSERT_GENERATION=${MAPPING_GENERATION:-${MAPPING_ASSERT_GENERATION:-}}
    local -a fields
    [[ -n $MAPPING_ASSERT_GENERATION && ${MAPPING_ACK_GENERATION:-} == "$MAPPING_ASSERT_GENERATION" ]] || return "$MAPPING_PROBE_FAILURE"
    [[ -n ${MP_RUN_ID:-} && -n ${MP_NETWORK_NAME:-} && -n ${MP_CIDR:-} && -n ${MP_GATEWAY:-} && -n ${MP_BRIDGE:-} ]] || return "$MAPPING_PROBE_FAILURE"
    mapping_fixture_state_load || return "$MAPPING_PROBE_FAILURE"
    [[ -n ${MPF_RUN_ID:-} && $MPF_RUN_ID == "$MP_RUN_ID" && ${MPF_SCENARIO:-} == mapping-probe ]] || return "$MAPPING_PROBE_FAILURE"
    declare -F validation_docker >/dev/null || return "$MAPPING_PROBE_FAILURE"
    id=$(mapping_network_id_load) || return "$MAPPING_PROBE_FAILURE"
    [[ $id =~ ^[0-9a-f]{64}$ ]] || return "$MAPPING_PROBE_FAILURE"
    facts=$(mapping_fixture_docker network inspect -f '{{.Id}}|{{.Name}}|{{.Internal}}|{{.EnableIPv6}}|{{range .IPAM.Config}}{{.Subnet}}|{{.Gateway}}{{end}}|{{index .Options "com.docker.network.bridge.name"}}|{{index .Labels "gitdaemon.run"}}|{{index .Labels "gitdaemon.scenario"}}|{{index .Labels "gitdaemon.role"}}' "$id") || return "$MAPPING_PROBE_FAILURE"
    [[ -n $facts && $(awk -F '|' '{print NF}' <<< "$facts") == 10 ]] || return "$MAPPING_PROBE_FAILURE"
    IFS='|' read -r -a fields <<< "$facts"
    [[ ${#fields[@]} == 10 ]] || return "$MAPPING_PROBE_FAILURE"
    for field in "${fields[@]}"; do [[ -n $field ]] || return "$MAPPING_PROBE_FAILURE"; done
    [[ $facts == "$id|$MP_NETWORK_NAME|true|false|$MP_CIDR|$MP_GATEWAY|$MP_BRIDGE|$MP_RUN_ID|mapping-probe|network" ]] || return "$MAPPING_PROBE_REJECT"
}
mapping_probe_check_internal_peer() {
    local peer attachment response rc=0 evidence=${4:-} log exit_file
    [[ -n ${MP_U:-} && -n ${MP_P:-} && -n ${MP_NETWORK_NAME:-} ]] || return "$MAPPING_PROBE_FAILURE"
    peer=$(mapping_probe_container) || return "$MAPPING_PROBE_FAILURE"
    attachment=$(mapping_fixture_docker inspect -f '{{range $name,$net := .NetworkSettings.Networks}}{{$name}} {{$net.IPAddress}}{{end}}' "$peer") || return "$MAPPING_PROBE_FAILURE"
    [[ $attachment == "$MP_NETWORK_NAME $MP_P" ]] || return "$MAPPING_PROBE_FAILURE"
    [[ -d $evidence && ! -L $evidence ]] || return "$MAPPING_PROBE_FAILURE"
    log=$evidence/internal-peer.raw.log
    exit_file=$evidence/internal-peer.raw.exit
    [[ ! -e $log && ! -L $log && ! -e $exit_file && ! -L $exit_file ]] || return "$MAPPING_PROBE_FAILURE"
    ( set -C; mapping_fixture_docker exec "$peer" curl --silent --show-error --fail \
        --connect-timeout 2 --max-time 10 --noproxy '*' \
        --resolve "$MAPPING_UPSTREAM_HOST:443:$MP_U" --cacert "$MAPPING_CLIENT_UPSTREAM_CA" \
        "https://$MAPPING_UPSTREAM_HOST/health.txt" > "$log" 2>&1 ) || rc=$?
    ( set -C; printf '%s\n' "$rc" > "$exit_file" ) || return "$MAPPING_PROBE_FAILURE"
    (( rc == 0 )) || return "$MAPPING_PROBE_FAILURE"
    response=$(cat "$log") || return "$MAPPING_PROBE_FAILURE"
    [[ $response == "$MAPPING_UPSTREAM_HEALTH" ]] || return "$MAPPING_PROBE_FAILURE"
}
# 核对监听地址、inode 与进程 UID，保存可追溯的原始关联。
mapping_probe_check_uid_ports() {
    local evidence=${4:-} log exit_file upstream dns rc=0 script
    [[ -d $evidence && ! -L $evidence ]] || return "$MAPPING_PROBE_FAILURE"
    [[ -n ${MP_U:-} && -n ${MP_D:-} ]] || return "$MAPPING_PROBE_FAILURE"
    upstream=$(mapping_upstream_container) || return "$MAPPING_PROBE_FAILURE"
    dns=$(mapping_dns_container) || return "$MAPPING_PROBE_FAILURE"
    log=$evidence/uid-ports.raw.log
    exit_file=$evidence/uid-ports.raw.exit
    [[ ! -e $log && ! -L $log && ! -e $exit_file && ! -L $exit_file ]] || return "$MAPPING_PROBE_FAILURE"
    script=$(cat <<'UID_SOCKET'
command -v awk >/dev/null || awk() { busybox awk "$@"; }
protocol=$1 port=$2 expected=$3
case "$protocol" in tcp) table=/proc/net/tcp; state=0A ;; udp) table=/proc/net/udp; state=07 ;; *) exit 80 ;; esac
[ -r "$table" ] || exit 80
address=$(printf '%s\n' "$expected" | awk -F '[.]' '{printf "%02X%02X%02X%02X", $4, $3, $2, $1}') || exit 80
rows=$(awk -v port="$(printf '%04X' "$port")" -v state="$state" -v address="$address" 'NR > 1 && $2 ~ (":" port "$") && $4 == state && ($2 ~ "^00000000:" || $2 ~ "^" address ":") {print $10, $2, $4, $8}' "$table") || exit 80
[ -n "$rows" ] || exit 80
for path in /proc/[0-9]*; do
    [ -r "$path/status" ] || continue
    uid=$(awk '$1 == "Uid:" {print $2, $3, $4, $5}' "$path/status") || exit 80
    [ "$uid" = '10001 10001 10001 10001' ] || continue
    for fd in "$path"/fd/*; do
        socket=$(readlink "$fd" 2>/dev/null) || continue
        while read -r inode local_address socket_state socket_uid; do
            if [ "$socket" = "socket:[$inode]" ] && [ "$socket_uid" = 10001 ]; then
                printf '10001 %s %s inode=%s pid=%s uid=%s fd=%s address=%s state=%s\n' "$protocol" "$port" "$inode" "${path##*/}" "$(printf '%s' "$uid" | tr ' ' ',')" "${fd##*/}" "$local_address" "$socket_state"
                exit 0
            fi
        done <<EOF
$rows
EOF
    done
done
exit 80
UID_SOCKET
    ) || return "$MAPPING_PROBE_FAILURE"
    ( set -C
        mapping_fixture_docker exec "$upstream" sh -c "$script" sh tcp 443 "$MP_U" &&
            mapping_fixture_docker exec "$dns" sh -c "$script" sh udp 53 "$MP_D" &&
            mapping_fixture_docker exec "$dns" sh -c "$script" sh tcp 53 "$MP_D"
    ) > "$log" 2>&1 || rc=$?
    if (( rc == 0 )); then
        awk -v u="$MP_U" -v d="$MP_D" '
            BEGIN { split(u, a, "[.]"); split(d, b, "[.]"); ua=sprintf("%02X%02X%02X%02X", a[4],a[3],a[2],a[1]); da=sprintf("%02X%02X%02X%02X", b[4],b[3],b[2],b[1]) }
            { want=NR==1 ? ua ":01BB" : da ":0035"; state=NR==2 ? "07" : "0A";
              if (NF!=9 || $1!="10001" || $2!=(NR==2 ? "udp" : "tcp") || $3!=(NR==1 ? "443" : "53") ||
                  $4!~/^inode=[0-9]+$/ || $5!~/^pid=[0-9]+$/ || $6!="uid=10001,10001,10001,10001" ||
                  $7!~/^fd=[0-9]+$/ || ($8!="address=00000000:" (NR==1 ? "01BB" : "0035") && $8!="address=" want) || $9!="state=" state) exit 1 }
            END { if (NR!=3) exit 1 }
        ' "$log" || rc=$MAPPING_PROBE_FAILURE
    fi
    ( set -C; printf '%s\n' "$rc" > "$exit_file" ) || return "$MAPPING_PROBE_FAILURE"
    (( rc == 0 )) || return "$MAPPING_PROBE_FAILURE"
    return 0
}
# 核验本代 ACK、冻结夹具与登记卷后，独立保存探针的实际写入/FIFO 原始结果。
mapping_probe_check_volume_owner() {
    local generation=${MAPPING_GENERATION:-${MAPPING_ASSERT_GENERATION:-}} ledger volume entry seq scenario role hash digest run evidence=${4:-}
    [[ -n $generation && ${MAPPING_ACK_GENERATION:-} == "$generation" && -n ${MP_RUN_ID:-} ]] || return "$MAPPING_PROBE_FAILURE"
    local MAPPING_ASSERT_GENERATION=$generation
    mapping_fixture_state_load || return "$MAPPING_PROBE_FAILURE"
    [[ $MPF_RUN_ID == "$MP_RUN_ID" && $MPF_SCENARIO == mapping-probe && $MPF_PRODUCT_IMAGE == "$2" && $MPF_TOOLS_IMAGE == "$3" ]] || return "$MAPPING_PROBE_FAILURE"
    [[ -d $evidence && ! -L $evidence && ! -e $evidence/volume-owner.raw.log && ! -L $evidence/volume-owner.raw.log && ! -e $evidence/volume-owner.raw.log.tmp && ! -L $evidence/volume-owner.raw.log.tmp && ! -e $evidence/volume-owner.raw.log.exit && ! -L $evidence/volume-owner.raw.log.exit ]] || return "$MAPPING_PROBE_FAILURE"
    ledger=$(resource_ledger_dir) || return "$MAPPING_PROBE_FAILURE"
    volume=$(mapping_evidence_volume) || return "$MAPPING_PROBE_FAILURE"
    resource_ledger_load "$ledger" || return "$MAPPING_PROBE_FAILURE"
    entry=${RESOURCE_LEDGER_ACTIVE["volume|$volume"]:-}
    [[ -n $entry ]] || return "$MAPPING_PROBE_FAILURE"
    IFS='|' read -r seq scenario role hash digest run <<< "$entry"
    [[ $scenario == mapping-probe && $role == evidence && $run == "$MP_RUN_ID" && -n $digest ]] || return "$MAPPING_PROBE_FAILURE"
    RESOURCE_LEDGER_DIR=$ledger RESOURCE_RUN=$MP_RUN_ID resource_verify_object volume "$volume" mapping-probe evidence "$digest" || return "$MAPPING_PROBE_FAILURE"
    mapping_evidence_volume_verify "$3" mapping-probe "$evidence/volume-owner.raw.log" || return "$MAPPING_PROBE_FAILURE"
    grep -Fxq 'payload-append' "$evidence/volume-owner.raw.log" && \
        grep -Fxq 'owner=10001:10001' "$evidence/volume-owner.raw.log" && \
        grep -Fxq 'write=PASS' "$evidence/volume-owner.raw.log" && \
        grep -Fxq 'fifo=PASS' "$evidence/volume-owner.raw.log" && \
        [[ $(cat "$evidence/volume-owner.raw.log.exit") == 0 ]] || return "$MAPPING_PROBE_FAILURE"
}
# 仅对本轮冻结 P 容器查询 D；原始 stdout/stderr、退出码分别保存后才判定。
mapping_probe_check_dns() {
    local generation=${MAPPING_GENERATION:-${MAPPING_ASSERT_GENERATION:-}} evidence=${4:-} peer attachment network_id product_image_id spec name type raw err exit_file rc=0 id ledger entry seq scenario role hash digest run
    [[ ${IT_NETWORK_GUARD_READY:-} == 1 ]] || return "$MAPPING_PROBE_FAILURE"
    [[ -n $generation && ${MAPPING_ACK_GENERATION:-} == "$generation" && -n ${MP_RUN_ID:-} && -n ${MP_P:-} && -n ${MP_D:-} && -n ${MP_X:-} && -n ${MP_NETWORK_NAME:-} ]] || return "$MAPPING_PROBE_FAILURE"
    [[ -d $evidence && ! -L $evidence ]] || return "$MAPPING_PROBE_FAILURE"
    declare -F validation_docker >/dev/null || return "$MAPPING_PROBE_FAILURE"
    local MAPPING_ASSERT_GENERATION=$generation
    mapping_fixture_state_load || return "$MAPPING_PROBE_FAILURE"
    [[ $MPF_RUN_ID == "$MP_RUN_ID" && $MPF_SCENARIO == mapping-probe && $MPF_PRODUCT_IMAGE == "$2" && $MPF_TOOLS_IMAGE == "$3" ]] || return "$MAPPING_PROBE_FAILURE"
    peer=$(mapping_probe_container) || return "$MAPPING_PROBE_FAILURE"
    ledger=$(resource_ledger_dir) || return "$MAPPING_PROBE_FAILURE"
    resource_ledger_load "$ledger" || return "$MAPPING_PROBE_FAILURE"
    id=$(mapping_fixture_docker inspect -f '{{.Id}}' "$peer") || return "$MAPPING_PROBE_FAILURE"
    [[ $id =~ ^[0-9a-f]{64}$ ]] || return "$MAPPING_PROBE_FAILURE"
    entry=${RESOURCE_LEDGER_ACTIVE["container|$id"]:-}
    [[ -n $entry ]] || return "$MAPPING_PROBE_FAILURE"
    IFS='|' read -r seq scenario role hash digest run <<< "$entry"
    [[ $scenario == mapping-probe && $role == probe && $run == "$MP_RUN_ID" && -n $digest ]] || return "$MAPPING_PROBE_FAILURE"
    RESOURCE_LEDGER_DIR=$ledger RESOURCE_RUN=$MP_RUN_ID resource_verify_object container "$id" mapping-probe probe "$digest" || return "$MAPPING_PROBE_FAILURE"
    network_id=$(mapping_network_id_load) || return "$MAPPING_PROBE_FAILURE"
    [[ $network_id =~ ^[0-9a-f]{64}$ ]] || return "$MAPPING_PROBE_FAILURE"
    product_image_id=$(mapping_fixture_docker image inspect -f '{{.Id}}' "$2") || return "$MAPPING_PROBE_FAILURE"
    [[ $product_image_id =~ ^sha256:[0-9a-f]{64}$ ]] || return "$MAPPING_PROBE_FAILURE"
    attachment=$(mapping_fixture_docker inspect -f '{{.HostConfig.NetworkMode}}|{{.State.Running}}|{{.Image}}|{{(index .NetworkSettings.Networks "'"$MP_NETWORK_NAME"'").NetworkID}}|{{(index .NetworkSettings.Networks "'"$MP_NETWORK_NAME"'").IPAddress}}' "$peer") || return "$MAPPING_PROBE_FAILURE"
    [[ $attachment == "$MP_NETWORK_NAME|true|$product_image_id|$network_id|$MP_P" ]] || return "$MAPPING_PROBE_FAILURE"
    # 产品镜像不带 dig。仅共享已核验探针的网络，工具容器单独登记。
    local tool facts RESOURCE_LEDGER_DIR=$ledger RESOURCE_RUN=$MP_RUN_ID
    tool=$(mapping_fixture_run mapping-probe dns-client --name "gm-$MP_RUN_ID-dns-client" \
        --user 10001:10001 --read-only --cap-drop ALL --security-opt no-new-privileges \
        --network "container:$id" --entrypoint sleep "$3" 120) || return 80
    resource_verify_object container "$tool" mapping-probe dns-client '' || return 80
    facts=$(mapping_fixture_docker inspect -f '{{.HostConfig.NetworkMode}}|{{.State.Running}}|{{.Image}}' "$tool") || return 80
    [[ $facts == "container:$id|true|$MPF_TOOLS_IMAGE" ]] || return 80
    for spec in "$MAPPING_UPSTREAM_HOST A" "$MAPPING_UPSTREAM_HOST AAAA" "$MAPPING_PROXY_HOST A"; do
        read -r name type <<< "$spec"
        raw=$evidence/dns-$name-$type.stdout
        err=$evidence/dns-$name-$type.stderr
        exit_file=$evidence/dns-$name-$type.exit
        [[ ! -e $raw && ! -L $raw && ! -e $err && ! -L $err && ! -e $exit_file && ! -L $exit_file ]] || return "$MAPPING_PROBE_FAILURE"
        rc=0
        ( set -C; mapping_fixture_docker exec "$tool" dig +nocmd +noedns +noauthority +time=1 +tries=1 "@$MP_D" "$name" "$type" > "$raw" 2> "$err" ) || rc=$?
        ( set -C; printf '%s\n' "$rc" > "$exit_file" ) || return "$MAPPING_PROBE_FAILURE"
        (( rc == 0 )) || return "$MAPPING_PROBE_FAILURE"
        [[ -s $raw && ! -s $err ]] || return "$MAPPING_PROBE_FAILURE"
        # 不复用场景判定器按调用参数重写身份的弱解析：逐项核对响应中 QUESTION 与 SERVER。
        awk -v resolver="$MP_D" -v name="$name" -v type="$type" -v expected="$MP_X" '
            /^;; ->>HEADER<<-/ { if (++headers != 1 || $0 !~ /opcode: QUERY, status: [A-Z]+,/) bad=1; status=$0; sub(/^.*status: /,"",status); sub(/,.*/,"",status) }
            /^;; flags:/ { if (++flags != 1 || !match($0,/QUERY: 1, ANSWER: [0-9]+,/)) bad=1; authoritative=($0 ~ /^;; flags: ([^; ]+ )*aa([ ;]|$)/); count=substr($0,RSTART,RLENGTH); sub(/^.*ANSWER: /,"",count); sub(/,.*/,"",count) }
            /^;[^; ]/ { if (++questions != 1 || $1 != ";" name "." || $2 != "IN" || $3 != type || NF != 3) bad=1 }
            /^;; SERVER:/ { if (++servers != 1 || NF != 3 && !(NF == 4 && ($4 == "(UDP)" || $4 == "(TCP)"))) bad=1; if ($3 != resolver "#53(" resolver ")") mismatch=1 }
            /^[^;]/ && NF { if (NF != 5 || $1 != name "." || $3 != "IN" || $4 != type) bad=1; else { answers++; if ($5 != expected) mismatch=1 } }
            END {
                if (bad || headers != 1 || flags != 1 || questions != 1 || servers != 1 || count == "") exit 80
                if (mismatch) exit 1
                if (name == "gm-proxy") { if (status != "NOERROR" || count != 1 || answers != 1) exit 1 }
                else if (status != "NXDOMAIN" || !authoritative || count != 0 || answers != 0) exit 1
            }
        ' "$raw" || { rc=$?; (( rc == 1 )) && return "$MAPPING_PROBE_REJECT"; return "$MAPPING_PROBE_FAILURE"; }
    done
    resource_remove container "$tool" || return 80
}

# 按已核验完整 ID 读取代理接受端口计数，拒绝非整数证据。
mapping_probe_proxy_count_read() {
    local file raw
    file=$(mapping_proxy_count_path "$MPF_SCENARIO" "$MAPPING_PROXY_ACCEPT_PORT") || return 1
    raw=$(mapping_fixture_docker exec "$1" cat "$file") || return 1
    [[ $raw =~ ^(0|[1-9][0-9]*)$ ]] || return 1
    printf '%s\n' "$raw"
}

# 通过已核身份的代理容器读取同轮原始 CONNECT 日志。
mapping_proxy_log_read_remote() {
    local log
    log=$(mapping_proxy_log_path "$MPF_SCENARIO") || return 1
    mapping_fixture_docker exec "$1" cat "$log"
}

# 对登记 P 与 X:8443 逐次取真实 curl 与 CONNECT 计数；坏代理 CA/SAN 必须在 CONNECT 前失败。
mapping_probe_check_proxy_tls() {
    local generation=${MAPPING_GENERATION:-${MAPPING_ASSERT_GENERATION:-}} evidence=${4:-} peer ledger entry seq scenario role hash digest run id network_id image_id attachment
    local label host ca before after rc stdout stderr exit_file proxy proxy_id proxy_entry proxy_image_id proxy_facts connect_before connect_after connect_raw
    [[ ${IT_NETWORK_GUARD_READY:-} == 1 && -n $generation && ${MAPPING_ACK_GENERATION:-} == "$generation" ]] || return "$MAPPING_PROBE_FAILURE"
    [[ -n ${MP_RUN_ID:-} && -n ${MP_P:-} && -n ${MP_X:-} && -n ${MP_NETWORK_NAME:-} && -d $evidence && ! -L $evidence ]] || return "$MAPPING_PROBE_FAILURE"
    declare -F validation_docker >/dev/null || return "$MAPPING_PROBE_FAILURE"
    local MAPPING_ASSERT_GENERATION=$generation
    mapping_fixture_state_load || return "$MAPPING_PROBE_FAILURE"
    [[ $MPF_RUN_ID == "$MP_RUN_ID" && $MPF_SCENARIO == mapping-probe && $MPF_PRODUCT_IMAGE == "$2" && $MPF_TOOLS_IMAGE == "$3" ]] || return "$MAPPING_PROBE_FAILURE"
    peer=$(mapping_probe_container) || return "$MAPPING_PROBE_FAILURE"
    ledger=$(resource_ledger_dir) || return "$MAPPING_PROBE_FAILURE"
    resource_ledger_load "$ledger" || return "$MAPPING_PROBE_FAILURE"
    id=$(mapping_fixture_docker inspect -f '{{.Id}}' "$peer") || return "$MAPPING_PROBE_FAILURE"
    [[ $id =~ ^[0-9a-f]{64}$ ]] || return "$MAPPING_PROBE_FAILURE"
    entry=${RESOURCE_LEDGER_ACTIVE["container|$id"]:-}
    [[ -n $entry ]] || return "$MAPPING_PROBE_FAILURE"
    IFS='|' read -r seq scenario role hash digest run <<< "$entry"
    [[ $scenario == mapping-probe && $role == probe && $run == "$MP_RUN_ID" && -n $digest ]] || return "$MAPPING_PROBE_FAILURE"
    RESOURCE_LEDGER_DIR=$ledger RESOURCE_RUN=$MP_RUN_ID resource_verify_object container "$id" mapping-probe probe "$digest" || return "$MAPPING_PROBE_FAILURE"
    network_id=$(mapping_network_id_load) || return "$MAPPING_PROBE_FAILURE"
    [[ $network_id =~ ^[0-9a-f]{64}$ ]] || return "$MAPPING_PROBE_FAILURE"
    image_id=$(mapping_fixture_docker image inspect -f '{{.Id}}' "$2") || return "$MAPPING_PROBE_FAILURE"
    [[ $image_id =~ ^sha256:[0-9a-f]{64}$ ]] || return "$MAPPING_PROBE_FAILURE"
    attachment=$(mapping_fixture_docker inspect -f '{{.HostConfig.NetworkMode}}|{{.State.Running}}|{{.Image}}|{{(index .NetworkSettings.Networks "'"$MP_NETWORK_NAME"'").NetworkID}}|{{(index .NetworkSettings.Networks "'"$MP_NETWORK_NAME"'").IPAddress}}' "$peer") || return "$MAPPING_PROBE_FAILURE"
    [[ $attachment == "$MP_NETWORK_NAME|true|$image_id|$network_id|$MP_P" ]] || return "$MAPPING_PROBE_FAILURE"
    # 在读取 X 上计数或 CONNECT 日志之前，按同轮账本、镜像与冻结网络核验代理身份。
    [[ ${MPF_UPSTREAM_IP:-} == "${MP_U:-}" && -n ${MP_U:-} ]] || return "$MAPPING_PROBE_FAILURE"
    proxy=$(mapping_proxy_container) || return "$MAPPING_PROBE_FAILURE"
    proxy_id=$(mapping_fixture_docker inspect -f '{{.Id}}' "$proxy") || return "$MAPPING_PROBE_FAILURE"
    [[ $proxy_id =~ ^[0-9a-f]{64}$ ]] || return "$MAPPING_PROBE_FAILURE"
    proxy_entry=${RESOURCE_LEDGER_ACTIVE["container|$proxy_id"]:-}
    [[ -n $proxy_entry ]] || return "$MAPPING_PROBE_FAILURE"
    IFS='|' read -r seq scenario role hash digest run <<< "$proxy_entry"
    [[ $scenario == mapping-probe && $role == proxy && $run == "$MP_RUN_ID" && -n $digest ]] || return "$MAPPING_PROBE_FAILURE"
    RESOURCE_LEDGER_DIR=$ledger RESOURCE_RUN=$MP_RUN_ID resource_verify_object container "$proxy_id" mapping-probe proxy "$digest" || return "$MAPPING_PROBE_FAILURE"
    proxy_image_id=$(mapping_fixture_docker image inspect -f '{{.Id}}' "$3") || return "$MAPPING_PROBE_FAILURE"
    [[ $proxy_image_id =~ ^sha256:[0-9a-f]{64}$ ]] || return "$MAPPING_PROBE_FAILURE"
    proxy_facts=$(mapping_fixture_docker inspect -f '{{.HostConfig.NetworkMode}}|{{.State.Running}}|{{.Image}}|{{(index .NetworkSettings.Networks "'"$MP_NETWORK_NAME"'").NetworkID}}|{{(index .NetworkSettings.Networks "'"$MP_NETWORK_NAME"'").IPAddress}}|{{index .Config.Labels "gitdaemon.run"}}|{{index .Config.Labels "gitdaemon.scenario"}}|{{index .Config.Labels "gitdaemon.role"}}' "$proxy") || return "$MAPPING_PROBE_FAILURE"
    [[ $proxy_facts == "$MP_NETWORK_NAME|true|$proxy_image_id|$network_id|$MP_X|$MP_RUN_ID|mapping-probe|proxy" ]] || return "$MAPPING_PROBE_FAILURE"
    for label in good ca san; do
        host=$MAPPING_PROXY_HOST ca=$MAPPING_CLIENT_PROXY_CA
        [[ $label != ca ]] || ca=$MAPPING_CLIENT_UPSTREAM_CA
        [[ $label != san ]] || host=wrong.$MAPPING_PROXY_HOST
        stdout=$evidence/proxy-tls-$label.stdout
        stderr=$evidence/proxy-tls-$label.stderr
        exit_file=$evidence/proxy-tls-$label.exit
        [[ ! -e $stdout && ! -L $stdout && ! -e $stderr && ! -L $stderr && ! -e $exit_file && ! -L $exit_file && ! -e $evidence/proxy-tls-$label.before && ! -L $evidence/proxy-tls-$label.before && ! -e $evidence/proxy-tls-$label.after && ! -L $evidence/proxy-tls-$label.after && ! -e $evidence/proxy-tls-$label.connect.raw.log && ! -L $evidence/proxy-tls-$label.connect.raw.log && ! -e $evidence/proxy-tls-$label.connect.binding.tsv && ! -L $evidence/proxy-tls-$label.connect.binding.tsv ]] || return "$MAPPING_PROBE_FAILURE"
        connect_before=$(mapping_proxy_log_read_remote "$proxy_id") || return "$MAPPING_PROBE_FAILURE"
        before=$(mapping_probe_proxy_count_read "$proxy_id") || return "$MAPPING_PROBE_FAILURE"
        [[ $before =~ ^(0|[1-9][0-9]*)$ ]] || return "$MAPPING_PROBE_FAILURE"
        ( set -C; printf '%s\n' "$before" > "$evidence/proxy-tls-$label.before" ) || return "$MAPPING_PROBE_FAILURE"
        rc=0
        ( set -C; mapping_fixture_docker exec "$peer" curl --silent --show-error --fail \
            --connect-timeout 2 --max-time 10 --noproxy '' --proxytunnel \
            --resolve "$host:$MAPPING_PROXY_ACCEPT_PORT:$MP_X" \
            --proxy "https://$host:$MAPPING_PROXY_ACCEPT_PORT" --proxy-cacert "$ca" \
            --cacert "$MAPPING_CLIENT_UPSTREAM_CA" \
            "https://$MAPPING_UPSTREAM_HOST/health.txt" > "$stdout" 2> "$stderr" ) || rc=$?
        ( set -C; printf '%s\n' "$rc" > "$exit_file" ) || return "$MAPPING_PROBE_FAILURE"
        after=$(mapping_probe_proxy_count_read "$proxy_id") || return "$MAPPING_PROBE_FAILURE"
        [[ $after =~ ^(0|[1-9][0-9]*)$ ]] || return "$MAPPING_PROBE_FAILURE"
        ( set -C; printf '%s\n' "$after" > "$evidence/proxy-tls-$label.after" ) || return "$MAPPING_PROBE_FAILURE"
        connect_after=$(mapping_proxy_log_read_remote "$proxy_id") || return "$MAPPING_PROBE_FAILURE"
        if [[ -n $connect_before ]]; then
            [[ $connect_after == "$connect_before" || $connect_after == "$connect_before"$'\n'* ]] || return "$MAPPING_PROBE_FAILURE"
            connect_raw=${connect_after#"$connect_before"}
            connect_raw=${connect_raw#$'\n'}
        else
            connect_raw=$connect_after
        fi
        ( set -C; printf '%s\n' "$connect_raw" > "$evidence/proxy-tls-$label.connect.raw.log" ) || return "$MAPPING_PROBE_FAILURE"
        if [[ $label == good ]]; then
            (( rc == 0 && after == before + 1 )) && [[ $(cat "$stdout") == "$MAPPING_UPSTREAM_HEALTH" ]] || return "$MAPPING_PROBE_FAILURE"
            [[ $connect_raw == "$(printf 'authority=%s\tmode=accept\tdial_target=%s:%s' "$MAPPING_PROXY_AUTHORITY" "$MPF_UPSTREAM_IP" "$MAPPING_UPSTREAM_PORT")" ]] || return "$MAPPING_PROBE_FAILURE"
            ( set -C; printf 'request\thttps://%s/health.txt\nauthority\t%s\tcount_before\t%s\tcount_after\t%s\tattribution\twindow-only\n' "$MAPPING_UPSTREAM_HOST" "$MAPPING_PROXY_AUTHORITY" "$before" "$after" > "$evidence/proxy-tls-$label.connect.binding.tsv" ) || return "$MAPPING_PROBE_FAILURE"
        else
            (( rc == 60 && after == before )) && [[ -z $connect_raw ]] && grep -Eiq 'SSL certificate problem|certificate verify failed|SSL certificate OpenSSL verify result: unable to get local issuer certificate|no alternative certificate subject name|subject alternative|subjectAltName' "$stderr" || return "$MAPPING_PROBE_REJECT"
        fi
    done
    return 0
}
mapping_probe_upstream_tls_request() {
    local peer=$1 evidence=$2 phase host ca log status rc
    # 逐请求更换信任根或校验名，固定连接同一 U，不改共享证书或客户端卷。
    for phase in healthy ca san restored; do
        # s_server 每次只接受一个连接，给它留出重新监听的时间。
        sleep 0.15
        host=$MAPPING_UPSTREAM_HOST ca=$MAPPING_CLIENT_UPSTREAM_CA
        case $phase in
            ca) ca=$MAPPING_CLIENT_PROXY_CA ;;
            san) host=wrong.$host ;;
        esac
        log=$evidence/upstream-tls.$phase.log
        status=$evidence/upstream-tls.$phase.exit
        [[ ! -e $log && ! -L $log && ! -e $status && ! -L $status ]] || return 80
        rc=0
        ( set -C; mapping_fixture_docker exec "$peer" curl --silent --show-error --fail \
            --connect-timeout 2 --max-time 10 --noproxy '*' \
            --resolve "$host:443:$MP_U" --cacert "$ca" \
            "https://$host/health.txt" > "$log" 2>&1 ) || rc=$?
        ( set -C; printf '%s\n' "$rc" > "$status" ) || return 80
        [[ -s $log ]] || return 80
        case $phase in
            healthy|restored) [[ $rc == 0 && $(cat "$log") == "$MAPPING_UPSTREAM_HEALTH" ]] || return 80 ;;
            ca) [[ $rc == 60 ]] && grep -Eiq 'unable to get local issuer certificate|SSL certificate problem: .*issuer|unable to verify the first certificate|self.signed certificate' "$log" || return 1 ;;
            san) [[ $rc == 60 ]] && grep -Fiq "$host" "$log" && grep -Eiq 'subject name|subject alternative|subjectAltName|hostname mismatch' "$log" || return 1 ;;
        esac
    done
}
mapping_probe_check_upstream_tls() {
    local evidence=${4:-} peer id ledger entry seq scenario role hash digest run network_id image_id attachment
    [[ -d $evidence && ! -L $evidence && -n ${MP_P:-} && -n ${MP_U:-} && -n ${MAPPING_UPSTREAM_HOST:-} && -n ${MAPPING_CLIENT_UPSTREAM_CA:-} ]] || return "$MAPPING_PROBE_FAILURE"
    [[ ${IT_NETWORK_GUARD_READY:-} == 1 && -n ${MAPPING_ACK_GENERATION:-} && ${MAPPING_ACK_GENERATION:-} == "${MAPPING_GENERATION:-${MAPPING_ASSERT_GENERATION:-}}" ]] || return "$MAPPING_PROBE_FAILURE"
    local MAPPING_ASSERT_GENERATION=${MAPPING_GENERATION:-${MAPPING_ASSERT_GENERATION:-}}
    mapping_fixture_state_load || return "$MAPPING_PROBE_FAILURE"
    [[ ${MPF_RUN_ID:-} == "${MP_RUN_ID:-}" && $MPF_SCENARIO == mapping-probe && $MPF_PRODUCT_IMAGE == "$2" && $MPF_TOOLS_IMAGE == "$3" ]] || return "$MAPPING_PROBE_FAILURE"
    peer=$(mapping_probe_container) || return "$MAPPING_PROBE_FAILURE"
    ledger=$(resource_ledger_dir) || return "$MAPPING_PROBE_FAILURE"
    resource_ledger_load "$ledger" || return "$MAPPING_PROBE_FAILURE"
    id=$(mapping_fixture_docker inspect -f '{{.Id}}' "$peer") || return "$MAPPING_PROBE_FAILURE"
    [[ $id =~ ^[0-9a-f]{64}$ ]] || return "$MAPPING_PROBE_FAILURE"
    entry=${RESOURCE_LEDGER_ACTIVE["container|$id"]:-}
    [[ -n $entry ]] || return "$MAPPING_PROBE_FAILURE"
    IFS='|' read -r seq scenario role hash digest run <<< "$entry"
    [[ $scenario == mapping-probe && $role == probe && $run == "$MP_RUN_ID" && -n $digest ]] || return "$MAPPING_PROBE_FAILURE"
    RESOURCE_LEDGER_DIR=$ledger RESOURCE_RUN=$MP_RUN_ID resource_verify_object container "$id" mapping-probe probe "$digest" || return "$MAPPING_PROBE_FAILURE"
    network_id=$(mapping_network_id_load) || return "$MAPPING_PROBE_FAILURE"
    [[ $network_id =~ ^[0-9a-f]{64}$ ]] || return "$MAPPING_PROBE_FAILURE"
    image_id=$(mapping_fixture_docker image inspect -f '{{.Id}}' "$2") || return "$MAPPING_PROBE_FAILURE"
    [[ $image_id =~ ^sha256:[0-9a-f]{64}$ ]] || return "$MAPPING_PROBE_FAILURE"
    attachment=$(mapping_fixture_docker inspect -f '{{.HostConfig.NetworkMode}}|{{.State.Running}}|{{.Image}}|{{(index .NetworkSettings.Networks "'"$MP_NETWORK_NAME"'").NetworkID}}|{{(index .NetworkSettings.Networks "'"$MP_NETWORK_NAME"'").IPAddress}}|{{index .Config.Labels "gitdaemon.run"}}|{{index .Config.Labels "gitdaemon.scenario"}}|{{index .Config.Labels "gitdaemon.role"}}' "$id") || return "$MAPPING_PROBE_FAILURE"
    [[ $attachment == "$MP_NETWORK_NAME|true|$image_id|$network_id|$MP_P|$MP_RUN_ID|mapping-probe|probe" ]] || return "$MAPPING_PROBE_FAILURE"
    mapping_probe_upstream_tls_request "$id" "$evidence"
}

# 所有网络操作均绑定已登记的完整容器 ID 和本代的镜像、网络及地址。
mapping_probe_endpoints() {
    local generation=${MAPPING_GENERATION:-${MAPPING_ASSERT_GENERATION:-}} ledger net role id address image facts
    [[ ${IT_NETWORK_GUARD_READY:-} == 1 && -n $generation && ${MAPPING_ACK_GENERATION:-} == "$generation" ]] || return 80
    [[ -n ${MP_X:-} && -n ${MP_P:-} && -n ${MP_U:-} && -n ${MP_RUN_ID:-} ]] || return 80
    local MAPPING_ASSERT_GENERATION=$generation
    mapping_fixture_state_load || return 80
    [[ $MPF_SCENARIO == mapping-probe && $MPF_RUN_ID == "$MP_RUN_ID" && $MPF_PRODUCT_IMAGE == "$2" &&
       $MPF_TOOLS_IMAGE == "$3" && $MPF_UPSTREAM_IP == "$MP_U" ]] || return 80
    net=$(mapping_network_id_load) || return 80
    [[ $net =~ ^[0-9a-f]{64}$ ]] || return 80
    ledger=$(resource_ledger_dir) || return 80
    local RESOURCE_LEDGER_DIR=$ledger RESOURCE_RUN=$MP_RUN_ID
    resource_crosscheck "$ledger" || return 80
    for role in probe proxy upstream; do
        case $role in
            probe) address=$MP_P image=$2 ;;
            proxy) address=$MP_X image=$3 ;;
            upstream) address=$MP_U image=$3 ;;
        esac
        id=$(mapping_fixture_docker inspect -f '{{.Id}}' "gm-$MP_RUN_ID-$role") || return 80
        [[ $id =~ ^[0-9a-f]{64}$ ]] || return 80
        resource_verify_object container "$id" mapping-probe "$role" '' || return 80
        image=$(mapping_fixture_docker image inspect -f '{{.Id}}' "$image") || return 80
        [[ $image =~ ^sha256:[0-9a-f]{64}$ ]] || return 80
        facts=$(mapping_fixture_docker inspect -f '{{.State.Running}}|{{.Image}}|{{range $k,$v := .NetworkSettings.Networks}}{{$k}}|{{$v.NetworkID}}|{{$v.IPAddress}}{{end}}' "$id") || return 80
        [[ $facts == "true|$image|$MP_NETWORK_NAME|$net|$address" ]] || return 80
        case $role in probe) MP_PROBE_PEER=$id ;; proxy) MP_PROBE_PROXY=$id ;; upstream) MP_PROBE_UPSTREAM=$id ;; esac
    done
}

mapping_probe_snapshot() {
    local dst=$1 port path count
    for port in 8443 8444; do
        path=$(mapping_proxy_count_path mapping-probe "$port") || return 80
        count=$(mapping_fixture_docker exec "$MP_PROBE_PROXY" cat "$path") || return 80
        [[ $count =~ ^(0|[1-9][0-9]{0,8})$ ]] || return 80
        printf '%s\n' "$count" > "$dst.$port" || return 80
    done
    mapping_proxy_log_read_remote "$MP_PROBE_PROXY" > "$dst.connect" || return 80
    mapping_fixture_docker exec "$MP_PROBE_UPSTREAM" cat "$MAPPING_UPSTREAM_REQUESTS" > "$dst.upstream" || return 80
    [[ -s $dst.upstream ]] && ! grep -avx 'connection' "$dst.upstream" >/dev/null || return 80
}

# 单次窗口内每条新增 CONNECT 必须对应预期端口和拨号目的。
mapping_probe_window() {
    local mode=$1 dir=$2 rc=0 accept reject upstream dial=- n=0
    shift 2
    mkdir "$dir" || return 80
    mapping_probe_snapshot "$dir/before" || return 80
    mapping_fixture_docker exec "$MP_PROBE_PEER" "$@" > "$dir/refs" 2> "$dir/stderr" || rc=$?
    printf '%s\n' "$rc" > "$dir/exit" || return 80
    mapping_probe_snapshot "$dir/after" || return 80
    accept=$(( $(<"$dir/after.8443") - $(<"$dir/before.8443") ))
    reject=$(( $(<"$dir/after.8444") - $(<"$dir/before.8444") ))
    upstream=$(( $(wc -l < "$dir/after.upstream") - $(wc -l < "$dir/before.upstream") ))
    case $mode in
        reject)
            [[ ( $rc == 7 || $rc == 56 ) && $reject == 1 && $accept == 0 && $upstream == 0 ]] || return 1
            grep -Eq 'CONNECT tunnel failed, response 403|Received HTTP code 403 from proxy after CONNECT' "$dir/stderr" || return 1
            n=1 ;;
        accept)
            (( rc == 0 && accept > 0 && reject == 0 && upstream == accept )) || return 1
            dial=$MP_U:443 n=$accept ;;
        direct)
            (( rc == 0 && accept == 0 && reject == 0 && upstream > 0 )) || return 1 ;;
        *) return 80 ;;
    esac
    cat "$dir/before.connect" > "$dir/expected.connect" || return 80
    while (( n > 0 )); do
        printf 'authority=%s\tmode=%s\tdial_target=%s\n' "$MAPPING_PROXY_AUTHORITY" "$mode" "$dial" >> "$dir/expected.connect" || return 80
        n=$((n-1))
    done
    cmp -s "$dir/expected.connect" "$dir/after.connect" || return 1
}

mapping_probe_git() {
    local mode=$1 dir=$2 expected=$3
    local -a args=(-c http.sslCAInfo="$MAPPING_CLIENT_UPSTREAM_CA")
    if [[ $mode == direct ]]; then
        args+=(-c http.proxy= -c "http.curloptResolve=$MAPPING_UPSTREAM_HOST:443:$MP_U")
    else
        args+=(-c "http.proxy=https://$MAPPING_PROXY_HOST:8443" -c "http.proxySSLCAInfo=$MAPPING_CLIENT_PROXY_CA"
            -c "http.curloptResolve=$MAPPING_PROXY_HOST:8443:$MP_X")
    fi
    mapping_probe_window "$mode" "$dir" env GIT_SMART_HTTP=0 GIT_TERMINAL_PROMPT=0 NO_PROXY= no_proxy= \
        timeout 20 git "${args[@]}" ls-remote --exit-code --refs "https://$MAPPING_UPSTREAM_HOST/$MAPPING_UPSTREAM_PATH" "$MAPPING_UPSTREAM_REF" || return $?
    printf '%s\t%s\n' "$expected" "$MAPPING_UPSTREAM_REF" | cmp -s - "$dir/refs" || return 1
}

mapping_probe_check_connect_dial() {
    local dir=$4/connect-dial oid round
    mapping_probe_endpoints "$@" || return 80
    mkdir "$dir" || return 80
    mapping_upstream_git_run "$2" init || return 80
    for round in 1 2; do
        oid=$(mapping_upstream_git_run "$2" commit "$MP_RUN_ID proxy $round") || return 80
        [[ $oid =~ ^[0-9a-f]{40}$ ]] || return 80
        printf '%s\n' "$oid" > "$dir/oid.$round" || return 80
        mapping_probe_git accept "$dir/git.$round" "$oid" || return $?
        mapping_probe_window reject "$dir/reject.$round" curl --silent --show-error --max-time 8 --noproxy '' \
            --resolve "$MAPPING_PROXY_HOST:8444:$MP_X" --proxy "https://$MAPPING_PROXY_HOST:8444" \
            --proxy-cacert "$MAPPING_CLIENT_PROXY_CA" --cacert "$MAPPING_CLIENT_UPSTREAM_CA" \
            "https://$MAPPING_UPSTREAM_HOST/health.txt" || return $?
    done
}

mapping_probe_check_git_resolve() {
    local oid
    mapping_probe_endpoints "$@" || return 80
    oid=$(mapping_upstream_git_run "$2" commit "$MP_RUN_ID resolve") || return 80
    [[ $oid =~ ^[0-9a-f]{40}$ ]] || return 80
    mapping_probe_git direct "$4/git-resolve" "$oid"
}
# 在产品镜像的 P 占位容器上走同一套校准、暂停、恢复及五目标 DROP 取证。
mapping_probe_check_bridge_drop() {
    local MAPPING_ASSERT_GENERATION=$MAPPING_GENERATION MP_ISOLATION_ROLE=probe
    local MAPPING_ASSERT_CALIBRATED_GENERATION='' IT_EVIDENCE_DIR=$4
    mapping_probe_endpoints "$@" || return 80
    mapping_calibrate_witness "$1" || return 80
    MAPPING_ASSERT_CALIBRATED_GENERATION=$MAPPING_GENERATION
    mapping_isolation_check "$MP_PROBE_PEER" "$MAPPING_GENERATION" "$1"
}

# 核对 host-input 的独立计数窗口，不与发布端口合并计数。
mapping_probe_check_input_drop() {
    local sub=$4/isolation/host-input before after
    before=$(mapping_count "$sub/before.rules" "$1" host-input) || return 80
    after=$(mapping_count "$sub/after.rules" "$1" host-input) || return 80
    (( after > before )) || return 1
}

# 各接收端都须观察到停止和恢复，并且实际探测窗口内接收计数不变。
mapping_probe_check_witness_negative() {
    local key sub before after
    for key in $MAPPING_WITNESS_KEYS; do
        sub=$4/isolation/$key
        [[ $(cat "$sub/listener.stopped.state") == T && $(cat "$sub/listener.restored.state") =~ ^[RSDI]$ ]] || return 1
        [[ $(cat "$sub/negative.exit") == 0 && $(cat "$sub/negative/raw.exit") != 0 && -s $sub/negative/raw.log ]] || return 1
        before=$(mapping_witness "$sub/before.witness") || return 80
        after=$(mapping_witness "$sub/after.witness") || return 80
        [[ $before == "$after" ]] || return 1
    done
}

# 复验离线清单及容器实际路由，禁止默认路由。
mapping_probe_check_offline() {
    validation_environment_verify "$GUARD_RUNNER_MANIFEST" "$GUARD_RUNNER_ATTESTATION" || return 80
    mapping_fixture_docker exec "$MP_PROBE_PEER" busybox ip -4 route show > "$4/offline.routes" || return 80
    [[ -s $4/offline.routes ]] && ! grep -q '^default' "$4/offline.routes" || return 1
    grep -Fq "$MP_CIDR " "$4/offline.routes" || return 1
    grep -Fq "172.30.244.53 via $MP_GATEWAY " "$4/offline.routes" || return 1
    grep -Fq "172.30.243.1 via $MP_GATEWAY " "$4/offline.routes" || return 1
    return 0
}
