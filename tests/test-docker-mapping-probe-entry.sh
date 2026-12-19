#!/usr/bin/env bash
set -Eeuo pipefail
HERE=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# 固定预置镜像身份，创建时冻结实际 ref 与 ID，不在 inspect 时由期望 ref 推导。
probe_contract_image_id() {
    case "$1" in
        product) printf 'sha256:%064d\n' 1 ;;
        tools) printf 'sha256:%064d\n' 2 ;;
        *) return 98 ;;
    esac
}

# 模拟 Docker 外部事实，所有对象只存于本例临时目录，不运行容器命令。
probe_contract_docker() {
    local kind='' action=${1:-} arg id name role='' scenario='' run='' format='' network='' network_id='' file object_kind='' filter='' named=0
    local subnet='' gateway='' bridge='' internal=false ipv6=false image='' image_id='' ip='' mount=''
    printf '%s\n' "$*" >> "$CASE_DIR/docker.log"
    case "$action" in
        volume|network) kind=$action; shift; action=${1:-} ;;
        image)
            [[ ${2:-} == inspect && ${3:-} == -f && ${4:-} == '{{.Id}}' && $# == 5 ]] || return 98
            probe_contract_image_id "$5"
            return 0 ;;
    esac
    shift || return 98
    case "$action" in
        ps|ls)
            [[ $action == ps && -z $kind || $action == ls && -n $kind ]] || return 98
            [[ ${1:-} == -aq || ${1:-} == -q ]] || return 98
            shift
            if [[ $# == 3 && $3 == --no-trunc && $kind != volume ]]; then
                set -- "$1" "$2"
            fi
            [[ $# == 2 && $1 == --filter && $2 == label=gitdaemon.run=* && -n ${2#label=gitdaemon.run=} ]] || return 98
            filter=${2#label=gitdaemon.run=}
            for file in "$CASE_DIR/objects"/*; do
                [[ -f $file ]] || continue
                [[ $(cut -f1 "$file") == "$filter" ]] || continue
                object_kind=$(cut -f6 "$file")
                [[ $object_kind == "${kind:-container}" ]] || continue
                printf '%s\n' "${file##*/}"
            done
            ;;
        create)
            [[ ${CONTRACT_MODE:-} != prepare-fail ]] || return 42
            [[ -n $kind ]] || kind=container
            name=${*: -1}
            while (( $# )); do
                arg=$1; shift
                case "$arg" in
                    --label)
                        case "$1" in
                            gitdaemon.run=*) run=${1#*=} ;;
                            gitdaemon.scenario=*) scenario=${1#*=} ;;
                            gitdaemon.role=*) role=${1#*=} ;;
                        esac
                        shift ;;
                    --network) network=$1; shift ;;
                    --ipv6=false) ipv6=false ;;
                    --ipv6=true) ipv6=true ;;
                    --internal) internal=true ;;
                    --subnet) subnet=$1; shift ;;
                    --gateway) gateway=$1; shift ;;
                    -o) bridge=${1#com.docker.network.bridge.name=}; shift ;;
                    --name) name=$1; named=1; shift ;;
                    --ip) ip=$1; shift ;;
                    -v) mount=$1; shift ;;
                    product|tools) image=$arg ;;
                esac
            done
            [[ $kind != container || $named == 1 ]] || name="gm-$run-$role"
            if [[ $kind == container ]]; then
                image_id=$(probe_contract_image_id "$image") || return 98
            fi
            id=$name
            [[ $kind == volume ]] || id=$(printf '%s' "$kind:$name" | sha256sum | cut -d' ' -f1)
            printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$run" "$scenario" "$role" "$network" "$name" "$kind" "$subnet" "$gateway" "$bridge" "$internal" "$ipv6" "$image" "$ip" "$mount" "$image_id" > "$CASE_DIR/objects/$id"
            printf '%s\n' "$id"
            ;;
        inspect)
            if [[ ${1:-} == -f ]]; then format=$2; shift 2; fi
            id=$1
            if [[ ! -f $CASE_DIR/objects/$id ]]; then
                for file in "$CASE_DIR/objects"/*; do
                    [[ -f $file && $(cut -f5 "$file") == "$id" ]] || continue
                    id=${file##*/}
                    break
                done
            fi
            [[ -f $CASE_DIR/objects/$id ]] || return 1
            case "$format" in
                '{{.Id}}|{{.Name}}|{{.Internal}}|{{.EnableIPv6}}|{{range .IPAM.Config}}{{.Subnet}}|{{.Gateway}}{{end}}|{{index .Options "com.docker.network.bridge.name"}}|{{index .Labels "gitdaemon.run"}}|{{index .Labels "gitdaemon.scenario"}}|{{index .Labels "gitdaemon.role"}}')
                    [[ $kind == network && $(cut -f6 "$CASE_DIR/objects/$id") == network ]] || return 98
                    printf '%s|%s|%s|%s|%s|%s|%s|%s|%s|%s\n' \
                        "$id" "$(cut -f5 "$CASE_DIR/objects/$id")" \
                        "$(cut -f10 "$CASE_DIR/objects/$id")" "$(cut -f11 "$CASE_DIR/objects/$id")" \
                        "$(cut -f7 "$CASE_DIR/objects/$id")" "$(cut -f8 "$CASE_DIR/objects/$id")" \
                        "$(cut -f9 "$CASE_DIR/objects/$id")" \
                        "$(cut -f1 "$CASE_DIR/objects/$id")" "$(cut -f2 "$CASE_DIR/objects/$id")" \
                        "$(cut -f3 "$CASE_DIR/objects/$id")" ;;
                '{{.Id}}') printf '%s\n' "$id" ;;
                '{{.Name}}') name=$(cut -f5 "$CASE_DIR/objects/$id"); printf '%s\n' "${name:-$id}" ;;
                *gitdaemon.run*) cut -f1-3 "$CASE_DIR/objects/$id" ;;
                '{{.State.Running}}') printf 'true\n' ;;
                '{{.HostConfig.NetworkMode}}|{{.State.Running}}|{{.Image}}|{{(index .NetworkSettings.Networks "gm-mtest-m-net").NetworkID}}|{{(index .NetworkSettings.Networks "gm-mtest-m-net").IPAddress}}')
                    [[ $(cut -f6 "$CASE_DIR/objects/$id") == container ]] || return 98
                    network=$(cut -f4 "$CASE_DIR/objects/$id")
                    image=$(cut -f15 "$CASE_DIR/objects/$id")
                    ip=$(cut -f13 "$CASE_DIR/objects/$id")
                    network_id=$(printf '%s' 'network:gm-mtest-m-net' | sha256sum | cut -d' ' -f1)
                    printf '%s|true|%s|%s|%s\n' "$network" "$image" "$network_id" "$ip" ;;
                '{{range $name,$net := .NetworkSettings.Networks}}{{$name}} {{$net.IPAddress}}{{end}}') printf 'gm-mtest-m-net 140.82.112.10\n' ;;
                '{{.CreatedAt}}|'*) printf 'created|local|/volumes/%s|labels\n' "$id" ;;
                '{{range .Mounts}}{{if eq .Name "gm-mtest-mapping-evidence"}}{{.Name}}|{{.Destination}}|{{.RW}}{{println}}{{end}}{{end}}')
                    [[ $(cut -f3 "$CASE_DIR/objects/$id") == evidence-verify ]] || return 98
                    mount=$(cut -f14 "$CASE_DIR/objects/$id")
                    if [[ $mount == gm-mtest-mapping-evidence:* ]]; then
                        printf 'gm-mtest-mapping-evidence|%s|true\n' "${mount#*:}"
                    fi ;;
                '{{json .Mounts}}') printf '[{"Destination":"/ev","RW":true}]\n' ;;
                *) printf '{"id":"%s"}\n' "$id" ;;
            esac
            ;;
        run)
            [[ " $* " == *' --network none '* ]] || return 98
            if [[ " $* " == *' -i '* ]]; then cat >/dev/null; fi
            ;;
        start)
            id=${*: -1}
            network=$(cut -f4 "$CASE_DIR/objects/$id")
            [[ $network == none || $network == gm-mtest-w-net || $network == gm-mtest-m-net ]] || { printf 'NETWORK_START\n' >> "$CASE_DIR/events"; return 98; }
            role=$(cut -f3 "$CASE_DIR/objects/$id")
            [[ ${CONTRACT_MODE:-} != fixture-fail || $role != probe ]] || return 42
            case "$role" in
                evidence-image-check) printf '10001:10001\n' ;;
                evidence-verify) printf 'payload-append\nuid=10001 gid=10001\nowner=10001:10001\nwrite=PASS\nfifo=PASS\n' ;;
            esac
            ;;
        exec)
            if [[ ${CONTRACT_MODE:-} == wrong-product-image && ${2:-} == sh && ${5:-} == sh ]]; then
                case "${6:-}:${7:-}" in
                    tcp:443) printf '10001 tcp 443 inode=1 pid=1 uid=10001,10001,10001,10001 fd=1 address=00000000:01BB state=0A\n' ;;
                    udp:53) printf '10001 udp 53 inode=1 pid=1 uid=10001,10001,10001,10001 fd=1 address=00000000:0035 state=07\n' ;;
                    tcp:53) printf '10001 tcp 53 inode=1 pid=1 uid=10001,10001,10001,10001 fd=1 address=00000000:0035 state=0A\n' ;;
                    *) return 98 ;;
                esac
                return 0
            fi
            [[ ${1:-} == gm-mtest-probe && ${2:-} == curl ]] || return 98
            [[ " $* " == *' --noproxy * '* && " $* " == *' --resolve github.com:443:140.82.112.11 '* ]] || return 98
            printf 'mapping-upstream-ok\n'
            ;;
        rm) rm -f "$CASE_DIR/objects/${*: -1}" ;;
        *) printf 'UNEXPECTED %s\n' "$action" >> "$CASE_DIR/events"; return 98 ;;
    esac
    return 0
}

