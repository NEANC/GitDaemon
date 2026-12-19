#!/usr/bin/env bash
# 对隔离构建工作流的权限、触发条件和产物名称做静态回归。
set -euo pipefail
cd "$(dirname "$0")/.."
build=.github/workflows/Docker-Image-CI.yml
grep -Fq 'types: [opened, synchronize, reopened]' "$build"
grep -Fq 'github.event.repository.default_branch' "$build"
grep -Fq 'github.event.pull_request.head.sha' "$build"
grep -Fq 'github.event.pull_request.head.repo.full_name' "$build"
grep -Fq 'github.event.deleted' "$build"
grep -Fq 'persist-credentials: false' "$build"
grep -Fq 'bash ci/build.sh' "$build"
for role in candidate tools; do
    grep -Fq "$role-"'${{ github.run_id }}-${{ github.run_attempt }}' "$build"
done
if grep -Eq 'pull_request_target|schedule:|packages:|: write|secrets\.|sudo |docker build' "$build"; then exit 1; fi
printf 'PASS 无写权限的构建事件与产物绑定\n'
# 只有默认分支发布器可以取得写权限，验证产物必须先过独立只读作业。
publisher=.github/workflows/Docker-PR-Publish.yml
grep -Fq 'workflow_run:' "$publisher"
grep -Fq 'workflows: [Docker Image CI]' "$publisher"
grep -Fq 'vars.GITDAEMON_ISOLATED_FULL' "$publisher"
if grep -q 'packages: write' "$publisher"; then exit 1; fi
bash -n ci/verify.sh
rc=0
GITDAEMON_ISOLATED_FULL=disabled bash ci/verify.sh || rc=$?
[[ $rc == 77 ]]
printf 'PASS 只读验收必须具备独立授权\n'
