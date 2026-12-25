#!/usr/bin/env bash
# Repack a Droidspaces Arch Linux rootfs for Pearl (MT6895) with the same-build
# kernel modules and a small boot-ready overlay, then emit Android sparse images.
#
# Environment:
#   ROOTFS_VARIANT=arch-minimal|arch-base|arch-bspwm|Droidspaces-file-name
#   ROOTFS_SIZE=8G                 initial F2FS image size before initramfs grows it
#   ROOTFS_LABEL=archpearl         F2FS label / fstab root label
#   ROOTFS_USER=root               default login account (empty: do not create; root: UID 0)
#   ROOTFS_PASSWORD=1234           default login password (chpasswd-style SHA-512)
#   ROOTFS_HOSTNAME=pearl
#   ROOTFS_FIRMWARE=/path/to/fw    optional vendor firmware tree copied to /lib/firmware
#   ROOTFS_TARBALL=/path/file.tar.xz  use a local Droidspaces tarball instead of downloading
#   KEEP_WORK=1                    keep .work/rootfs-pack after success
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
OUT="$ROOT/out"
WORK="$ROOT/.work/rootfs-pack"
ROOTFS_DIR="$WORK/root"
RAW="$WORK/rootfs.f2fs.img"
ROOTFS_VARIANT="${ROOTFS_VARIANT:-arch-minimal}"
ROOTFS_SIZE="${ROOTFS_SIZE:-}"
ROOTFS_LABEL="${ROOTFS_LABEL:-archpearl}"
ROOTFS_USER="${ROOTFS_USER-root}"
ROOTFS_PASSWORD="${ROOTFS_PASSWORD:-1234}"
ROOTFS_HOSTNAME="${ROOTFS_HOSTNAME:-pearl}"
ROOTFS_FIRMWARE="${ROOTFS_FIRMWARE:-}"
ROOTFS_TARBALL="${ROOTFS_TARBALL:-}"
KEEP_WORK="${KEEP_WORK:-0}"

die() { echo "error: $*" >&2; exit 1; }
log() { printf '\n=== %s ===\n' "$*"; }

[ "$(id -u)" = 0 ] || die "pack-rootfs.sh must run as root (it creates root-owned rootfs files)"
[ -f "$OUT/kernel.release" ] || die "missing $OUT/kernel.release; run build-kernel.sh first"
KERNEL_RELEASE="$(cat "$OUT/kernel.release")"
[ -n "$KERNEL_RELEASE" ] || die "empty kernel.release"
MODULES_ARCHIVE="$OUT/modules-$KERNEL_RELEASE.tar.zst"
[ -f "$MODULES_ARCHIVE" ] || die "missing $MODULES_ARCHIVE"

case "$ROOTFS_VARIANT" in
  arch-minimal) DS_VARIANT="Arch-Minimal-Kernel-5.10-and-up"; SLUG="arch-minimal" ;;
  arch-base)    DS_VARIANT="Arch-base-Kernel-5.10-and-up"; SLUG="arch-base" ;;
  arch-bspwm)   DS_VARIANT="Arch-bspwm-Kernel-5.10-and-up"; SLUG="arch-bspwm" ;;
  *)            DS_VARIANT="$ROOTFS_VARIANT"; SLUG="$(printf '%s' "$ROOTFS_VARIANT" | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9._-' '-')" ;;
esac

rm -rf "$WORK"
mkdir -p "$WORK" "$OUT"

if [ -n "$ROOTFS_TARBALL" ]; then
  TARBALL="$(realpath "$ROOTFS_TARBALL")"
  [ -f "$TARBALL" ] || die "ROOTFS_TARBALL '$ROOTFS_TARBALL' is not a file"
  DS_NAME="local:$(basename "$TARBALL")"
  DS_FILE="$(basename "$TARBALL")"
  DS_URL="local file: $TARBALL"
  DS_SHA="${ROOTFS_SHA256:-}"
  DS_VERSION="local"
  echo "using local Droidspaces rootfs: $TARBALL"
