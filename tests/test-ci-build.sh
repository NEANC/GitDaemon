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
if grep -Eq '(^|[[:space:]])(docker[[:space:]]+(build|buildx|run|image|load|create)|sudo|doas)[[:space:]]|docker\.sock|--privileged' ci/build.sh; then exit 1; fi
grep -Fq 'rootlesskit ' ci/build.sh
grep -Fq 'type=oci,' ci/build.sh
grep -Fq 'FROM runtime' tests/docker-dns-tools.Dockerfile
grep -Fq 'bind-tools=9.20.30-r0' tests/docker-dns-tools.Dockerfile
printf 'PASS 构建身份、输入及测试镜像边界\n'

# 用真实子进程复现 BuildKit 收到 TERM 后的退出状态，故障和残留仍须阻断构建。
check_shutdown() {
    local message=$1 expected=$2 rc=0 out
    out=$(mktemp -d)
    (
        source <(sed -n '/^cleanup_builder() {$/,/^}$/p' ci/build.sh)
        temp=$(mktemp -d "$out/work.XXXXXX")
        (
            trap 'echo "$message" > "$out/buildkit.log"; exit 1' TERM
            touch "$out/ready"
            while :; do sleep 0.05; done
        ) &
        pid=$!
        daemon=$pid
        if [[ ${3:-} == residual ]]; then daemon=$$; fi
        while [[ ! -f $out/ready ]]; do sleep 0.01; done
        cleanup_builder
    ) || rc=$?
    rm -rf -- "$out"
    [[ $rc == "$expected" ]]
}
check_shutdown 'buildkitd: got SIGTERM/SIGINT, forcing shutdown' 0
check_shutdown 'buildkitd: worker failed' 80
check_shutdown 'buildkitd: got SIGTERM/SIGINT, forcing shutdown' 80 residual
printf 'PASS 构建器正常停止与异常清理判定\n'
