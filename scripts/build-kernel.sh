#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
JOBS=${BUILD_JOBS:-4}
SOURCE="$ROOT/.work/linux"
INITRAMFS_SOURCE="$ROOT/.work/initramfs"
MKBOOTIMG_SOURCE="$ROOT/.work/mkbootimg"
AVB_SOURCE="$ROOT/.work/avb"
STAGING="$ROOT/.work/modules"
OUT="$ROOT/out"
KERNEL_REPO="https://github.com/cailuoli520/linux.git"

export PATH="/usr/bin:/bin:$PATH"
export ARCH=arm64 LLVM=1 LLVM_IAS=1 LOCALVERSION=''
mkdir -p "$ROOT/.work" "$OUT"

# Grow the Pearl F2FS image before the first userdata mount.
git clone --depth=1 --single-branch --branch xaga-mt6895 \
  https://github.com/MT6895-Mainline/initramfs.git "$INITRAMFS_SOURCE"
INITRAMFS_COMMIT=$(git -C "$INITRAMFS_SOURCE" rev-parse HEAD)
python3 "$ROOT/scripts/patch-initramfs.py" "$INITRAMFS_SOURCE/init.c"
# Compile once on the native arm64 runner for both the ramdisk and Arch.
clang -static -Os -s -Wall -Wextra "$ROOT/scripts/pearl-usb.c" \
  -o "$INITRAMFS_SOURCE/root/bin/pearl-usb"
# The native ARM64 runner provides resize.f2fs, its ELF loader and shared libraries.
RESIZE=$(command -v resize.f2fs)
install -Dm755 "$RESIZE" "$INITRAMFS_SOURCE/root/bin/resize.f2fs"
ldd "$RESIZE" | awk '$1 ~ /^\// {print $1} $2 == "=>" && $3 ~ /^\// {print $3}' |
  while read -r lib; do
    install -Dm755 "$lib" "$INITRAMFS_SOURCE/root$lib"
  done
make -C "$INITRAMFS_SOURCE" clean
make -C "$INITRAMFS_SOURCE" -j"$JOBS" CC="clang --target=aarch64-linux-gnu -fuse-ld=lld"
cp "$INITRAMFS_SOURCE/initramfs.cpio.lz4" "$OUT/"

git clone --depth=1 --single-branch "$KERNEL_REPO" "$SOURCE"
KERNEL_BRANCH=$(git -C "$SOURCE" branch --show-current)
COMMIT=$(git -C "$SOURCE" rev-parse HEAD)
SHORT=${COMMIT:0:12}

cd "$SOURCE"
# Inherit common MT6895 settings directly from this checkout of Xaga.
make LLVM=1 LLVM_IAS=1 ARCH=arm64 defconfig
scripts/kconfig/merge_config.sh -m .config \
  arch/arm64/configs/xaga.config arch/arm64/configs/pearl.config
./scripts/config --file .config --set-str LOCALVERSION "-$SHORT" --disable LOCALVERSION_AUTO
make LLVM=1 LLVM_IAS=1 ARCH=arm64 LOCALVERSION= olddefconfig
make LLVM=1 LLVM_IAS=1 ARCH=arm64 LOCALVERSION= -j"$JOBS" Image.gz dtbs modules
RELEASE=$(make -s LLVM=1 LLVM_IAS=1 ARCH=arm64 LOCALVERSION= kernelrelease)
make LLVM=1 LLVM_IAS=1 ARCH=arm64 LOCALVERSION= -j"$JOBS" INSTALL_MOD_PATH="$STAGING" modules_install
MODDIR="$STAGING/lib/modules/$RELEASE"
for link in build source; do
  if [[ -L "$MODDIR/$link" ]]; then unlink "$MODDIR/$link"; fi
done
depmod -b "$STAGING" "$RELEASE"

cp arch/arm64/boot/Image arch/arm64/boot/Image.gz "$OUT/"
cp arch/arm64/boot/dts/mediatek/mt6895-xiaomi-pearl.dtb "$OUT/pearl.dtb"
cp .config "$OUT/kernel.config"
cp include/config/kernel.release System.map Module.symvers "$OUT/"
tar --numeric-owner --owner=0 --group=0 -C "$STAGING/lib/modules" -cf - "$RELEASE" \
  | zstd -T"$JOBS" -10 --no-progress -o "$OUT/modules-$RELEASE.tar.zst"

# Stock templates supply all header and AVB parameters; never modify the originals.
git clone --depth=1 --single-branch \
  https://android.googlesource.com/platform/system/tools/mkbootimg "$MKBOOTIMG_SOURCE"
git clone --depth=1 --single-branch \
  https://android.googlesource.com/platform/external/avb "$AVB_SOURCE"
python3 "$ROOT/scripts/pack-boot.py" \
  --mkbootimg-dir "$MKBOOTIMG_SOURCE" --avbtool-dir "$AVB_SOURCE"

{
  printf 'Kernel: %s\nKernel commit: %s\n' "$RELEASE" "$COMMIT"
  printf 'Source: %s branch %s\n' "$KERNEL_REPO" "$KERNEL_BRANCH"
  printf 'Initramfs source: MT6895-Mainline/initramfs branch xaga-mt6895\n'
  printf 'Initramfs commit: %s\n' "$INITRAMFS_COMMIT"
  printf 'Initramfs: Xaga newc cpio + legacy LZ4, grow Pearl F2FS to userdata size before mounting\n'
  printf 'USB: dual CDC ACM on normal boot. Port 0 exposes kernel logs without login. Port 1 requires the paired rootfs for login.\n'
  printf 'Boot images: stock templates + same-build Image.gz/initramfs; AVB NONE footer\n'
  printf 'Packaging tools: AOSP mkbootimg and avbtool; no extra artifact verification\n'
  printf 'Config: arm64 defconfig + xaga.config + pearl.config from the kernel tree\n'
  printf 'Runner: Ubuntu 26.04 ARM64; default Ubuntu clang/LLVM\n'
  clang --version
  ld.lld --version
} > "$OUT/build-info.txt"
if [[ -n ${GITHUB_OUTPUT:-} ]]; then printf 'kernel_release=%s\n' "$RELEASE" >> "$GITHUB_OUTPUT"; fi