else
  META_FILE="$WORK/rootfs.json"
  log "resolve Droidspaces Arch rootfs ($ROOTFS_VARIANT)"
  curl -fsSL --retry 3 --retry-delay 2 -o "$META_FILE" \
    https://raw.githubusercontent.com/Droidspaces/Droidspaces-rootfs-builder/main/rootfs.json \
    || die "cannot fetch Droidspaces rootfs.json"
  META="$(python3 - "$META_FILE" "$DS_VARIANT" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding='utf-8'))
want = sys.argv[2]
for e in data:
    if e.get('architecture') != 'aarch64':
        continue
    if e.get('file') == want or e.get('name') == want:
        print('\t'.join(e.get(k, '') for k in ('name', 'file', 'download_url', 'sha256', 'version')))
        break
else:
    raise SystemExit('unknown Droidspaces rootfs variant: ' + want)
PY
  )" || die "unknown Droidspaces rootfs variant: $ROOTFS_VARIANT"
  IFS=$'\t' read -r DS_NAME DS_FILE DS_URL DS_SHA DS_VERSION <<< "$META"
  [ -n "$DS_URL" ] && [ -n "$DS_SHA" ] || die "incomplete Droidspaces metadata for $ROOTFS_VARIANT"
  TARBALL="$WORK/$DS_FILE.tar.xz"
  log "download $DS_NAME ($DS_VERSION)"
  curl -fL --retry 3 --retry-delay 2 -o "$TARBALL.part" "$DS_URL" || die "cannot download $DS_URL"
  mv -f "$TARBALL.part" "$TARBALL"
  echo "$DS_SHA  $TARBALL" | sha256sum -c - || die "Droidspaces rootfs checksum mismatch"
fi
if [ -n "$DS_SHA" ] && [ -z "$ROOTFS_TARBALL" ]; then
  echo "$DS_SHA  $TARBALL" | sha256sum -c - || die "Droidspaces rootfs checksum mismatch"
fi

log "extract $DS_FILE"
mkdir -p "$ROOTFS_DIR"
tar --numeric-owner --xattrs --xattrs-include='*' -xJpf "$TARBALL" -C "$ROOTFS_DIR" \
  || die "cannot extract $TARBALL"
[ -f "$ROOTFS_DIR/usr/lib/systemd/systemd" ] || die "archive is not an Arch systemd rootfs"

log "install same-build kernel modules for $KERNEL_RELEASE"
MODULES_DIR="$ROOTFS_DIR/usr/lib/modules"
if [ ! -d "$ROOTFS_DIR/usr/lib" ]; then
  MODULES_DIR="$ROOTFS_DIR/lib/modules"
fi
mkdir -p "$MODULES_DIR"
tar --zstd --numeric-owner -xpf "$MODULES_ARCHIVE" -C "$MODULES_DIR" || die "cannot extract modules"
KVER_DIR="$ROOTFS_DIR/lib/modules/$KERNEL_RELEASE"
if [ ! -d "$KVER_DIR" ]; then
  KVER_DIR="$MODULES_DIR/$KERNEL_RELEASE"
fi
[ -d "$KVER_DIR" ] || die "modules archive did not contain $KERNEL_RELEASE"
rm -f "$KVER_DIR/build" "$KVER_DIR/source"
depmod -b "$ROOTFS_DIR" "$KERNEL_RELEASE" || die "depmod failed"
[ -s "$KVER_DIR/modules.dep" ] || die "depmod did not generate modules.dep"
echo "modules: $KVER_DIR ($(find "$KVER_DIR" -name '*.ko*' | wc -l) modules)"

if [ -d "$ROOT/rootfs-overlay" ]; then
  log "apply Pearl rootfs overlay"
  while IFS= read -r -d '' src; do
    rel="${src#"$ROOT/rootfs-overlay/"}"
    install -D -m "$(stat -c '%a' "$src")" "$src" "$ROOTFS_DIR/$rel"
  done < <(find "$ROOT/rootfs-overlay" -type f -print0)
fi

if [ -n "$ROOTFS_FIRMWARE" ]; then
  [ -d "$ROOTFS_FIRMWARE" ] || die "ROOTFS_FIRMWARE '$ROOTFS_FIRMWARE' is not a directory"
  log "install firmware from $ROOTFS_FIRMWARE"
  install -d "$ROOTFS_DIR/usr/lib/firmware"
  cp -a "$ROOTFS_FIRMWARE/." "$ROOTFS_DIR/usr/lib/firmware/"
