#!/usr/bin/env bash
# 验证全量入口在触碰宿主资源前拒绝非法轮次、缺失产物和错误身份。
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
driver=$root/ci/full.sh
[[ -f $driver ]] || { echo 'FAIL 缺少可重放的全量入口'; exit 1; }
# 负例固定错误类型，避免把缺命令或脚本语法错误视为拒绝成功。
expect_exit() {
    local expected=$1 rc=0
    shift
    bash "$driver" "$@" || rc=$?
    [[ $rc == "$expected" ]]
}
expect_exit 64 '../escape' /missing /missing
expect_exit 64 toolongrunid /missing /missing
expect_exit 64 good relative /missing
expect_exit 66 good /missing /missing
if [[ $EUID != 0 ]]; then expect_exit 77 good "$driver" "$driver"; fi
echo 'PASS full 参数、归档与身份边界'
