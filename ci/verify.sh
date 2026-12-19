#!/usr/bin/env bash
# 仅在新建的托管验证机上消费校验过的归档，产品和工具镜像均不得重建。
set -euo pipefail
[[ ${GITDAEMON_ISOLATED_FULL:-} == enabled && ${RUNNER_ENVIRONMENT:-} == github-hosted ]] || exit 77
[[ $UID != 0 && $EUID != 0 && $(uname -sm) == 'Linux x86_64' ]] || exit 77
cd "$(dirname "$0")/.."
source ci/evidence.sh
source tests/docker-validation-carrier.sh
work=$RUNNER_TEMP/verified
logs=$RUNNER_TEMP/results
run=g$(openssl rand -hex 4)
root=/var/lib/gd-src-$run
evidence=/var/lib/gitdaemon-validation/$run/evidence
mkdir -p "$logs"
printf '%s\n' "$run" > "$logs/run-id"
(cd "$work" && sha256sum --strict -c archives.sha256)
for role in product tools; do
    [[ $(carrier_archive_image_id "$work/$role.tar") == "$(<"$work/$role.config")" ]] || exit 65
done
# 记录真实退出码，保留原始日志且不向工作流命令通道转发容器输出。
record_test() {
    local name=$1 status=0
    shift
    "$@" > "$logs/$name.log" 2>&1 || status=$?
    printf '%s\n' "$status" > "$logs/$name.exit"
    printf '%s exit=%s\n' "$name" "$status"
    return "$status"
}
docker compose version
if docker image inspect git-daemon:product >/dev/null 2>&1; then exit 73; fi
docker load -i "$work/product.tar"
# 只清理本次导入的临时名称，失败时也留下摘要复核结果。
finish_verify() {
    local rc=$? cleanup=0
    docker image rm git-daemon:product > "$logs/remove.log" 2>&1 || cleanup=80
    (cd "$work" && sha256sum --strict -c archives.sha256) > "$logs/recheck.log" || cleanup=80
    printf '%s\n' "$cleanup" > "$logs/cleanup.exit"
    if (( rc == 0 )); then rc=$cleanup; fi
    exit "$rc"
}
trap finish_verify EXIT
id=$(docker image inspect --format '{{.Id}}' git-daemon:product)
docker image save -o "$work/imported.tar" git-daemon:product
[[ $(carrier_archive_image_id "$work/imported.tar") == "$(<"$work/product.config")" ]] || exit 65
printf 'runtime=%s config=%s\n' "$id" "$(<"$work/product.config")" > "$logs/imported.txt"
record_test import bash tests/test-ci-import.sh "$id"
record_test restore bash tests/test-ci-restore.sh "$id"
record_test regression bash ci/regression.sh "$id"
# 外层管理员仅准备本轮私有载体。宿主使用默认分支的受信任驱动，候选脚本仅在容器内执行。
sudo useradd --create-home --shell /bin/bash gmtest
sudo mkdir -m 755 "$root"
git archive HEAD -- ci scripts docker tests Dockerfile compose.yml README.md .dockerignore | sudo tar xf - -C "$root"
printf '%s\n' "$GITHUB_SHA" "$CANDIDATE_SHA" | sudo tee "$root/input-git-state.txt" >/dev/null
sudo mkdir -p "$root/host-tools/usr/libexec"
sudo ln -s /usr/bin "$root/host-tools/usr/bin"
sudo ln -s "$(/usr/bin/git --exec-path)" "$root/host-tools/usr/libexec/git-core"
status=0
record_test full sudo env IT_HOST_TOOLS="$root/host-tools" bash "$root/ci/full.sh" "$run" \
    "$work/product.tar" "$work/tools.tar" || status=$?
for file in run.log guard-final.tsv git-state.txt inputs.sha256 inputs.sha256.digest control/{mapping-run-input.tsv,mapping-full-summary.tsv,mapping-full-finalized.tsv,mapping-negative-matrix.tsv,carrier-final.tsv,integration-status.txt}; do
    if sudo test -f "$evidence/$file" && ! sudo test -L "$evidence/$file"; then
        sudo cat "$evidence/$file" > "$logs/${file##*/}"
    elif (( status == 0 )); then
        status=80
    fi
done
(( status == 0 )) || exit "$status"
verify_evidence "$logs"
cat "$logs/mapping-full-summary.tsv" >> "$GITHUB_STEP_SUMMARY"