fi

log "configure identity, boot and default account"
printf '%s\n' "$ROOTFS_HOSTNAME" > "$ROOTFS_DIR/etc/hostname"
cat > "$ROOTFS_DIR/etc/hosts" <<EOF
127.0.0.1	localhost
127.0.1.1	$ROOTFS_HOSTNAME

::1		localhost ip6-localhost ip6-loopback
ff02::1		ip6-allnodes
ff02::2		ip6-allrouters
EOF
cat > "$ROOTFS_DIR/etc/fstab" <<EOF
# MT6895-Mainline: root filesystem is an F2FS image flashed into the userdata
# partition and labelled $ROOTFS_LABEL.
LABEL=$ROOTFS_LABEL	/	f2fs	defaults,noatime,errors=remount-ro	0 1
EOF
install -d "$ROOTFS_DIR/var/lib/dbus"
: > "$ROOTFS_DIR/etc/machine-id"
chmod 0644 "$ROOTFS_DIR/etc/machine-id"
rm -f "$ROOTFS_DIR/etc/ssh/ssh_host_"*
rm -f "$ROOTFS_DIR/var/lib/dbus/machine-id"
ln -s ../../../etc/machine-id "$ROOTFS_DIR/var/lib/dbus/machine-id"

if [ -n "$ROOTFS_USER" ]; then
  HASH="$(openssl passwd -6 "$ROOTFS_PASSWORD")"
  if [ "$ROOTFS_USER" = root ]; then ACCOUNT_UID=0; else ACCOUNT_UID=1000; fi
  python3 "$ROOT/scripts/rootfs-accounts.py" "$ROOTFS_DIR" "$ROOTFS_USER" "$HASH" "$ACCOUNT_UID" \
    || die "cannot create rootfs account"
fi

# Root-only builds must be able to log in over SSH. These values appear in a
# first-sorted drop-in so they win over the base sshd_config defaults.
if [ "$ROOTFS_USER" = root ]; then
  install -d "$ROOTFS_DIR/etc/ssh/sshd_config.d"
  cat > "$ROOTFS_DIR/etc/ssh/sshd_config.d/00-pearl-root.conf" <<'EOF'
PermitRootLogin yes
PasswordAuthentication yes
AllowUsers root
EOF
  chmod 0644 "$ROOTFS_DIR/etc/ssh/sshd_config.d/00-pearl-root.conf"
fi

# Use the same static helper as early boot. Standalone repacks can extract
# it from the matching release ramdisk without rebuilding the kernel.
USB_HELPER="$ROOT/.work/initramfs/root/bin/pearl-usb"
if [ ! -x "$USB_HELPER" ]; then
  USB_HELPER="$WORK/pearl-usb"
  lz4 -dc "$OUT/initramfs.cpio.lz4" | cpio -i --quiet --to-stdout ./bin/pearl-usb > "$USB_HELPER"
  [ -s "$USB_HELPER" ] || die "matching initramfs lacks bin/pearl-usb"
fi
install -Dm755 "$USB_HELPER" "$ROOTFS_DIR/usr/lib/pearl-usb"
install -d "$ROOTFS_DIR/etc/systemd/system/sysinit.target.wants"
ln -sfn ../pearl-usb.service \
  "$ROOTFS_DIR/etc/systemd/system/sysinit.target.wants/pearl-usb.service"
ln -sfn ../mt6895-firstboot.service \
  "$ROOTFS_DIR/etc/systemd/system/sysinit.target.wants/mt6895-firstboot.service"
install -d "$ROOTFS_DIR/etc/systemd/system/multi-user.target.wants"
ln -sfn /usr/lib/systemd/system/sshd.service \
  "$ROOTFS_DIR/etc/systemd/system/multi-user.target.wants/sshd.service"
install -d "$ROOTFS_DIR/etc/systemd/system/getty.target.wants"
ln -sfn /usr/lib/systemd/system/serial-getty@.service \
  "$ROOTFS_DIR/etc/systemd/system/getty.target.wants/serial-getty@ttyGS1.service"
ln -sfn /dev/null "$ROOTFS_DIR/etc/systemd/system/systemd-firstboot.service"

