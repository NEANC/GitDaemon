#!/usr/bin/env bash
# 由可信宿主编排器在独立网络和挂载命名空间内验证两个已构建的镜像归档。
set -eo pipefail
[[ $# == 3 && $1 =~ ^[A-Za-z0-9-]{1,10}$ && $2 == /* && $3 == /* ]] || exit 64
[[ -f $2 && -f $3 && ! -L $2 && ! -L $3 ]] || exit 66
[[ $EUID == 0 && $UID == 0 ]] || exit 77
run=$1 product=$2 tools=$3
root=$(cd "$(dirname "$0")/.." && pwd -P)
cd "$root"
[[ -f input-git-state.txt && $(stat -c %u .) == 0 ]] || exit 77
source "$root/tests/docker-validation-carrier.sh"
base=$(carrier_state_root)/$run
runtime=$(carrier_runtime_root)/$run
inputs=/var/lib/gitdaemon-input-$run
[[ ! -e $base && ! -e $runtime && ! -e $inputs ]] || exit 73
mkdir -m 755 "$inputs"
profile=$inputs/profile.tsv
approval=$inputs/approval.tsv
att=$inputs/offline.txt
state=$base/state.tsv
manifest=$inputs/manifest.tsv
uid=$(id -u gmtest)
gid=$(id -g gmtest)
[[ $uid != 0 && $gid != 0 ]] || exit 77
expires=$(($(date +%s)+21600))
export IT_HOST_TOOLS=${IT_HOST_TOOLS:-/}
cat > "$profile" <<EOF
schema_version	1
run_id	$run
cidr	140.82.112.0/24
gateway	140.82.112.1
P	140.82.112.10
U	140.82.112.11
X	140.82.112.12
D	140.82.112.13
N	140.82.112.14
network_name	gm-$run-m-net
bridge	m$run
EOF
# 记录确定的源码、归档及执行身份，清单留在私有 daemon 生命周期之外。
write_approval() {
    local src prod_id tool_id
    src=$(carrier_source_sha256 "$root")
    prod_id=$(carrier_archive_image_id "$product")
    tool_id=$(carrier_archive_image_id "$tools")
    printf 'schema_version\t1\nrun_id\t%s\nexpires_at_epoch\t%s\n' "$run" "$expires"
    printf 'host_machine_id\t%s\nhost_boot_id\t%s\n' "$(carrier_host_machine_id)" "$(carrier_host_boot_id)"
    printf 'runner_user\tgmtest\nrunner_uid\t%s\nrunner_gid\t%s\n' "$uid" "$gid"
    printf 'source_dir\t%s\nsource_sha256\t%s\n' "$root" "$src"
    printf 'product_image_id\t%s\ntools_image_id\t%s\n' "$prod_id" "$tool_id"
    printf 'product_archive\t%s\nproduct_archive_sha256\t%s\n' "$product" "$(carrier_path_sha256 "$product")"
    printf 'tools_archive\t%s\ntools_archive_sha256\t%s\n' "$tools" "$(carrier_path_sha256 "$tools")"
    printf 'mapping_profile_sha256\t%s\ndockerd_sha256\t%s\n' "$(carrier_path_sha256 "$profile")" "$(carrier_dockerd_sha256)"
    printf 'storage_driver\tvfs\nallowed_mode\tfull\nallowed_order\tnone\n'
}

# 只使用核验过的真实 holder 及私有 socket 数据生成 runner 输入。
write_manifest() {
    carrier_state_load "$state"
    carrier_holder_verify "$state"
    nsenter --target "$CS_HOLDER_PID" --net -- ip -4 route show > "$att"
    nsenter --target "$CS_HOLDER_PID" --net -- ip -6 route show >> "$att"
    if grep -q '^default ' "$att"; then return 77; fi
    printf 'schema_version\t2\nprofile\tisolated-netns\nrun_id\t%s\nexpires_at_epoch\t%s\n' "$run" "$expires"
    printf 'machine_id\t%s\nboot_id\t%s\noffline_attestation_sha256\t%s\n' "$CS_MACHINE_ID" "$CS_BOOT_ID" "$(carrier_path_sha256 "$att")"
    printf 'runner_user\tgmtest\nrunner_uid\t%s\nrunner_gid\t%s\n' "$uid" "$gid"
    printf 'source_dir\t%s\nsource_sha256\t%s\nrunner_entry\ttests/test-docker-network.sh\n' "$root" "$CARRIER_SOURCE_SHA256"
    printf 'docker_endpoint\t%s\ndaemon_id\t%s\nsocket_realpath\t%s\n' "$CS_ENDPOINT" "$CS_DAEMON_ID" "$CS_SOCKET_REALPATH"
    printf 'socket_device\t%s\nsocket_inode\t%s\nsocket_uid\t%s\nsocket_gid\t%s\n' "$CS_SOCKET_DEVICE" "$CS_SOCKET_INODE" "$CS_SOCKET_UID" "$CS_SOCKET_GID"
    printf 'product_image_id\t%s\ntools_image_id\t%s\nmapping_profile_sha256\t%s\n' "$CARRIER_PRODUCT_IMAGE_ID" "$CARRIER_TOOLS_IMAGE_ID" "$CARRIER_MAPPING_PROFILE_SHA256"
    printf 'holder_pid\t%s\nholder_start_ticks\t%s\nnetns_device\t%s\nnetns_inode\t%s\nmntns_device\t%s\nmntns_inode\t%s\n' "$CS_HOLDER_PID" "$CS_HOLDER_START" "$CS_NET_DEVICE" "$CS_NET_INODE" "$CS_MNT_DEVICE" "$CS_MNT_INODE"
    printf 'carrier_state_sha256\t%s\n' "$(carrier_path_sha256 "$state")"
}

# 业务交接前失败时只回收本轮已核验的私有进程和目录。
rollback_preflight() {
    local rc=$?
    if [[ -f $state && -d $runtime && ! -e $base/evidence ]]; then
        if carrier_holder_verify "$state"; then
            carrier_create_rollback "$CS_HOLDER_PID" "$CS_DOCKERD_PID" "$base" "$runtime" || rc=80
        else
            printf '无法确认载体身份，请保留状态并复核 %s\n' "$state" >&2
            rc=80
        fi
    fi
    exit "$rc"
}

write_approval > "$approval"
chmod 600 "$approval"
chmod 644 "$profile"
carrier_host_inventory "$approval" "$base" before
carrier_create "$approval" "$base"
trap rollback_preflight EXIT
write_manifest > "$manifest"
chmod 644 "$manifest" "$att"
carrier_run "$state" "$manifest" "$att" "$profile" full "$base/evidence" none
cat "$base/evidence/control/mapping-full-summary.tsv"