# 加载真实库后，仅注入环境授权和 Docker 外部边界，保留所有被测业务函数。
probe_contract_source() {
    builtin source "$@"
    if [[ $1 == */docker-resource-ledger.sh && ( ${CONTRACT_MODE:-} == wrong-gateway || ${CONTRACT_MODE:-} == missing-internal || ${CONTRACT_MODE:-} == wrong-mount || ${CONTRACT_MODE:-} == missing-mount ) ]]; then
        resource_docker() {
            local -a args=("$@")
            local i
            for ((i=0; i<${#args[@]}; i++)); do
                if [[ ${CONTRACT_MODE:-} == wrong-gateway && ${args[i]} == --gateway ]]; then args[i+1]=140.82.112.2; fi
                if [[ ${CONTRACT_MODE:-} == missing-internal && ${args[i]} == --internal ]]; then unset 'args[i]'; fi
                if [[ ${args[*]} == *'gitdaemon.role=evidence-verify'* && ${args[i]} == -v ]]; then
                    if [[ ${CONTRACT_MODE:-} == wrong-mount ]]; then args[i+1]=gm-mtest-mapping-evidence:/wrong; fi
                    if [[ ${CONTRACT_MODE:-} == missing-mount ]]; then args=("${args[@]:0:i}" "${args[@]:i+2}"); break; fi
                fi
            done
            validation_docker "${args[@]}"
        }
    fi
    if [[ $1 == */docker-validation-environment.sh ]]; then
        validation_environment_verify() {
            [[ ${CONTRACT_MODE:-} != auth-fail ]] || return 77
            VE_DOCKER_ENDPOINT=unix:///contract-only/docker.sock
            return 0
        }
        validation_docker() {
            local -a args=("$@")
            local i
            if [[ ${CONTRACT_MODE:-} == wrong-product-image && ${args[0]} == create && ${args[*]} == *'gitdaemon.role=probe'* ]]; then
                for ((i=0; i<${#args[@]}; i++)); do
                    if [[ ${args[i]} == product ]]; then args[i]=tools; fi
                done
            fi
            probe_contract_docker "${args[@]}"
        }
        cat() {
            if [[ ${CONTRACT_MODE:-} == control-fail && ${1:-} == */ack-1 ]]; then return 42; fi
            command cat "$@"
        }
    fi
}

probe_docker_identity_case() {
    local kind=$1 role=$2 name=$3 id resolved listed format
    export CASE_DIR=$WORK/identity-$kind-$role
    mkdir -p "$CASE_DIR/objects"
    if [[ $kind == container ]]; then
        id=$(probe_contract_docker create --name "$name" --label gitdaemon.run=mtest --label gitdaemon.scenario=mapping --label "gitdaemon.role=$role" --network none tools) || return 1
        listed=$(probe_contract_docker ps -aq --filter label=gitdaemon.run=mtest) || return 1
    else
        id=$(probe_contract_docker "$kind" create --label gitdaemon.run=mtest --label gitdaemon.scenario=mapping --label "gitdaemon.role=$role" "$name") || return 1
        listed=$(probe_contract_docker "$kind" ls -q --filter label=gitdaemon.run=mtest) || return 1
    fi
    if [[ $kind == volume ]]; then [[ $id == "$name" ]] || return 1
    else [[ $id =~ ^[0-9a-f]{64}$ ]] || return 1
    fi
    [[ $listed == "$id" ]] || return 1
    if [[ $kind == volume ]]; then format='{{.Name}}'; else format='{{.Id}}'; fi
    resolved=$(probe_contract_docker inspect -f "$format" "$name") || return 1
    [[ $resolved == "$id" ]] || return 1
    resolved=$(probe_contract_docker inspect -f '{{.Name}}' "$id") || return 1
    [[ $resolved == "$name" ]] || return 1
    return 0
}

probe_docker_filter_case() {
    local id foreign listed
    export CASE_DIR=$WORK/filter
    mkdir -p "$CASE_DIR/objects"
    id=$(probe_contract_docker create --name gm-mtest-fixture --label gitdaemon.run=mtest --label gitdaemon.scenario=mapping --label gitdaemon.role=fixture --network none tools) || return 1
    foreign=$(probe_contract_docker create --name gm-foreign-fixture --label gitdaemon.run=foreign --label gitdaemon.scenario=mapping --label gitdaemon.role=fixture --network none tools) || return 1
    listed=$(probe_contract_docker ps -aq --filter label=gitdaemon.run=mtest) || return 1
    [[ $listed == "$id" ]] || return 1
    listed=$(probe_contract_docker ps -aq --filter label=gitdaemon.run=foreign) || return 1
    [[ $listed == "$foreign" ]] || return 1
    listed=$(probe_contract_docker ps -aq --filter label=gitdaemon.run=absent) || return 1
    [[ -z $listed ]] || return 1
    if probe_contract_docker ps -aq --filter label=gitdaemon.scenario=mapping >/dev/null; then return 1; fi
    if probe_contract_docker ps -aq --filter name=gm-mtest-fixture >/dev/null; then return 1; fi
    if probe_contract_docker ps -aq --filter label=gitdaemon.run=mtest --filter label=gitdaemon.run=foreign >/dev/null; then return 1; fi
    return 0
}

# 使用真实 CLI 握手和控制请求，通过文件协议响应 nonce/generation，而非注入 ACK 变量。
probe_entry_case() {
    local mode=$1 expected=$2 rc=0 pid request action generation network digest nonce i
    export CASE_DIR=$WORK/$mode CONTRACT_MODE=$mode
    mkdir -p "$CASE_DIR/control" "$CASE_DIR/objects"
    printf 'schema_version\t1\nrun_id\tmtest\ncidr\t140.82.112.0/24\ngateway\t140.82.112.1\nP\t140.82.112.10\nU\t140.82.112.11\nX\t140.82.112.12\nD\t140.82.112.13\nN\t140.82.112.14\nnetwork_name\tgm-mtest-m-net\nbridge\tmmtest\n' > "$CASE_DIR/profile"
    printf 'contract-manifest\n' > "$CASE_DIR/manifest"
    (
        for ((i=0; i<100; i++)); do
            if [[ -s $CASE_DIR/control/runner-handshake.tsv ]]; then
                printf 'PREPARE_START\n' >> "$CASE_DIR/events"
                : > "$CASE_DIR/control/prepare-start"
                break
            fi
            sleep 0.05
        done
        for ((i=0; i<100; i++)); do
            request=$CASE_DIR/control/request-1
            if [[ -s $request ]]; then
                read -r action generation network digest nonce < "$request"
                [[ $action == mapping-ready && $network =~ ^[0-9a-f]{64}$ ]] || exit 1
                [[ $network == "$(awk -F '\t' '$2 == "register" && $3 == "network" && $6 == "mapping-probe" && $7 == "network" {print $4}' "$CASE_DIR/control/resources/ledger.tsv")" ]] || exit 1
                [[ $digest == "$(sha256sum "$CASE_DIR/profile" | cut -d' ' -f1)" ]] || exit 1
                [[ -s $CASE_DIR/control/resources/ledger.tsv ]] || exit 1
                [[ -f $CASE_DIR/mapping-evidence-volume.txt ]] || exit 1
                printf 'READY %s\n' "$generation" >> "$CASE_DIR/events"
                if [[ $mode == wrong-ack ]]; then generation=stale-generation; fi
                printf '%s %s\n' "$nonce" "$generation" > "$CASE_DIR/control/ack-1.tmp"
                mv "$CASE_DIR/control/ack-1.tmp" "$CASE_DIR/control/ack-1"
                exit 0
            fi
            [[ ! -f $CASE_DIR/control/runner-status.txt ]] || exit 0
            sleep 0.05
        done
        exit 1
    ) &
    pid=$!
    env -u MAPPING_ACK_GENERATION -u MAPPING_ASSERT_GENERATION -u MAPPING_GENERATION \
        BASH_ENV="$WORK/boundary.sh" IT_NETWORK_GUARD_READY=1 \
        IT_CONTROL_DIR="$CASE_DIR/control" IT_EVIDENCE_DIR="$CASE_DIR" \
        RESOURCE_LEDGER_DIR="$CASE_DIR/control/resources" \
        GUARD_RUNNER_MANIFEST="$CASE_DIR/manifest" GUARD_RUNNER_ATTESTATION="$CASE_DIR/manifest" \
        IT_MAPPING_PROFILE="$CASE_DIR/profile" IT_PRODUCT_IMAGE=product IT_TOOLS_IMAGE=tools \
        timeout 12 /bin/bash "$HERE/test-docker-network.sh" --mapping-probe > "$CASE_DIR/output" 2>&1 || rc=$?
    wait "$pid" || return 1
    printf '%s EXPECT=%s ACTUAL=%s\n' "$mode" "$expected" "$rc"
    if [[ $rc != "$expected" ]]; then cat "$CASE_DIR/output"; return 1; fi
    [[ ! -e $CASE_DIR/probe-summary.tsv && ! -e $CASE_DIR/probe-summary.tsv.tmp && ! -e $CASE_DIR/mapping-full-summary.tsv ]] || return 1
    ! grep -Eq 'NETWORK_START|UNEXPECTED' "$CASE_DIR/events" || return 1
    case "$mode" in
        ready|wrong-gateway|missing-internal|fixture-fail|wrong-ack|control-fail|wrong-product-image) grep -q '^READY ' "$CASE_DIR/events" || return 1 ;;
        auth-fail) [[ ! -e $CASE_DIR/docker.log ]] || return 1 ;;
        prepare-fail|wrong-mount|missing-mount)
            ! grep -q '^READY ' "$CASE_DIR/events" || return 1
            ! grep -Fq 'network create ' "$CASE_DIR/docker.log" || return 1
            if [[ $mode == wrong-mount || $mode == missing-mount ]]; then
                grep -Fq 'create --label gitdaemon.run=mtest --label gitdaemon.scenario=mapping-probe --label gitdaemon.role=evidence-verify' "$CASE_DIR/docker.log" || return 1
                grep -Fq "inspect -f {{range .Mounts}}{{if eq .Name \"gm-mtest-mapping-evidence\"}}{{.Name}}|{{.Destination}}|{{.RW}}{{println}}{{end}}{{end}} $(printf '%s' 'container:gm-mtest-evidence-verify' | sha256sum | cut -d' ' -f1)" "$CASE_DIR/docker.log" || return 1
            fi ;;
    esac
    if [[ $mode == ready ]]; then
        grep -Fq 'create --label gitdaemon.run=mtest --label gitdaemon.scenario=mapping-probe --label gitdaemon.role=evidence-image-check' "$CASE_DIR/docker.log" || return 1
        grep -Fq 'create --label gitdaemon.run=mtest --label gitdaemon.scenario=mapping-probe --label gitdaemon.role=evidence-init' "$CASE_DIR/docker.log" || return 1
        [[ $(grep -Fc "start -a $(printf '%s' 'container:gm-mtest-evidence-verify' | sha256sum | cut -d' ' -f1)" "$CASE_DIR/docker.log") == 1 ]] || return 1
        [[ $(cat "$CASE_DIR/lifecycle") == $'prepare\nready\nactivate\nprobe' ]] || return 1
        [[ -s $CASE_DIR/internal-peer.raw.log && -f $CASE_DIR/internal-peer.raw.exit ]] || return 1
        [[ $(cat "$CASE_DIR/internal-peer.raw.log") == mapping-upstream-ok && $(cat "$CASE_DIR/internal-peer.raw.exit") == 0 ]] || return 1
        grep -Fq 'exec gm-mtest-probe curl --silent --show-error --fail' "$CASE_DIR/docker.log" || return 1
    elif [[ $mode == missing-internal ]]; then
        grep -Fq 'network create ' "$CASE_DIR/docker.log" || return 1
        ! grep -Fq -- '--internal' "$CASE_DIR/docker.log" || return 1
        [[ $(cat "$CASE_DIR/lifecycle") == $'prepare\nready\nactivate\nprobe' ]] || return 1
        [[ ! -e $CASE_DIR/internal-peer.raw.log && ! -e $CASE_DIR/internal-peer.raw.exit ]] || return 1
        ! grep -Fq 'exec gm-mtest-probe' "$CASE_DIR/docker.log" || return 1
    elif [[ $mode == fixture-fail ]]; then
        [[ $(cat "$CASE_DIR/lifecycle") == $'prepare\nready\nactivate' ]] || return 1
        [[ ! -e $CASE_DIR/internal-peer.raw.log && ! -e $CASE_DIR/internal-peer.raw.exit ]] || return 1
        ! grep -Fq 'exec gm-mtest-probe' "$CASE_DIR/docker.log" || return 1
    elif [[ $mode == wrong-product-image ]]; then
        grep -Fq 'gitdaemon.role=probe' "$CASE_DIR/docker.log" || return 1
        grep -Fq -- '--entrypoint /bin/sh tools -c sleep 900' "$CASE_DIR/docker.log" || return 1
        local probe_id
        probe_id=$(printf '%s' 'container:gm-mtest-probe' | sha256sum | cut -d' ' -f1)
        [[ $(cut -f3,5,6,12,15 "$CASE_DIR/objects/$probe_id") == $'probe\tgm-mtest-probe\tcontainer\ttools\tsha256:'$(printf '%064d' 2) ]] || return 1
        grep -Fq 'image inspect -f {{.Id}} product' "$CASE_DIR/docker.log" || return 1
        grep -Fq 'inspect -f {{.HostConfig.NetworkMode}}|{{.State.Running}}|{{.Image}}|{{(index .NetworkSettings.Networks "gm-mtest-m-net").NetworkID}}|{{(index .NetworkSettings.Networks "gm-mtest-m-net").IPAddress}} gm-mtest-probe' "$CASE_DIR/docker.log" || return 1
        [[ $(cat "$CASE_DIR/lifecycle") == $'prepare\nready\nactivate\nprobe' ]] || return 1
        ! grep -Fq 'exec gm-mtest-probe dig ' "$CASE_DIR/docker.log" || return 1
    elif [[ $mode == wrong-ack || $mode == control-fail ]]; then
        [[ $(cat "$CASE_DIR/lifecycle") == $'prepare\nready' ]] || return 1
    fi
    return 0
}

# 仅有同名资源时，各项检查都必须拒绝缺失的证据。
probe_missing_evidence_checks() {
    local key rc failed=0
    source "$HERE/docker-network-fixture.sh"
    source "$HERE/docker-mapping-probe.sh"
    export CASE_DIR=$WORK/ready
    MP_NETWORK_NAME=gm-mtest-m-net MP_RUN_ID=mtest
    local name
    for name in gm-mtest-m-net gm-mtest-mapping-assets gm-mtest-mapping-ca gm-mtest-mapping-evidence; do
        : > "$CASE_DIR/objects/$name"
    done
    mapping_fixture_docker() { probe_contract_docker "$@"; }
    mapping_fixture_precheck || return 1
    MAPPING_GENERATION=mapping-probe-1 GUARD_RUNNER_MANIFEST=missing GUARD_RUNNER_ATTESTATION=missing
    validation_environment_verify() { return 77; }
    for key in internal_peer uid_ports dns proxy_tls upstream_tls connect_dial git_resolve bridge_drop input_drop offline; do
        rc=0
        "mapping_probe_check_$key" profile product tools "$CASE_DIR" || rc=$?
        printf '%s EXPECT=80 ACTUAL=%s\n' "$key" "$rc"
        [[ $rc == 80 ]] || failed=1
    done
    # 停止状态未得到证明时必须拒绝见证负例。
    rc=0
    mapping_probe_check_witness_negative profile product tools "$CASE_DIR" 2>/dev/null || rc=$?
    [[ $rc == 1 ]] || failed=1
    return "$failed"
}

# 资产准备早于状态文件装载时，助手须沿用传入场景及其标签。
probe_evidence_prepare_before_state_load() (
    source "$HERE/docker-mapping-fixture.sh"
    export CASE_DIR=$WORK/evidence-before-state
    mkdir -p "$CASE_DIR"
    MP_RUN_ID=mtest MPF_SCENARIO=''
    resource_ledger_dir() { printf '%s\n' "$CASE_DIR"; }
    resource_exists() { return 1; }
    resource_create_register() {
        local kind=$1 scenario=$2 role=$3
        shift 4
        printf '%s %s %s %s\n' "$kind" "$scenario" "$role" "$*" >> "$CASE_DIR/created"
        RESOURCE_CREATED_ID="created-$role"
    }
    resource_docker() {
        if [[ $1 == start && $3 == created-evidence-image-check ]]; then printf '10001:10001\n'; fi
    }
    resource_remove() { return 0; }
    mapping_evidence_volume_prepare tools mapping-probe || return 1
    [[ $(wc -l < "$CASE_DIR/created") == 3 ]] || return 1
    ! grep -v ' mapping-probe ' "$CASE_DIR/created" || return 1
    grep -Fq -- '--label gitdaemon.scenario=mapping-probe --label gitdaemon.role=evidence-image-check' "$CASE_DIR/created" || return 1
    grep -Fq -- '--label gitdaemon.scenario=mapping-probe --label gitdaemon.role=evidence-init' "$CASE_DIR/created" || return 1
)

{
    declare -f probe_contract_image_id probe_contract_docker probe_contract_source
    printf 'source() { probe_contract_source "$@"; }\n'
    cat <<'BOUNDARY'
trap 'case "$BASH_COMMAND" in
    mapping_prepare\ *) printf "prepare\n" >> "$CASE_DIR/lifecycle" ;;
    mapping_ready\ *) printf "ready\n" >> "$CASE_DIR/lifecycle" ;;
    mapping_activate\ *) printf "activate\n" >> "$CASE_DIR/lifecycle" ;;
    mapping_probe_run\ *) printf "probe\n" >> "$CASE_DIR/lifecycle" ;;
esac' DEBUG
BOUNDARY
} > "$WORK/boundary.sh"
failed=0
for spec in container:evidence-verify:gm-mtest-evidence-verify network:witness-network:gm-mtest-w-net volume:assets:gm-mtest-mapping-assets; do
    IFS=: read -r kind role name <<< "$spec"
    ( probe_docker_identity_case "$kind" "$role" "$name" ) || { printf 'IDENTITY RED %s\n' "$spec"; failed=1; }
done
( probe_docker_filter_case ) || { printf 'FILTER RED\n'; failed=1; }
( probe_evidence_prepare_before_state_load ) || { printf 'EVIDENCE_PREPARE RED\n'; failed=1; }
for spec in ready:80 wrong-product-image:80 wrong-mount:80 missing-mount:80 wrong-gateway:1 missing-internal:1 fixture-fail:80 wrong-ack:65 control-fail:42 prepare-fail:80 auth-fail:77; do
    ( probe_entry_case "${spec%:*}" "${spec#*:}" ) || failed=1
done
( probe_missing_evidence_checks ) || failed=1
exit "$failed"
