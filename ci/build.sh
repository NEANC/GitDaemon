#!/usr/bin/env bash
# 在托管的非特权 Linux 用户下用独立 BuildKit 生成两份单平台 OCI 归档。
set -euo pipefail
[[ $# == 3 && $1 =~ ^[0-9a-f]{40}$ && $2 =~ ^(0|[1-9][0-9]*)$ && $3 == /* ]] || exit 64
sha=$1 pr=$2 out=$3
[[ $UID != 0 && $EUID != 0 && $(uname -sm) == 'Linux x86_64' ]] || exit 77
[[ $(git rev-parse HEAD) == "$sha" ]] || exit 65
command -v newuidmap
command -v newgidmap
[[ $(df -Pk /tmp | awk 'NR==2{print $4}') -ge 5242880 ]] || exit 78
mkdir -p "$out"
temp=$(mktemp -d)
pid= daemon=
# 即使构建失败也关闭这一轮的守护进程，不把清理错误覆盖到原始错误上。
cleanup_builder() {
    local rc=$? clean=0 status=0
    if [[ -n $pid ]]; then
        kill "$pid" || clean=1
        wait "$pid" || status=$?
        # BuildKit 收到 TERM 后也可能返回 1，须同时核实停止原因和进程退出。
        case $status in
            0|143) ;;
            1) grep -Fxq 'buildkitd: got SIGTERM/SIGINT, forcing shutdown' "$out/buildkit.log" || clean=1 ;;
            *) clean=1 ;;
        esac
        if [[ -n $daemon && -d /proc/$daemon ]]; then clean=1; fi
    fi
    rm -rf -- "$temp" || clean=1
    if (( rc == 0 && clean != 0 )); then rc=80; fi
    exit "$rc"
}
trap cleanup_builder EXIT
export HOME=$temp/home XDG_RUNTIME_DIR=$temp/run DOCKER_CONFIG=$temp/empty
unset DOCKER_HOST DOCKER_CONTEXT GITHUB_TOKEN GH_TOKEN
mkdir -m 700 "$HOME" "$XDG_RUNTIME_DIR" "$DOCKER_CONFIG" "$temp/context" "$temp/recipe"
git archive "$sha" -- Dockerfile .dockerignore scripts docker | tar xf - -C "$temp/context"
(cd "$temp/context" && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum) > "$out/context.sha256"
# 下载构建工具并在使用前核对固定摘要。
download_tool() {
    local url=$1 checksum=$2 dest=$3
    curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' --retry 3 "$url" -o "$dest"
    printf '%s  %s\n' "$checksum" "$dest" | sha256sum -c -
}
# 只解包已校验的构建工具。
install_archive() {
    download_tool "$1" "$2" "$temp/tool.tgz"
    tar -xzf "$temp/tool.tgz" -C "$temp"
}
install_archive https://github.com/moby/buildkit/releases/download/v0.35.2/buildkit-v0.35.2.linux-amd64.tar.gz 4c4f173e211d644cc02b04f6af5701d570888edcc28509e2b2835fa1cff49b67
install_archive https://github.com/rootless-containers/rootlesskit/releases/download/v3.4.0/rootlesskit-x86_64.tar.gz 1a0a0f65c557f0a4af408e2843b9d6ffbef7a14b31b97e8a0d1c42a8339a736a
download_tool https://github.com/rootless-containers/slirp4netns/releases/download/v1.3.8/slirp4netns-x86_64 ceb1be636223078d3f7bac59ac65dc316b4d8b04291ba2781553c52b8199309a "$temp/bin/slirp4netns"
chmod 700 "$temp/bin/slirp4netns"
export PATH=$temp/bin:$temp:$PATH
buildkitd --version
rootlesskit --version
export BUILDKIT_HOST=unix://$XDG_RUNTIME_DIR/buildkit.sock
rootlesskit --state-dir="$temp/state" --net=slirp4netns --copy-up=/etc --disable-host-loopback \
    buildkitd --addr "$BUILDKIT_HOST" --oci-worker-snapshotter=native --containerd-worker=false \
    > "$out/buildkit.log" 2>&1 &
pid=$!
for ((i=0; i<60; i++)); do
    if buildctl debug workers > "$out/workers.txt" 2>/dev/null; then break; fi
    kill -0 "$pid" || { cat "$out/buildkit.log"; exit 77; }
    sleep 1
done
buildctl debug workers --verbose | tee "$out/workers.txt"
grep -q 'linux/amd64' "$out/workers.txt"
daemon=$(pgrep -u "$UID" -x buildkitd)
[[ $daemon =~ ^[0-9]+$ && $(readlink "/proc/$daemon/exe") == "$temp/bin/buildkitd" ]]
awk -v uid="$UID" '$1=="Uid:" {print; ok=($2==uid && $3==uid && uid!=0)} END{exit !ok}' "/proc/$daemon/status"
awk -v uid="$UID" '{print} $1==0 && $2==uid && $3==1 {ok=1} END{exit !ok}' "/proc/$daemon/uid_map"
labels=(--opt "label:org.opencontainers.image.revision=$sha")
if (( pr > 0 )); then labels+=(--opt "label:io.gitdaemon.pr=$pr" --opt label:io.gitdaemon.usage=validation-only); fi
# 工具镜像只追加到独立配方，产品归档不会包含 DNS 夹具。
build_oci() {
    local role=$1
    buildctl build --frontend dockerfile.v0 --local context="$temp/context" --local dockerfile="$temp/recipe" \
        --opt platform=linux/amd64 "${labels[@]}" --progress=plain \
        --output "type=oci,oci-mediatypes=true,dest=$out/$role.tar"
    sha256sum "$out/$role.tar"
}
cp "$temp/context/Dockerfile" "$temp/recipe/Dockerfile"
build_oci candidate
sed 's/^FROM scratch$/FROM scratch AS runtime/' "$temp/context/Dockerfile" > "$temp/recipe/Dockerfile"
cat tests/docker-dns-tools.Dockerfile >> "$temp/recipe/Dockerfile"
build_oci tools
buildctl prune --all >/dev/null
