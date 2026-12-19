#!/usr/bin/env bash
# 验证旧配置、上游限制和非 root 导入的真实拒绝行为。
set -uo pipefail
umask 077
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source "$root/scripts/git-mirror-sync.sh"
work=$(mktemp -d) || exit 1
trap 'rm -rf -- "$work"' EXIT
export TZ=UTC RUN_ROOT=$work/data LOG_FILE=$work/sync.log
unset GITHUB_TOKEN GITHUB_TOKEN_FILE
failed=0

# 每个场景隔离环境，累计所有失败以便独立复验。
check_boundary() {
    if ( "$@" ); then printf 'PASS %s\n' "$1"; else printf 'FAIL %s\n' "$1"; failed=$((failed+1)); fi
}

# 旧变量即便为空也必须告知操作者删除，不能泄漏值。
legacy_env() {
    local key msg
    for key in ENABLE_SSH SSH_KEY SSH_AUTH_SOCK; do
        export "$key=private-sentinel"
        msg=$(gm_load_config "$work/none" 2>&1) && return 1
        [[ $msg == *"$key"* && $msg == *删除* && $msg != *private-sentinel* ]] || return 1
        unset "$key"
    done
    msg=$(bash "$root/scripts/deploy-git-mirror.sh" --ssh-key=private-sentinel 2>&1) && return 1
    [[ $msg == *删除* && $msg != *private-sentinel* ]] || return 1
    gm_load_config "$work/none"
}

# 使用本地裸仓库检查错误来源在修改引用配置之前就被拒绝。
reject_untrusted_origin() {
    local dir=$work/mirror.git url
    git init --bare -q "$dir" && git init --bare -q "$work/local.git" || return 1
    git --git-dir="$dir" remote add origin "$work/local.git" || return 1
    GM_TRANSPORT_SEQUENCE=(system)
    for url in "$work/local.git" https://github.com/other/repo.git; do
        git --git-dir="$dir" remote set-url origin "$url" || return 1
        git --git-dir="$dir" config remote.origin.fetch '+refs/heads/keep:refs/heads/keep' || return 1
        GM_TRANSPORT_SEQUENCE=()
        update_repo owner/repo "$dir" '' && return 1
        [[ $(git --git-dir="$dir" config remote.origin.fetch) == '+refs/heads/keep:refs/heads/keep' ]] || return 1
    done
    git --git-dir="$dir" remote set-url origin https://github.com/owner/repo.git || return 1
    git --git-dir="$dir" config url.file://local/.insteadOf https://github.com/ || return 1
    update_repo owner/repo "$dir" '' && return 1
    [[ $(git --git-dir="$dir" config remote.origin.fetch) == '+refs/heads/keep:refs/heads/keep' ]]
}

# 导入命令使用固定目标，禁止凭据回显，失败保留上一版。
import_private_data() {
    local cmd=$root/scripts/git-daemon-config.sh token=$RUN_ROOT/secrets/github-token snap=$RUN_ROOT/hosts/github-hosts.snapshot msg
    mkdir -p "$RUN_ROOT" || return 1
    msg=$(printf 'input-sentinel\n' | bash "$cmd" --import-token 2>&1) || return 1
    [[ $msg != *input-sentinel* && -f $token && $(<"$token") == input-sentinel && $(stat -c %a "$token") == 600 ]] || return 1
    printf 'two\nlines\n' | bash "$cmd" --import-token && return 1
    [[ $(<"$token") == input-sentinel ]] || return 1
    printf '140.82.114.3 github.com\n' | bash "$cmd" --import-hosts || return 1
    grep -qx '140.82.114.3 github.com' "$snap" || return 1
    printf '127.0.0.1 github.com\n' | bash "$cmd" --import-hosts && return 1
    grep -qx '140.82.114.3 github.com' "$snap" || return 1
    printf original > "$work/external"
    rm "$token" && ln -s "$work/external" "$token" || return 1
    printf 'new\n' | bash "$cmd" --import-token && return 1
    [[ $(<"$work/external") == original ]]
}

check_boundary legacy_env
check_boundary reject_untrusted_origin
check_boundary import_private_data
exit "$failed"
