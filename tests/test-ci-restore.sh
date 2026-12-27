#!/usr/bin/env bash
# 使用两个新命名卷演练停机备份和异卷恢复，所有读写和 Git 请求均在隔离容器内完成。
set -euo pipefail
[[ $# == 1 && $1 =~ ^sha256:[0-9a-f]{64}$ ]] || exit 64
image=$1
base=(--network none --read-only --user 10001:10001 --cap-drop ALL --security-opt no-new-privileges:true)
root=/var/lib/git-daemon
original=$(docker volume create)
restored= service=
# 只释放本次取得的 ID 和新建卷，不触碰 Compose 实例或其他数据。
cleanup_restore() {
    local rc=$? failed=0
    if [[ -n $service ]]; then docker rm -f "$service" >/dev/null || failed=1; fi
    if [[ -n $restored ]]; then docker volume rm "$restored" >/dev/null || failed=1; fi
    docker volume rm "$original" >/dev/null || failed=1
    if (( rc == 0 && failed )); then rc=80; fi
    exit "$rc"
}
trap cleanup_restore EXIT
restored=$(docker volume create)
# 辅助进程复用产品身份和单卷约束，通过管道传递整卷归档。
volume_command() {
    local volume=$1
    shift
    docker run --rm -i "${base[@]}" --mount "type=volume,source=$volume,target=$root" \
        --entrypoint /bin/bash "$image" -ec "$@"
}
# 新建可复查的单提交缓存，保留真实 GitHub 地址，断网启动只能依靠本地副本。
oid=$(volume_command "$original" '
    umask 077
    repo=$RUN_ROOT/repos/fixture/restore.git
    git init -q --bare --initial-branch=main "$repo"
    git --git-dir="$repo" remote add origin https://github.com/fixture/restore.git
    tree=$(git --git-dir="$repo" mktree </dev/null)
    head=$(printf "restore-check\n" | git -c user.name=fixture -c user.email=fixture@example.invalid --git-dir="$repo" commit-tree "$tree")
    git --git-dir="$repo" update-ref refs/heads/main "$head"
    printf "%s\n" "$head"
' </dev/null)
[[ $oid =~ ^[0-9a-f]{40}$ ]]
# 两次都等待真实入口完成恢复和离线同步，随后从本机回环地址读取实际引用。
check_service() {
    local volume=$1 i
    service=$(docker run -d "${base[@]}" --mount "type=volume,source=$volume,target=$root" \
        -e REPOS=fixture/restore -e ENABLE_CRON=no -e ENABLE_HOSTS_UPDATE=no "$image")
    for ((i=0; i<120; i++)); do
        if docker logs "$service" 2>&1 | grep -F '容器前台就绪' >/dev/null; then break; fi
        [[ $(docker inspect --format '{{.State.Running}}' "$service") == true ]] || break
        sleep 1
    done
    if ! docker logs "$service" 2>&1 | grep -F '容器前台就绪' >/dev/null; then
        docker logs --tail 30 "$service" >&2
        return 1
    fi
    docker exec "$service" bash -ec '
        # exec 不继承入口进程导出的变量，运维命令需要卷内独立的用户目录。
        [[ $HOME == "$RUN_ROOT/home" && -d $HOME && -w $HOME ]] || { echo "运维入口的 HOME 未指向卷内用户目录" >&2; exit 1; }
        url=git://127.0.0.1:9418/fixture/restore.git
        [[ $(git ls-remote "$url" HEAD | cut -f1) == "$1" ]]
        [[ $(stat -c "%u:%g" "$RUN_ROOT/config/installation.conf") == 10001:10001 ]]
        git --git-dir="$RUN_ROOT/repos/fixture/restore.git" fsck --full
        if [[ $2 == restored ]]; then
            git clone -q "$url" "$RUN_ROOT/tmp/reader"
            [[ $(git -C "$RUN_ROOT/tmp/reader" rev-parse HEAD) == "$1" ]]
            if output=$(LC_ALL=C git -C "$RUN_ROOT/tmp/reader" push origin HEAD:refs/heads/forbidden 2>&1); then exit 1; fi
            [[ $output == *"remote error: service not enabled: /fixture/restore.git"* ]]
            refs=$(git ls-remote "$url" HEAD refs/heads/forbidden)
            [[ $refs == "$(printf "%s\tHEAD" "$1")" ]]
        fi
    ' _ "$oid" "$2"
    docker stop --time 30 "$service" >/dev/null
    [[ $(docker inspect --format '{{.State.ExitCode}}' "$service") == 0 ]]
    docker rm "$service" >/dev/null
    service=
    printf 'PASS %s HEAD=%s\n' "$2" "$oid"
}
check_service "$original" original
volume_command "$original" 'cd "$RUN_ROOT"; busybox tar cf - .' </dev/null |
    volume_command "$restored" 'cd "$RUN_ROOT"; busybox tar xf -'
check_service "$restored" restored
