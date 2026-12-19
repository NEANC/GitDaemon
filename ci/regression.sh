#!/usr/bin/env bash
# 用候选镜像和临时命名卷运行离线回归；实机网络集成由 full.sh 单独执行。
set -euo pipefail
[[ $# == 1 && $1 =~ ^sha256:[0-9a-f]{64}$ ]] || exit 64
cd "$(dirname "$0")/.."
volume=$(docker volume create)
# 保留主失败，并让清理失败阻止后续发布。
cleanup_regression() {
    local status=$?
    docker volume rm "$volume" >/dev/null || { if (( status == 0 )); then status=80; fi; }
    exit "$status"
}
trap cleanup_regression EXIT
tar -cf - docker tests Dockerfile compose.yml .dockerignore README.md |
    docker run --rm -i --read-only --network none --user 10001:10001 --cap-drop ALL \
        --security-opt no-new-privileges --mount "type=volume,source=$volume,target=/var/lib/git-daemon" \
        --entrypoint /bin/bash "$1" -ec '
        umask 077
        cd /var/lib/git-daemon
        unset RUN_ROOT INSTALL_ROOT
        export HOME=$PWD TMPDIR=$PWD/tmp
        mkdir src tmp tools
        for tool in awk find sed ps tr cut xargs; do
            if ! command -v "$tool" >/dev/null; then ln -s /bin/busybox "tools/$tool"; fi
        done
        export PATH=$PWD/tools:$PATH
        cd src
        busybox tar xf -
        # 回归使用候选内的交付脚本，重新安装测试将自行生成与临时路径对应的安装记录。
        cp -R /usr/local/lib/git-mirror scripts
        rm -f scripts/installation.conf scripts/service-capabilities.conf
        bash tests/test-git-mirror.sh --static-only
    '
