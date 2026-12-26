#!/usr/bin/env bash
# 在托管的非特权 Linux 用户下用运行器自带的 Buildah 生成两份单平台 OCI 归档。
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
builder=(buildah --root "$temp/storage" --runroot "$temp/runroot" --storage-driver vfs)
# 仅清理本轮独占的镜像存储，保留原始失败码。
cleanup_builder() {
    local rc=$? clean=0
    if [[ -d $temp/storage ]]; then
        "${builder[@]}" rmi --all || clean=1
    fi
    rm -rf -- "$temp" || clean=1
    if (( rc == 0 && clean != 0 )); then rc=80; fi
    exit "$rc"
}
trap cleanup_builder EXIT
export HOME=$temp/home XDG_RUNTIME_DIR=$temp/run XDG_CONFIG_HOME=$temp/home/.config
unset DOCKER_HOST DOCKER_CONTEXT GITHUB_TOKEN GH_TOKEN
mkdir -p -m 700 "$XDG_CONFIG_HOME/containers" "$XDG_RUNTIME_DIR" "$temp/context" "$temp/recipe" "$temp/bin"
printf '%s\n' '[aliases]' '"alpine" = "docker.io/library/alpine"' > "$XDG_CONFIG_HOME/containers/registries.conf"
git archive "$sha" -- Dockerfile .dockerignore scripts docker | tar xf - -C "$temp/context"
(cd "$temp/context" && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum) > "$out/context.sha256"
buildah --version
"${builder[@]}" info > "$out/workers.txt"
python3 -c 'import json, sys; sys.exit(0 if json.load(sys.stdin)["host"]["rootless"] is True else 77)' < "$out/workers.txt"
# 使用支持禁用宿主回环的网络驱动。
curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' --retry 3 \
    https://github.com/rootless-containers/slirp4netns/releases/download/v1.3.8/slirp4netns-x86_64 -o "$temp/bin/slirp4netns"
printf '%s  %s\n' ceb1be636223078d3f7bac59ac65dc316b4d8b04291ba2781553c52b8199309a "$temp/bin/slirp4netns" | sha256sum -c -
chmod 700 "$temp/bin/slirp4netns"
export PATH=$temp/bin:$PATH
labels=(--label "org.opencontainers.image.revision=$sha")
if (( pr > 0 )); then labels+=(--label "io.gitdaemon.pr=$pr" --label io.gitdaemon.usage=validation-only); fi
# 只导出本轮生成的镜像，并用发布端的校验器确认平台、运行身份和来源。
build_oci() {
    local role=$1
    "${builder[@]}" build --format oci --platform linux/amd64 --layers --force-rm \
        --network=slirp4netns:allow_host_loopback=false "${labels[@]}" --iidfile "$temp/$role.id" \
        -f "$temp/recipe/Dockerfile" "$temp/context" 2>&1 | tee -a "$out/build.log"
    "${builder[@]}" push --format oci --compression-format gzip "$(<"$temp/$role.id")" "oci-archive:$out/$role.tar"
    PYTHONPATH=ci python3 -B -c 'import release, sys
path, sha, pr = sys.argv[1:]
with open(path, "rb") as image:
    release.validate(image.read(), sha, int(pr) or None)' "$out/$role.tar" "$sha" "$pr"
    sha256sum "$out/$role.tar"
}
cp "$temp/context/Dockerfile" "$temp/recipe/Dockerfile"
build_oci candidate
sed 's/^FROM scratch$/FROM scratch AS runtime/' "$temp/context/Dockerfile" > "$temp/recipe/Dockerfile"
cat tests/docker-dns-tools.Dockerfile >> "$temp/recipe/Dockerfile"
build_oci tools
