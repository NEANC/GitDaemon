#!/usr/bin/env bash
# 在首次使用的命名卷中调用镜像交付的导入入口，验证重开、拒绝和并发互斥。
set -euo pipefail
[[ $# == 1 && $1 =~ ^sha256:[0-9a-f]{64}$ ]] || exit 64
image=$1
volume=$(docker volume create)
# 仅回收本轮新建的测试卷，主失败优先。
cleanup_import() {
    local rc=$?
    if ! docker volume rm "$volume" >/dev/null && (( rc == 0 )); then rc=80; fi
    exit "$rc"
}
trap cleanup_import EXIT
cmd=/usr/local/lib/git-mirror/git-daemon-config.sh
# 使用和文档相同的身份及只读容器边界。
run_import_container() {
    local entry=$1
    shift
    docker run --rm -i --network none --read-only --user 10001:10001 --cap-drop ALL \
        --security-opt no-new-privileges:true --mount "type=volume,source=$volume,target=/var/lib/git-daemon" \
        --entrypoint "$entry" "$image" "$@"
}
result=$(printf 'fixture-sentinel\n' | run_import_container "$cmd" --import-token 2>&1)
[[ $result != *fixture-sentinel* ]]
printf '140.82.114.3 github.com\n' | run_import_container "$cmd" --import-hosts
rc=0
printf '127.0.0.1 github.com\n' | run_import_container "$cmd" --import-hosts || rc=$?
[[ $rc == 1 ]]
run_import_container /bin/bash -ec '
    source /usr/local/lib/git-mirror/lib/foundation.sh
    gm_lock_acquire container exclusive
    rc=0
    printf "replacement\n" | "$1" --import-token || rc=$?
    [[ $rc == 75 ]]
    [[ $(stat -c "%u:%g:%a" "$RUN_ROOT/secrets/github-token") == 10001:10001:600 ]]
    [[ $(<"$RUN_ROOT/secrets/github-token") == fixture-sentinel ]]
    grep -Fxq "140.82.114.3 github.com" "$RUN_ROOT/hosts/github-hosts.snapshot"
' _ "$cmd"
printf 'PASS 新卷导入、失败保留、文件身份和容器锁互斥\n'
