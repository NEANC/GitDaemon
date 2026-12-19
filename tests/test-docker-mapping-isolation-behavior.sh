#!/usr/bin/env bash
set -Eeuo pipefail
HERE=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$HERE/docker-network-fixture.sh"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
PRODUCT_ID=$(printf '%064d' 3)

# 写入真实解析器使用的冻结档案。
write_profile() {
    printf 'schema_version\t1\nrun_id\tmtest\ncidr\t140.82.112.0/24\ngateway\t140.82.112.1\nP\t140.82.112.10\nU\t140.82.112.11\nX\t140.82.112.12\nD\t140.82.112.13\nN\t140.82.112.14\nnetwork_name\tgm-mtest-m-net\nbridge\tmmtest\n' > "$1"
}

# 用完整登记 ID 和真实账本交叉核验隔离入口的所有权。
resource_docker() {
    case "$*" in
        "ps -aq --filter label=gitdaemon.run=mtest --no-trunc") printf '%s\n' "$PRODUCT_ID" ;;
        'network ls -q --filter label=gitdaemon.run=mtest --no-trunc'|'volume ls -q --filter label=gitdaemon.run=mtest') : ;;
        "inspect -f {{.Id}} $PRODUCT_ID") printf '%s\n' "$PRODUCT_ID" ;;
        "inspect -f "*" $PRODUCT_ID") printf 'mtest\tmapping-fallback-isolation\tproduct\n' ;;
        *) return 2 ;;
    esac
}

# 按目标生成五条可由真实 mapping_count 校验的 DROP 规则。
write_rules() {
    local file=$1 base=$2 bridge=$3 key spec proto port dest count other
    for other in $MAPPING_WITNESS_KEYS; do
        [[ $other == "$TARGET" ]] || break
    done
    : > "$file"
    for key in $MAPPING_WITNESS_KEYS; do
        spec=$(mapping_witness_spec "$key")
        IFS=$'\t' read -r proto port dest <<< "$spec"
        count=$base
        if [[ ${MODE:-} == other-target-only ]]; then
            [[ $key != "$other" ]] || count=$((base + PROBED))
        else
            [[ $key != "$TARGET" ]] || count=$((base + PROBED))
        fi
        printf '[%s:60] -A MEmtest -i %s -s 140.82.112.10/32 -d %s/32 -p %s -m %s --dport %s -m comment --comment "mtest-%s" -j DROP\n' \
            "$count" "$bridge" "$dest" "$proto" "$proto" "$port" "$key" >> "$file"
    done
}

# 按校准阶段生成四协议见证计数；负探针与产品探针不触及接收端。
write_witness() {
    local file=$1 key=$2 seq=$3 slot=0 n
    case "$key" in
        cross-network|host-published) slot=1 ;;
        host-input) slot=2 ;;
        dns-udp) slot=3 ;;
        dns-tcp) slot=4 ;;
    esac
    : > "$file"
    for n in 1 2 3 4; do
        local proto=tcp port=19419 value=0
        case "$n" in 2) port=19420 ;; 3) proto=udp port=53 ;; 4) port=53 ;; esac
        [[ $n != "$slot" || $seq == 1 || ${MODE:-} == no-growth ]] || value=1
        [[ $n != "$slot" || $seq != 5 || ${MODE:-} != receiver-growth ]] || value=2
        printf '%s 0 RETURN %s -- * * 0.0.0.0/0 0.0.0.0/0 %s dpt:%s\n' "$value" "$proto" "$proto" "$port" >> "$file"
    done
}

# 注入控制面快照边界，保留真实隔离、规则和见证解析。
mapping_control_request() {
    if [[ $1 == mapping-routes ]]; then
        [[ $2 == gen1 && $3 == netid-abc && $4 == "$MP_PROFILE_SHA256" ]]
        return
    fi
    [[ $1 == mapping-snapshot && $2 == gen1 && $3 == netid-abc && $4 == "$MP_PROFILE_SHA256" && $5 == "$TARGET" ]] || return 80
    CONTROL_SEQ=$((CONTROL_SEQ + 1))
    local seq=$CONTROL_SEQ root=${IT_CONTROL_DIR%/control} step
    step=$(((seq - 1) % 5 + 1))
    write_rules "$root/mapping-snapshot-$seq.rules" 10 "$BRIDGE"
    write_witness "$root/mapping-snapshot-$seq.witness" "$TARGET" "$step"
    printf 'target\t%s\nseq\t%s\ngeneration\t%s\nnetwork_id\t%s\nprofile_sha256\t%s\nrules_sha256\t%s\nwitness_sha256\t%s\n' \
        "$TARGET" "$seq" "$2" "$3" "$4" \
        "$(sha256sum "$root/mapping-snapshot-$seq.rules" | cut -d' ' -f1)" \
        "$(sha256sum "$root/mapping-snapshot-$seq.witness" | cut -d' ' -f1)" > "$root/mapping-snapshot-$seq.receipt"
    [[ ${MODE:-} != tampered-receipt || $seq != 2 ]] || sed -i '1s/^target\t.*/target\tforeign/' "$root/mapping-snapshot-$seq.receipt"
    [[ ${MODE:-} != missing-receipt || $seq != 2 ]] || rm "$root/mapping-snapshot-$seq.receipt"
}

# 仅替换 Docker 和远端监听外部操作，保留真实入口与身份核验。
mapping_fixture_docker() {
    [[ $1 == inspect && $3 == '{{.Id}}' && $4 == product ]] || return 80
    printf '%s\n' "$INSPECT_ID"
}
mapping_receiver_probe() { return 0; }
mapping_receiver_listener_control() { [[ $2 == STOP || $3 == 123 ]] || return 80; printf '123\n'; }
mapping_receiver_listener_observed_state() { if [[ -s $IT_EVIDENCE_DIR/isolation/$1/listener.restored.pid ]]; then printf 'R\n'; else printf 'T\n'; fi; }
mapping_receiver_listener_running() { return 0; }
mapping_receiver_negative_probe() { return 0; }
mapping_probe_egress() { [[ $1 == "$PRODUCT_ID" && $2 == gen1 && $3 == "$TARGET" ]] || return 80; PROBED=1; }

