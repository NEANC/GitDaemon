#!/usr/bin/env bash
# 显式执行 bash tests/test-docker-recovery-reader.sh sha256:... 新证据目录
# 隔离本地 Git 上游和客户端，只对本轮创建的卷写入损坏对象。
set -Eeuo pipefail
image=${1:-} out=${2:-}
[[ $# == 2 && $image =~ ^sha256:[0-9a-f]{64}$ && -n $out ]] || exit 64
umask 077
mkdir -- "$out"
cd "$out"
run=gm-reader-$(cat /proc/sys/kernel/random/uuid)
root=/var/lib/git-daemon
container=
safe=(--network none --read-only --user 10001:10001 --cap-drop ALL --security-opt no-new-privileges)
printf '%s\n%s\n' "$run" "$image" > identity
[[ $(docker image inspect --format '{{.Id}}' "$image") == "$image" ]]
docker volume create --label "gitdaemon.reader=$run" "$run" > volume.name
docker volume inspect "$run" > volume.json
[[ $(docker volume inspect -f '{{index .Labels "gitdaemon.reader"}}' "$run") == "$run" ]]
# 仅在身份和标签仍匹配时移除本轮服务和数据卷。
cleanup() {
    local rc=$? result=0
    trap - EXIT
    set +e
    if [[ -n $container ]]; then
        docker logs "$container" > service.log 2>&1 || result=1
        docker inspect -f '{{.Id}} {{.Image}} {{index .Config.Labels "gitdaemon.reader"}}' "$container" > container.final &&
            [[ $(<container.final) == "$container $image $run" ]] &&
            docker rm -f "$container" > removed.container || result=1
    fi
    docker volume inspect "$run" > volume.final && cmp volume.json volume.final &&
        docker ps -aq --filter "volume=$run" > references && [[ ! -s references ]] &&
        docker volume rm "$run" > removed.volume || result=1
    docker ps -aq --filter "label=gitdaemon.reader=$run" > containers.after && [[ ! -s containers.after ]] || result=1
    docker volume ls -q --filter "label=gitdaemon.reader=$run" > volumes.after && [[ ! -s volumes.after ]] || result=1
    printf 'test=%s cleanup=%s\n' "$rc" "$result" | tee result
    sha256sum -- * > .sha256 && sha256sum -c .sha256 >/dev/null || result=1
    (( rc == 0 )) || exit "$rc"
    exit "$result"
}
trap cleanup EXIT
trap 'echo "failed line $LINENO" >&2' ERR
safe+=(-v "$run:$root" --label "gitdaemon.reader=$run")
docker run --rm -i "${safe[@]}" --entrypoint bash "$image" -se > seed <<'SEED'
cd "$RUN_ROOT"
umask 077
git init -q -b main upstream
cd upstream
dd if=/dev/urandom of=payload bs=1048576 count=32 2>/dev/null
git add payload
git -c user.name=fixture -c user.email=test@example.invalid commit -qm seed
git rev-parse HEAD
git rev-parse HEAD:payload
# 直接预置独立裸库，保留产品的 HTTPS 地址检查，不通过 Git 配置改写上游。
git clone -q --bare --no-local . "$RUN_ROOT/repos/owner/repo.git"
git -C "$RUN_ROOT/repos/owner/repo.git" remote set-url origin https://github.com/owner/repo.git
SEED
head=$(head -1 seed)
container=$(docker create "${safe[@]}" -e REPOS=owner/repo -e ENABLE_CRON=no -e ENABLE_HOSTS_UPDATE=no "$image")
[[ $container =~ ^[a-f0-9]{64}$ ]]
# 以服务身份在同一隔离容器中执行检查。
inside() { docker exec -i "$container" bash -e -o pipefail -c 'cd "$RUN_ROOT"; '"$1"; }
# 每次启动都要看到对应轮次的就绪记录。
ready() {
    local i expected=$1
    for ((i=0;i<120;i++)); do
        if [[ $(docker logs "$container" 2>&1 | grep -c '容器前台就绪') == "$expected" ]]; then return 0; fi
        [[ $(docker inspect -f '{{.State.Running}}' "$container") == true ]] || break
        sleep 1
    done
    return 1
}
docker start "$container"
ready 1
inside 'test -f repos/owner/repo.git/git-daemon-export-ok'
inside 'cat runtime/generation; stat -c %d-%i repos/owner/repo.git; git -C repos/owner/repo.git rev-parse HEAD; cat state/repos/owner/repo.state' > before
[[ $(sed -n '3p' before) == "$head" ]]
# Git v0，跳过广告包与 NAK，限速读入未封装的 PACK，最后用 Git 校验对象。
inside 'timeout 120 bash -se' > transfer 2> reader.err <<'READ' &
set -o pipefail
exec 3<>/dev/tcp/127.0.0.1/9418
request='git-upload-pack /owner/repo.git'
host='host=127.0.0.1'
printf '%04x%s\0%s\0' "$((6+${#request}+${#host}))" "$request" "$host" >&3
while IFS= read -r -N4 len <&3; do
    [[ $len != 0000 ]] || break
    dd bs=1 count=$((16#$len-4)) <&3 >/dev/null 2>/dev/null
done
oid=$(git -C upstream rev-parse HEAD)
want="want $oid no-progress"
printf '%04x%s\n00000009done\n' "$((5+${#want}))" "$want" >&3
IFS= read -r -N8 ack <&3
[[ $ack == $'0008NAK\n' ]]
for ((i=0;i<400;i++)); do
    dd bs=65536 count=1 iflag=fullblock <&3 >> received.pack 2>/dev/null
    [[ $(stat -c %s received.pack) == $(((i+1)*65536)) ]]
    [[ ! -e fast ]] || break
    sleep 0.08
done
cat <&3 >> received.pack
stat -c %s received.pack
git init -q --bare client.git
git -C client.git index-pack --strict --stdin < received.pack
git -C client.git update-ref refs/heads/main "$oid"
git -C client.git fsck --full
git -C client.git rev-parse "$oid:payload"
READ
reader=$!
for ((i=0;i<60;i++)); do
    if inside '[[ -s received.pack && $(head -c4 received.pack) == PACK ]]'; then break; fi
    kill -0 "$reader"
    sleep 0.25
done
inside '[[ $(head -c4 received.pack) == PACK ]]
# 同时采样传输字节数和上传进程，排除已结束的读取。
sample() {
    read -r clock _ < /proc/uptime
    printf "%s %s " "$clock" "$(stat -c %s received.pack)"
    busybox pgrep -f "^(/[^ ]*/)?git( |-)upload-pack "
}
sample
sleep 0.35
sample' > samples
awk 'NR==1 {a=$2;p=$3} END {exit !(NR==2 && $2>a && $3==p && NF==3)}' samples
inside 'source /usr/local/bin/git-mirror-entrypoint
prepare_environment
source "$INSTALL_ROOT/git-mirror-recover.sh"
gm_prepare_runtime "$RUN_ROOT" "$INSTALL_ROOT"
gm_startup_gate_validate
dir=repos/owner/repo.git
umask 077
mkdir -p "$dir/objects/aa"
(set -C; printf broken > "$dir/objects/aa/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
gm_startup_run_repo owner/repo check || exit $?
gm_startup_run_repo owner/repo recovery || exit $?
gm_repo_copy_validate "$RUN_ROOT/$dir" "$(stat -c %d-%i "$dir")" || exit 1
cat state/repos/owner/repo.state state/replacements/owner/repo.state
test ! -e "$dir/git-daemon-export-ok"
stat -c %d-%i "$dir"' > during
grep -Fx 'reason=readers_unknown' during
grep -Fx 'phase=unpublished' during
grep -Fx 'health=corrupt' during
grep -Fx 'reason=object_damage' during
grep -Fx 'published=no' during
[[ $(tail -1 during) == "$(sed -n '2p' before)" ]]
inside 'read -r clock _ < /proc/uptime
printf "%s %s " "$clock" "$(stat -c %s received.pack)"
busybox pgrep -f "^(/[^ ]*/)?git( |-)upload-pack "
touch fast' >> samples
awk 'NR==2 {b=$2;p=$3} END {exit !(NR==3 && $2>b && $3==p && NF==3)}' samples
wait "$reader"
[[ $(tail -1 transfer) == "$(tail -1 seed)" ]]
docker kill "$container" > killed
docker start "$container"
ready 2
# 重启后允许隔离旧仓库，断网无法重建时绝不能重新开放损坏数据。
inside 'cat runtime/generation
journal=state/replacements/owner/repo.state
operation=$(busybox sed -n "s/^operation=//p" "$journal")
stat -c %d-%i "quarantine/$operation/repo.git"
cat state/repos/owner/repo.state "$journal"
test ! -e repos/owner/repo.git/git-daemon-export-ok
if denied=$(LC_ALL=C git ls-remote git://127.0.0.1/owner/repo.git HEAD 2>&1); then exit 1; fi
printf "%s\n" "$denied"
[[ $denied == *"not exported"* || $denied == *"access denied"* || $denied == *"no such repository"* ]]' > after
[[ $(head -1 after) != "$(head -1 before)" && $(sed -n '2p' after) == "$(sed -n '2p' before)" ]]
grep -Fx 'phase=candidate_building' after
grep -Fx 'published=no' after
