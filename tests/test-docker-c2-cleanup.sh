#!/usr/bin/env bash
set -euo pipefail
src=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
# 使用同一候选镜像，在首个容器创建后中断并核对本轮标签。
[[ $# == 2 && $1 =~ ^sha256:[0-9a-f]{64}$ && -n $2 ]] || exit 64
image=$1 out=$2
umask 077
mkdir -- "$out"
rc=0
C2_TEST_ABORT=after-create bash "$src/tests/test-docker-c2-sampler.sh" "$image" "$out/fixture" > "$out/run.log" 2>&1 || rc=$?
run=$(<"$out/fixture/run-id")
docker ps -aq --filter "label=gitdaemon.run=$run" > "$out/containers.txt"
docker volume ls -q --filter "label=gitdaemon.run=$run" > "$out/volumes.txt"
failed=0
[[ $rc == 91 ]] || failed=1
[[ ! -s $out/containers.txt && ! -s $out/volumes.txt ]] || failed=1
grep -qx 'PRIMARY_EXIT=91' "$out/fixture/exit-status.txt" || failed=1
grep -qx 'CLEANUP_EXIT=0' "$out/fixture/exit-status.txt" || failed=1
test -s "$out/fixture/cleanup/inspect.json" || failed=1
printf 'PRIMARY=%s CONTRACT_FAILURES=%s\n' "$rc" "$failed" | tee "$out/result.txt"
exit "$failed"
