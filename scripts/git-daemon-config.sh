#!/usr/bin/env bash

# 只从可信安装层加载共享配置与运行预检，不执行卷内数据。
source "$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/lib/foundation.sh"

# 仅离线导入到固定卷内位置，限制输入体积并在同一目录原子替换。
gm_import_data() (
    local kind=$1 dir target tmp raw size records limit
    RUN_ROOT=${RUN_ROOT:-/var/lib/git-daemon}
    gm_check_identity && gm_check_platform && gm_validate_path "$RUN_ROOT" || return 1
    umask 077
    case "$kind" in
        --import-token) dir=$RUN_ROOT/secrets; target=$dir/github-token; limit=4096 ;;
        --import-hosts) dir=$RUN_ROOT/hosts; target=$dir/github-hosts.snapshot; limit=$GM_HOSTS_MAX_BYTES ;;
        *) return 2 ;;
    esac
    gm_validate_path "$RUN_ROOT/runtime" && gm_validate_path "$dir" || return 1
    mkdir -p -- "$RUN_ROOT/runtime" "$dir" || return 1
    gm_check_private_directory "$dir" || return 1
    gm_lock_acquire container exclusive || return $?
    gm_lock_acquire instance exclusive || return $?
    gm_validate_file "$target" || return 1
    tmp=$(mktemp "$dir/.import.XXXXXXXX") || return 1
    trap 'rm -f -- "$tmp"' EXIT
    head -c "$((limit+1))" > "$tmp" || return 1
    size=$(wc -c < "$tmp") || return 1
    (( size > 0 && size <= limit )) || { gm_error '导入数据为空或超过体积限制'; return 1; }
    if [[ $kind == --import-token ]]; then
        LC_ALL=C grep -aqx '[!-~]\+' "$tmp" || { gm_error '凭据只能包含一行可打印字符'; return 1; }
        IFS= read -r raw < "$tmp" || [[ -n $raw ]] || return 1
        [[ -n $raw ]] && (( size == ${#raw} || size == ${#raw}+1 )) || { gm_error '凭据只能包含一行'; return 1; }
    else
        records=$(gm_hosts_filter_records < "$tmp") || { gm_error '缺少有效的 GitHub 地址'; return 1; }
        gm_hosts_render_snapshot stdin "$(date '+%Y-%m-%dT%H:%M:%S%z')" <<< "$records" > "$tmp" || return 1
        gm_validate_file "$dir/github-hosts.stale" || return 1
    fi
    mv -fT -- "$tmp" "$target" || return 1
    if [[ $kind == --import-hosts ]]; then rm -f -- "$dir/github-hosts.stale" || return 1; fi
    return 0
)

# 向 OpenRC 启动前钩子返回三个已校验的数据行，不导出其他消费者配置或凭据。
gm_daemon_config_main() {
    local install
    local GITHUB_TOKEN=${GITHUB_TOKEN-}
    export -n GITHUB_TOKEN
    # 钩子只传非敏感状态；局部非导出标记复用原有互斥和控制字符校验。
    case "$#:${1-}" in
        1:--import-token|1:--import-hosts) gm_import_data "$1"; return $? ;;
        0:) ;;
        1:--token-state=empty) GITHUB_TOKEN= ;;
        1:--token-state=present) GITHUB_TOKEN=present ;;
        1:--token-state=invalid) GITHUB_TOKEN=$'\n' ;;
        *) gm_error 'daemon 配置入口不接受此参数'; return 2 ;;
    esac
    install=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd) || return 1
    source "$install/git-mirror-recover.sh" || return 1
    gm_prepare_runtime "${RUN_ROOT-/var/lib/git-daemon}" "$install" || return 1
    gm_startup_gate_validate || { gm_error '发布门未由有效容器启动初始化'; return 1; }
    printf '%s\n' "${GM_CONFIG[GIT_PORT]}" "${GM_CONFIG[LISTEN_ADDRESS]}" "${GM_CONFIG[TZ]}"
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    set -euo pipefail
    gm_daemon_config_main "$@"
fi
