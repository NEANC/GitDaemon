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
for suite in ci-evidence ci-regression; do
    grep -Fq "bash tests/test-$suite.sh" "$build"
done
for role in candidate tools; do
    grep -Fq "$role-"'${{ github.run_id }}-${{ github.run_attempt }}' "$build"
done
if grep -Eq 'pull_request_target|schedule:|packages:|: write|secrets\.|sudo |docker build' "$build"; then exit 1; fi
printf 'PASS 无写权限的构建事件与产物绑定\n'
# 只有默认分支发布器可以取得写权限，验证产物必须先过独立只读作业。
publisher=.github/workflows/Docker-PR-Publish.yml
grep -Fq 'workflow_run:' "$publisher"
grep -Fq 'workflows: [Docker Image CI]' "$publisher"
# 只在成功且已授权的标签推送或手动构建后分配全量验收机。
verify=$(sed -n '/^  verify:$/,/^    runs-on:/p' "$publisher")
grep -Fq "github.event.workflow_run.conclusion == 'success' &&" <<< "$verify"
grep -Fq "vars.GITDAEMON_ISOLATED_FULL == 'enabled' &&" <<< "$verify"
grep -Fq "(github.event.workflow_run.event == 'push' || github.event.workflow_run.event == 'workflow_dispatch')" <<< "$verify"
if grep -Eq 'exit 77|pull-requests:' "$publisher"; then exit 1; fi
printf 'PASS 普通 PR 和未授权构建跳过全量验收\n'
for suite in docker-mapping-assertions docker-mapping-tls-ca docker-mapping-final-contracts docker-compose-required; do
    grep -Fq "bash tests/test-$suite.sh" "$publisher"
done
grep -Fq 'needs: verify' "$publisher"
grep -Fq "needs.verify.result == 'success' && needs.verify.outputs.key != ''" "$publisher"
[[ $(grep -c 'packages: write' "$publisher") == 1 ]]
if sed '/^  publish:/,$d' "$publisher" | grep -q 'packages: write'; then exit 1; fi
if sed -n '/^  publish:/,$p' "$publisher" | grep -Eq 'docker (build|run|load)|bash ci/verify|head_repository|ref:.*head_sha'; then exit 1; fi
grep -Fq 'VERIFIED_KEY: ${{ needs.verify.outputs.key }}' "$publisher"
grep -Fq 'python3 -B ci/gate.py publish' "$publisher"
bash -n ci/verify.sh
rc=0
GITDAEMON_ISOLATED_FULL=disabled bash ci/verify.sh || rc=$?
[[ $rc == 77 ]]
printf 'PASS 受信任验证与发布写权限分离\n'
