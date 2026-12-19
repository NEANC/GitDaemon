#!/usr/bin/env bash
# 验证证据汇总拒绝延期、跳过、缺项或清理失败。
set -euo pipefail
cd "$(dirname "$0")/.."
source ci/evidence.sh
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
printf '容器镜像检查：30；失败：0；跳过：0\n检查失败数：0\n' > "$work/regression.log"
printf '容器实机集成检查：193；断言失败：0；夹具失败：0；显式延期：0\n' > "$work/run.log"
for key in failures fixture_failures deferred primary_exit cleanup_exit residual_count carrier_cleanup_exit carrier_residual_count; do
    printf '%s\t0\n' "$key"
done > "$work/base"
for key in mapping_fallback mapping_direct system_fallback system_direct dns_negatives tls_negatives isolation_negatives host_unchanged; do
    printf '%s\tPASS\n' "$key"
done >> "$work/base"
cp "$work/base" "$work/mapping-full-summary.tsv"
printf 'run_id\tcase01\n' > "$work/mapping-run-input.tsv"
printf 'fixture\tcase01\n' > "$work/mapping-negative-matrix.tsv"
# 复核导出后仍能关联汇总、负例矩阵和本轮输入。
write_receipt() {
    for name in summary matrix input; do
        case "$name" in
            summary) file=mapping-full-summary.tsv ;;
            matrix) file=mapping-negative-matrix.tsv ;;
            input) file=mapping-run-input.tsv ;;
        esac
        printf '%s\t%s\n' "$name" "$(sha256sum "$work/$file" | cut -d' ' -f1)"
    done > "$work/mapping-full-finalized.tsv"
}
write_receipt
verify_evidence "$work"
for file in mapping-{run-input,negative-matrix,full-finalized}.tsv; do
    cp "$work/$file" "$work/saved"
    printf 'unexpected\n' >> "$work/$file"
    if verify_evidence "$work"; then echo "FAIL 证据变更未拦截 $file"; exit 1; fi
    mv "$work/saved" "$work/$file"
done
for key in mapping_direct primary_exit cleanup_exit carrier_residual_count host_unchanged deferred; do
    grep -v "^$key" "$work/base" > "$work/mapping-full-summary.tsv"
    write_receipt
    if verify_evidence "$work"; then exit 1; fi
done
cp "$work/base" "$work/mapping-full-summary.tsv"
write_receipt
printf '[SKIP] fixture\n' >> "$work/regression.log"
if verify_evidence "$work"; then exit 1; fi
grep -Fq 'mapping-run-input.tsv' ci/verify.sh
printf 'PASS 证据变更、缺项、跳过与清理失败均拦截发布\n'
