#!/usr/bin/env bash
set -Eeuo pipefail
src=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
# 第一个参数为候选镜像完整 ID，第二个为尚未创建的证据目录。
[[ $# == 2 && $1 =~ ^sha256:[0-9a-f]{64}$ && -n $2 ]] || exit 64
image=$1 out=$2
umask 077
run=sample-$(cat /proc/sys/kernel/random/uuid)
mkdir -- "$out"
printf '%s\n' "$run" > "$out/run-id"
printf '%s\n' "$image" > "$out/image-id"
export IT_PRODUCT_IMAGE=$image IT_SOURCE_ONLY=1 IT_RUN_ID=$run IT_NETWORK=gm-$run-net
source "$src/tests/test-docker-integration.sh"
# 使用本轮生成的唯一标签回收中断时尚未释放的容器和卷，保留主退出码。
cleanup_fixture() {
    local primary=$? cleanup=0 id ids volumes
    trap - EXIT INT TERM
    set +e
    mkdir -p "$out/cleanup"
    command docker ps -aq --filter "label=gitdaemon.run=$run" > "$out/cleanup/containers-before.txt"
    if [[ $? != 0 ]]; then cleanup=1; fi
    ids=$(cat "$out/cleanup/containers-before.txt")
    for id in $ids; do
        command docker inspect "$id" >> "$out/cleanup/inspect.json" 2>> "$out/cleanup/errors.txt" || cleanup=1
        command docker logs "$id" > "$out/cleanup/$id.log" 2>&1 || cleanup=1
        if [[ -n ${name:-} && $(command docker inspect -f '{{.Name}}' "$id") == "/$name" ]]; then
            command docker cp "$id:/var/lib/git-daemon/." "$out/cleanup/$id-data" >> "$out/cleanup/copy.log" 2>&1 || cleanup=1
        fi
        command docker rm -f "$id" >> "$out/cleanup/deleted.txt" 2>> "$out/cleanup/errors.txt" || cleanup=1
    done
    command docker volume ls -q --filter "label=gitdaemon.run=$run" > "$out/cleanup/volumes-before.txt" || cleanup=1
    volumes=$(cat "$out/cleanup/volumes-before.txt")
    for id in $volumes; do
        command docker volume rm "$id" >> "$out/cleanup/deleted.txt" 2>> "$out/cleanup/errors.txt" || cleanup=1
    done
    command docker ps -aq --filter "label=gitdaemon.run=$run" > "$out/cleanup/containers-after.txt" || cleanup=1
    command docker volume ls -q --filter "label=gitdaemon.run=$run" > "$out/cleanup/volumes-after.txt" || cleanup=1
    if [[ -s $out/cleanup/containers-after.txt || -s $out/cleanup/volumes-after.txt ]]; then cleanup=1; fi
    rmdir "$TEST_ROOT" 2>> "$out/cleanup/errors.txt" || cleanup=1
    printf 'PRIMARY_EXIT=%s\nCLEANUP_EXIT=%s\n' "$primary" "$cleanup" > "$out/exit-status.txt"
    if [[ $primary != 0 ]]; then exit "$primary"; fi
    exit "$cleanup"
}
trap cleanup_fixture EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# 提取真实采样器，仅替换容器启动边界，不模拟进程数据。
docker() {
    local prev='' arg
    for arg in "$@"; do
        if [[ $prev == -c && $arg == *'marked=0'* ]]; then
            printf '%s\n' "$arg" > "$out/sampler.sh"
        fi
        prev=$arg
    done
    return 0
}
c2_scene_start_sampler firstsync
unset -f docker
cat > "$out/git-mirror-sync.sh" <<'EOF'
#!/bin/bash
sleep 60 &
child=$!
trap 'kill -TERM "$child" 2>/dev/null; wait "$child"; exit 0' TERM
wait "$child"
EOF
cat > "$out/parent.sh" <<'EOF'
#!/bin/bash
bash /var/lib/git-daemon/git-mirror-sync.sh &
child=$!
trap 'kill -TERM "$child"; wait "$child"; exit 0' TERM
wait "$child"
EOF
cat > "$out/driver.sh" <<'EOF'
#!/bin/bash
set -u
root=/var/lib/git-daemon
mkdir -p "$root/runtime"
setsid bash "$root/parent.sh" &
task=$!
for ((i=0;i<16;i++)); do sleep 60 & done
sh "$root/sampler.sh" &
sleep .5
printf 'TASK_PGID=%s PID1=%s START=%s\n' "$task" "$$" "$EPOCHREALTIME" > "$root/order.txt"
: > "$root/c2-signal"
sleep .15
if [[ $1 != residual ]]; then
    kill -TERM "$task"
    wait "$task"
    remaining=0
    for d in /proc/[0-9]*; do
        if IFS= read -r stat < "$d/stat"; then
            rest=${stat##*) }
            read -r state ppid pgid rest <<< "$rest"
            if [[ $pgid == "$task" ]]; then
                printf 'RESIDUAL pid=%s state=%s pgid=%s\n' "${d##*/}" "$state" "$pgid" >> "$root/order.txt"
                remaining=$((remaining+1))
            fi
        fi
    done
    printf 'GROUP_MEMBERS=%s PID1=%s TIME=%s\n' "$remaining" "$$" "$EPOCHREALTIME" >> "$root/order.txt"
fi
sleep "$2"
printf 'PID1_EXIT=%s TIME=%s\n' "$$" "$EPOCHREALTIME" >> "$root/order.txt"
exit 0
EOF
opts=(--network none --read-only --cap-drop ALL --security-opt no-new-privileges --user 10001:10001 --label gitdaemon.run="$run")
failures=0
for scene in short medium long residual; do
    case "$scene" in short) window=.02 ;; medium) window=.05 ;; *) window=.2 ;; esac
    vol=gm-$run-$scene
    name=$vol
    mkdir "$out/$scene"
    command docker volume create --label gitdaemon.run="$run" "$vol" > "$out/$scene/volume.txt"
    command docker create -i "${opts[@]}" --name "$name-input" -v "$vol:/var/lib/git-daemon" --entrypoint /bin/busybox "$image" tar -xf - -C /var/lib/git-daemon > "$out/$scene/input-id.txt"
    if [[ ${C2_TEST_ABORT:-} == after-create ]]; then exit 91; fi
    tar -C "$out" -cf - sampler.sh parent.sh git-mirror-sync.sh driver.sh | command docker start -ai "$name-input"
    command docker inspect "$name-input" > "$out/$scene/input-inspect.json"
    command docker rm "$name-input" > "$out/$scene/input-delete.txt"
    command docker create "${opts[@]}" --name "$name" -v "$vol:/var/lib/git-daemon" -v "$vol:/prod:ro" --entrypoint bash "$image" /var/lib/git-daemon/driver.sh "$scene" "$window" > "$out/$scene/id.txt"
    start_rc=0
    command docker start -a "$name" > "$out/$scene/container.log" 2>&1 || start_rc=$?
    command docker inspect "$name" > "$out/$scene/inspect.json"
    command docker cp "$name:/var/lib/git-daemon/c2-sample.txt" "$out/$scene/timeline.txt"
    command docker cp "$name:/var/lib/git-daemon/order.txt" "$out/$scene/order.txt"
    C2_TIMELINE=$out/$scene/timeline.txt
    C2_FACT_FILE=$out/$scene/facts.txt
    c2_scene_analyze
    grep -q "pre_haspid1=1 .*pre_deep=1 " "$C2_FACT_FILE"
    grep -q "uid_bad=0$" "$C2_FACT_FILE"
    rc=0; c2_assert_reclaimed_behavior || rc=$?
    expected=0
    if [[ $scene == residual ]]; then expected=1; fi
    order_rc=0
    if [[ $scene != residual ]]; then
        grep -q '^GROUP_MEMBERS=0 PID1=1 ' "$out/$scene/order.txt" || order_rc=$?
    fi
    printf 'SCENE=%s WINDOW=%s ASSERT_EXIT=%s EXPECTED=%s ORDER_EXIT=%s START_EXIT=%s\n' "$scene" "$window" "$rc" "$expected" "$order_rc" "$start_rc" | tee "$out/$scene/result.txt"
    if [[ $rc != "$expected" || $order_rc != 0 || $start_rc != 0 ]]; then failures=$((failures+1)); fi
    command docker rm "$name" > "$out/$scene/delete-container.txt"
    command docker volume rm "$vol" > "$out/$scene/delete-volume.txt"
done
command docker ps -aq --filter label=gitdaemon.run="$run" > "$out/residual-containers.txt"
command docker volume ls -q --filter label=gitdaemon.run="$run" > "$out/residual-volumes.txt"
sha256sum "$out"/*.sh "$out"/*/timeline.txt "$src/tests/test-docker-integration.sh" > "$out/sha256.txt"
[[ ! -s $out/residual-containers.txt && ! -s $out/residual-volumes.txt ]]
printf 'FAILURES=%s\n' "$failures" | tee "$out/status.txt"
[[ $failures == 0 ]]
