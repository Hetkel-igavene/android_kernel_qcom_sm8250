#!/usr/bin/env bash
# ============================================================
# 保留已经拉取好的 drivers/kernelsu，不再删除、不再 git pull。
# 适合 KSU 没有更新、只想重新编译 Image 的情况。
#
# 用法：
#   ./build-keep-ksu.sh
#   ./build-keep-ksu.sh /path/to/out
# ============================================================
exec "$(dirname "$0")/build.sh" --keep-ksu "$@"
