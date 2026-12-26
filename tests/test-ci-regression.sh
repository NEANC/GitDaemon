#!/usr/bin/env bash
# 检查离线回归使用候选内的已安装脚本，避免误测默认分支工作树。
set -euo pipefail
cd "$(dirname "$0")/.."
rc=0
bash ci/regression.sh latest || rc=$?
[[ $rc == 64 ]]
grep -Fq 'cp -R /usr/local/lib/git-mirror scripts' ci/regression.sh
if grep -Fq 'tar -cf - scripts' ci/regression.sh; then exit 1; fi
grep -Fq 'bash tests/test-git-mirror.sh --static-only' ci/regression.sh
grep -Fq -- '--read-only --network none --user 10001:10001 --cap-drop ALL' ci/regression.sh
rc=0
bash tests/test-ci-import.sh latest || rc=$?
[[ $rc == 64 ]]
grep -Fq 'record_test import bash tests/test-ci-import.sh "$id"' ci/verify.sh
rc=0
bash tests/test-ci-restore.sh latest || rc=$?
[[ $rc == 64 ]]
grep -Fq 'record_test restore bash tests/test-ci-restore.sh "$id"' ci/verify.sh
printf 'PASS 使用候选程序层执行断网回归、导入和异卷恢复验证\n'
