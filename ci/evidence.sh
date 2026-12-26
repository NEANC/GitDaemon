#!/usr/bin/env bash
# 对归档副本重新计算载体签收的三个摘要，避免证据在复制时遗漏或混用。
verify_mapping_receipt() {
    local dir=$1 name file hash
    for name in summary matrix input; do
        case $name in
            summary) file=mapping-full-summary.tsv ;;
            matrix) file=mapping-negative-matrix.tsv ;;
            input) file=mapping-run-input.tsv ;;
        esac
        [[ -s $dir/$file ]] || return 1
        hash=$(sha256sum "$dir/$file") || return 1
        printf '%s\t%s\n' "$name" "${hash%% *}"
    done | cmp -s - "$dir/mapping-full-finalized.tsv"
}

# 同时核验主程序、夹具、映射、资源清理和宿主对比，不接受跳过或延期。
verify_evidence() {
    local dir=$1 summary=$1/mapping-full-summary.tsv key
    [[ -s $dir/regression.log && -s $dir/run.log && -s $summary ]] || return 1
    grep -Eq '^容器镜像检查：[1-9][0-9]*；失败：0；跳过：0$' "$dir/regression.log" || return 1
    grep -Fxq '检查失败数：0' "$dir/regression.log" || return 1
    grep -Eq '^容器实机集成检查：[1-9][0-9]*；断言失败：0；夹具失败：0；显式延期：0$' "$dir/run.log" || return 1
    if grep -Eq '^\[(SKIP|DEFER|FAIL|FIXTURE-FAIL)\]|^(FAIL |SKIP：)' "$dir/regression.log" "$dir/run.log"; then return 1; fi
    verify_mapping_receipt "$dir" || return 1
    [[ $(wc -l < "$summary") == 16 ]] || return 1
    for key in failures fixture_failures deferred primary_exit cleanup_exit residual_count carrier_cleanup_exit carrier_residual_count; do
        grep -Fxq "$key"$'\t0' "$summary" || return 1
    done
    for key in mapping_fallback mapping_direct system_fallback system_direct dns_negatives tls_negatives isolation_negatives host_unchanged; do
        grep -Fxq "$key"$'\tPASS' "$summary" || return 1
    done
    return 0
}
