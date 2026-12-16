#!/usr/bin/env python3
"""Patch the official Xaga initramfs to mount BOOT_PARTITION as F2FS (ext4 fallback)."""

import pathlib
import sys

HELPER = '''/*
 * Pearl rootfs is F2FS.  Try F2FS first and fall back to ext4 so an older
 * ext4 rootfs image still boots with the same ramdisk.
 */
static long mount_boot(const char *tgt, unsigned long flags)
{
    long ret = mount_(BOOT_PARTITION, tgt, "f2fs", flags, 0);

    if (ret != 0)
        ret = mount_(BOOT_PARTITION, tgt, "ext4", flags, 0);
    return ret;
}

'''

REPLACEMENTS = (
    ('if (mount_(BOOT_PARTITION, "/mnt/userdata", "ext4", 0, 0) != 0) {',
     'if (mount_boot("/mnt/userdata", 0) != 0) {'),
    ('if (mount_(BOOT_PARTITION, "/newroot", "ext4", 0, 0) != 0) {',
     'if (mount_boot("/newroot", 0) != 0) {'),
)


def main():
    if len(sys.argv) != 2:
        raise SystemExit("usage: patch-initramfs.py <init.c>")
    path = pathlib.Path(sys.argv[1])
    text = path.read_text(encoding="utf-8")
    if "static long mount_boot(" in text:
        print(f"{path}: already patched")
        return
    anchor = "static long umount2_"
    if text.count(anchor) != 1:
        raise SystemExit(f"{path}: umount2_ anchor not found exactly once")
    for old, new in REPLACEMENTS:
        if text.count(old) != 1:
            raise SystemExit(f"{path}: expected one occurrence of {old!r}")
        text = text.replace(old, new)
    text = text.replace(anchor, HELPER + anchor, 1)
    path.write_text(text, encoding="utf-8")
    print(f"{path}: patched boot mount to f2fs (ext4 fallback)")


if __name__ == "__main__":
    main()
