#!/usr/bin/env bash
set -euo pipefail

# ============================================================
# penrose / lineage20 Image 编译脚本
#
# 默认行为：
#   1. 删除 drivers/kernelsu
#   2. 从 backslashxx/KernelSU 重新拉取最新 KSU
#   3. 把 kernel/ 复制回 drivers/kernelsu
#   4. 编译带 KSU 的 Image
#
# 用法：
#   ./build.sh                     # 默认输出到 ../compare/kbuild/out-penrose-ksu
#   ./build.sh /path/to/out        # 指定输出目录
#   JOBS=24 ./build.sh             # 指定并发
#
# 保留 KSU 的版本见：
#   ./build-keep-ksu.sh
#
# 可用环境变量：
#   SRC        源码目录，默认就是脚本所在目录
#   OUT        输出目录
#   DEFCONFIG  默认 penrose_defconfig
#   TOOLCHAIN  默认 /home/kaiser/ZyC-Clang/bin
#   KSU_REPO   本地 KernelSU git 仓库
#   KSU_URL    KernelSU 远程地址
#   JOBS       编译并发数
# ============================================================

ROOT="$(cd "$(dirname "$0")" && pwd)"
WORKSPACE="$(cd "$ROOT/.." && pwd)"

SRC="${SRC:-$ROOT}"
OUT="${OUT:-$WORKSPACE/compare/kbuild/out-penrose-ksu}"
DEFCONFIG="${DEFCONFIG:-penrose_defconfig}"
TOOLCHAIN="${TOOLCHAIN:-/home/kaiser/ZyC-Clang/bin}"
KSU_REPO="${KSU_REPO:-$WORKSPACE/compare/tmp/KernelSU}"
KSU_URL="${KSU_URL:-https://github.com/backslashxx/KernelSU}"
JOBS="${JOBS:-$(nproc)}"
KEEP_KSU=0

usage() {
  sed -n '4,30p' "$0"
}

for arg in "$@"; do
  case "$arg" in
    -h|--help)
      usage
      exit 0
      ;;
    --keep-ksu)
      KEEP_KSU=1
      ;;
    *)
      OUT="$arg"
      ;;
  esac
done

export PATH="$TOOLCHAIN:$PATH"

echo "============================================================"
echo " penrose lineage20 Image 编译"
echo " 源码    : $SRC"
echo " 分支    : $(git -C "$SRC" branch --show-current 2>/dev/null || echo unknown)"
echo " 提交    : $(git -C "$SRC" rev-parse --short HEAD 2>/dev/null || echo unknown)"
echo " 输出    : $OUT"
echo " 并发    : $JOBS"
echo " KernelSU: $([ "$KEEP_KSU" = "1" ] && echo '保留现有' || echo '重新拉取')"
echo "============================================================"

die() {
  echo "错误: $*" >&2
  exit 1
}

[ -d "$SRC" ] || die "源码目录不存在: $SRC"
[ -f "$SRC/arch/arm64/configs/$DEFCONFIG" ] || die "找不到 defconfig: $DEFCONFIG"
[ -x "$SRC/scripts/config" ] || die "找不到 scripts/config"

command -v clang >/dev/null 2>&1 || die "找不到 clang，请检查 $TOOLCHAIN"
command -v ld.lld >/dev/null 2>&1 || die "找不到 ld.lld，请检查 $TOOLCHAIN"
command -v git >/dev/null 2>&1 || die "找不到 git"

# ------------------------------------------------------------
# KSU 处理
# ------------------------------------------------------------
if [ "$KEEP_KSU" = "1" ]; then
  echo "[KSU] 保留现有 drivers/kernelsu，不删除、不拉取"
  [ -d "$SRC/drivers/kernelsu" ] || die "drivers/kernelsu 不存在，无法保留"
else
  echo "[KSU] 删除旧 drivers/kernelsu，准备重新拉取"

  if [ ! -d "$KSU_REPO/.git" ]; then
    if [ -e "$KSU_REPO" ]; then
      die "$KSU_REPO 存在但不是 git 仓库"
    fi
    echo "[KSU] 本地没有仓库，克隆 $KSU_URL"
    mkdir -p "$(dirname "$KSU_REPO")"
    git clone --depth=1 "$KSU_URL" "$KSU_REPO"
  fi

  echo "[KSU] 拉取最新代码"
  if git -C "$KSU_REPO" fetch --depth=1 origin; then
    git -C "$KSU_REPO" reset --hard FETCH_HEAD
  else
    echo "[KSU] 警告: 拉取失败，继续使用本地现有代码"
  fi

  echo "[KSU] 版本: $(git -C "$KSU_REPO" log -1 --oneline)"

  STAGE="$SRC/drivers/.kernelsu.new"
  rm -rf "$STAGE"
  cp -a "$KSU_REPO/kernel" "$STAGE"

  rm -rf "$SRC/drivers/kernelsu"
  mv "$STAGE" "$SRC/drivers/kernelsu"
  echo "[KSU] 已复制到 drivers/kernelsu"
fi

[ -d "$SRC/drivers/kernelsu" ] || die "drivers/kernelsu 仍然不存在"

# 确保 drivers/Kconfig 和 drivers/Makefile 已接入 KSU
if ! grep -q 'drivers/kernelsu/Kconfig' "$SRC/drivers/Kconfig"; then
  echo "[KSU] drivers/Kconfig 加入 source"
  sed -i '$ i source "drivers/kernelsu/Kconfig"' "$SRC/drivers/Kconfig"
fi

if ! grep -q 'kernelsu/' "$SRC/drivers/Makefile"; then
  echo "[KSU] drivers/Makefile 加入 obj-$(CONFIG_KSU)"
  echo 'obj-$(CONFIG_KSU) += kernelsu/' >> "$SRC/drivers/Makefile"
fi

# ------------------------------------------------------------
# 编译
# ------------------------------------------------------------
mkdir -p "$OUT"
LOG="$OUT/build.log"
: > "$LOG"

MAKE_BASE=(
  make -C "$SRC" O="$OUT"
  ARCH=arm64
  LLVM=1
  CC=clang
  CROSS_COMPILE=aarch64-linux-gnu-
  CLANG_TRIPLE=aarch64-linux-gnu-
  WERROR=0
)

run_make() {
  "${MAKE_BASE[@]}" "$@" 2>&1 | tee -a "$LOG"
}

echo "[1/4] 生成 defconfig: $DEFCONFIG" | tee -a "$LOG"
run_make "$DEFCONFIG"

echo "[2/4] 强制打开 KSU" | tee -a "$LOG"
"$SRC/scripts/config" --file "$OUT/.config" \
  -e KSU \
  -e KSU_HACK_ARM64_BRANCH_LINK
run_make olddefconfig

grep -q '^CONFIG_KSU=y' "$OUT/.config" || die "olddefconfig 后 CONFIG_KSU 仍未开启"
echo "      CONFIG_KSU=y" | tee -a "$LOG"

echo "[3/4] 编译 Image (-j$JOBS)" | tee -a "$LOG"
run_make -j"$JOBS" Image

IMAGE="$OUT/arch/arm64/boot/Image"
[ -f "$IMAGE" ] || die "没有找到 Image: $IMAGE"

echo "[4/4] 完成" | tee -a "$LOG"
echo "------------------------------------------------------------" | tee -a "$LOG"
echo "Image : $IMAGE" | tee -a "$LOG"
ls -lh "$IMAGE" | tee -a "$LOG"
sha256sum "$IMAGE" | tee -a "$LOG"
echo "日志  : $LOG" | tee -a "$LOG"
echo "------------------------------------------------------------" | tee -a "$LOG"