# 在各自独立的账本及证据目录上检查成功和拒绝路径。
check_case() (
    local target=$1 mode=$2 expected=$3 rc=0 root=$WORK/$1/$2 seq
    mkdir -p "$root/control/resources" "$root/evidence"
    IT_CONTROL_DIR=$root/control IT_EVIDENCE_DIR=$root/evidence
    RESOURCE_LEDGER_DIR=$root/control/resources RESOURCE_RUN=mtest
    IT_RUN_ID=mtest MPF_SCENARIO=mapping-fallback-isolation
    MP_WITNESS_CALIBRATED=1 MAPPING_ASSERT_CALIBRATED_GENERATION=gen1 MAPPING_ASSERT_GENERATION=gen1
    MP_NETWORK_ID=netid-abc MAPPING_ASSERT_TARGET=$target TARGET=$target
    INSPECT_ID=$PRODUCT_ID BRIDGE=mmtest CONTROL_SEQ=0 PROBED=0 MODE=$mode
    write_profile "$root/profile.tsv"
    printf '1\tregister\tcontainer\t%s\tmtest\tmapping-fallback-isolation\tproduct\thash\t%s\t\n' "$PRODUCT_ID" "$PRODUCT_ID" > "$RESOURCE_LEDGER_DIR/ledger.tsv"
    case "$mode" in
        uncalibrated) MP_WITNESS_CALIBRATED=0 ;;
        wrong-generation) MAPPING_ASSERT_CALIBRATED_GENERATION=old ;;
        wrong-product) INSPECT_ID=$(printf '%064d' 4) ;;
        wrong-bridge) BRIDGE=mwrong ;;
        wrong-ledger) printf '1\tregister\tcontainer\t%s\tmtest\tmapping-fallback-isolation\tproduct\thash\t%s\t\n' "$(printf '%064d' 4)" "$(printf '%064d' 4)" > "$RESOURCE_LEDGER_DIR/ledger.tsv" ;;
    esac
    mapping_isolation_check product gen1 "$root/profile.tsv" || rc=$?
    [[ $rc == "$expected" ]] || { printf '%s: expected=%s actual=%s\n' "$mode" "$expected" "$rc" >&2; return 1; }
    if [[ $mode == valid ]]; then
        [[ $CONTROL_SEQ == 5 && $PROBED == 1 ]] || return 1
        for seq in calibration.before calibration.after negative before after; do
            [[ -s $root/evidence/isolation/$target/$seq.rules && -s $root/evidence/isolation/$target/$seq.witness && -s $root/evidence/isolation/$target/$seq.receipt ]] || return 1
        done
        local receipt=$root/evidence/isolation/$target/after.receipt
        grep -Fxq "$(printf 'target\t%s' "$target")" "$receipt" || return 1
        grep -Fxq $'seq\t5' "$receipt" || return 1
        grep -Fxq "$(printf 'profile_sha256\t%s' "$MP_PROFILE_SHA256")" "$receipt" || return 1
        grep -Fxq "$(printf 'rules_sha256\t%s' "$(sha256sum "$root/evidence/isolation/$target/after.rules" | cut -d' ' -f1)")" "$receipt" || return 1
    else
        [[ $PROBED == 0 || $mode == wrong-bridge || $mode == receiver-growth || $mode == other-target-only ]] || return 1
        if [[ $mode == other-target-only ]]; then
            local sub=$root/evidence/isolation/$target before after other before_other after_other stage receipt grew=0
            [[ $PROBED == 1 ]] || return 1
            for stage in before after; do
                receipt=$sub/$stage.receipt
                [[ -s $receipt ]] || return 1
                grep -Fxq "$(printf 'rules_sha256\t%s' "$(sha256sum "$sub/$stage.rules" | cut -d' ' -f1)")" "$receipt" || return 1
                grep -Fxq "$(printf 'witness_sha256\t%s' "$(sha256sum "$sub/$stage.witness" | cut -d' ' -f1)")" "$receipt" || return 1
            done
            before=$(mapping_count "$sub/before.rules" "$root/profile.tsv" "$target") || return 1
            after=$(mapping_count "$sub/after.rules" "$root/profile.tsv" "$target") || return 1
            [[ $before == "$after" ]] || return 1
            for other in $MAPPING_WITNESS_KEYS; do
                [[ $other != "$target" ]] || continue
                before_other=$(mapping_count "$sub/before.rules" "$root/profile.tsv" "$other") || return 1
                after_other=$(mapping_count "$sub/after.rules" "$root/profile.tsv" "$other") || return 1
                if (( after_other > before_other )); then grew=1; break; fi
            done
            [[ $grew == 1 ]] || return 1
        fi
    fi
)

failed=0
for target in $MAPPING_WITNESS_KEYS; do
    for case in 'valid 0' 'uncalibrated 1' 'wrong-generation 1' 'wrong-product 80' 'wrong-ledger 80' 'no-growth 1' 'missing-receipt 80' 'tampered-receipt 1' 'receiver-growth 1' 'wrong-bridge 1' 'other-target-only 1'; do
        read -r mode expected <<< "$case"
        rc=0
        check_case "$target" "$mode" "$expected" || rc=$?
        printf '%s %s EXIT=%s\n' "$target" "$mode" "$rc"
        [[ $rc == 0 ]] || failed=1
    done
done
exit "$failed"