USED_MB="$(du -sm "$ROOTFS_DIR" | cut -f1)"
command -v mkfs.f2fs >/dev/null 2>&1 || die "missing mkfs.f2fs (install f2fs-tools)"
command -v sload.f2fs >/dev/null 2>&1 || die "missing sload.f2fs (install f2fs-tools)"
IMG_SIZE="${ROOTFS_SIZE:-8G}"
log "create f2fs image ($IMG_SIZE, used ${USED_MB} MiB, label $ROOTFS_LABEL)"
truncate -s "$IMG_SIZE" "$RAW"
mkfs.f2fs -q -f -l "$ROOTFS_LABEL" "$RAW" || die "mkfs.f2fs failed"
sload.f2fs -f "$ROOTFS_DIR" -P "$RAW" || die "sload.f2fs failed"

STUB="rootfs-pearl-$SLUG-f2fs-$KERNEL_RELEASE"
SPARSE="$OUT/$STUB.sparse.img"
GZ="$SPARSE.gz"
log "encode Android sparse image"
python3 "$ROOT/scripts/mk-sparse.py" "$RAW" "$SPARSE" || die "sparse encoder failed"
rm -f "$RAW"
if command -v pigz >/dev/null 2>&1; then
  pigz -9 -c "$SPARSE" > "$GZ"
else
  gzip -9 -c "$SPARSE" > "$GZ"
fi
SPARSE_BYTES="$(stat -c%s "$SPARSE")"
GZ_BYTES="$(stat -c%s "$GZ")"
SPARSE_NAME="$STUB.sparse.img"
SPARSE_HUMAN="$(du -h "$SPARSE" | cut -f1)"
GZ_NAME="$STUB.sparse.img.gz"
GZ_HUMAN="$(du -h "$GZ" | cut -f1)"
if [ "$SPARSE_BYTES" -gt 2000000000 ]; then
  rm -f "$SPARSE"
  SPARSE_NAME="(omitted: exceeds GitHub 2GB release asset limit; use .gz)"
  echo "sparse image is $((SPARSE_BYTES / 1048576)) MiB; removed uncompressed copy from out/"
fi
if [ "$GZ_BYTES" -gt 2000000000 ]; then
  split -b 1900M -d -a 2 "$GZ" "$GZ.part-"
  rm -f "$GZ"
  GZ_NAME="$STUB.sparse.img.gz.part-* (rejoin with cat)"
  GZ_HUMAN="$((GZ_BYTES / 1048576)) MiB split"
  echo "gzip image is $((GZ_BYTES / 1048576)) MiB; split for GitHub 2GB release asset limit"
fi

log "write rootfs metadata"
cat > "$OUT/rootfs-info.txt" <<EOF
Droidspaces rootfs: $DS_NAME
Droidspaces version: $DS_VERSION
Source URL: $DS_URL
SHA256: ${DS_SHA:-<local file>}
Variant: $ROOTFS_VARIANT ($DS_FILE)
Kernel release: $KERNEL_RELEASE
Modules: /usr/lib/modules/$KERNEL_RELEASE
Filesystem: f2fs
F2FS label: $ROOTFS_LABEL
Initial image size: $IMG_SIZE
USB ACM: ttyGS0 kernel messages (public), ttyGS1 authenticated login
Default user: ${ROOTFS_USER:-<none>}
Image: $SPARSE_NAME ($SPARSE_HUMAN)
Compressed: $GZ_NAME ($GZ_HUMAN)
Resize: paired initramfs grows archpearl to fill userdata before mounting
EOF
cat "$OUT/rootfs-info.txt"
if [ -f "$OUT/build-info.txt" ]; then
  printf 'Rootfs: Droidspaces %s (%s), %s variant; F2FS %s initially, grows to fill userdata; same-build modules %s; default user %s\n' \
    "$DS_NAME" "$DS_VERSION" "$ROOTFS_VARIANT" "$IMG_SIZE" "$KERNEL_RELEASE" "${ROOTFS_USER:-none}" \
    >> "$OUT/build-info.txt"
fi

if [ "$KEEP_WORK" != 1 ]; then
  rm -rf "$WORK"
else
  echo "rootfs work kept at $WORK"
fi
log "done"
