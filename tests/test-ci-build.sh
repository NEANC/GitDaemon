#!/usr/bin/env bash
# 以固定输入检查无特权构建入口及工具镜像来源。
set -euo pipefail
cd "$(dirname "$0")/.."
bash -n ci/build.sh
# 验证构建参数失败不会访问网络或启动守护进程。
reject_build() {
    local rc=0
    bash ci/build.sh "$@" || rc=$?
    [[ $rc == 64 ]]
}
reject_build short 0 .
reject_build aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa -1 .
reject_build aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa 0 relative
! grep -Eq '(^|[[:space:]])(docker|sudo|doas)[[:space:]]|docker\.sock|--privileged' ci/build.sh
grep -Fq 'rootlesskit ' ci/build.sh
grep -Fq 'type=oci,' ci/build.sh
grep -Fq 'FROM runtime' tests/docker-dns-tools.Dockerfile
grep -Fq 'bind-tools=9.20.30-r0' tests/docker-dns-tools.Dockerfile
printf 'PASS 构建身份、输入及测试镜像边界\n'
