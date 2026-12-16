#!/usr/bin/env python3
"""Patch the official Xaga initramfs to mount BOOT_PARTITION as F2FS."""

import pathlib
import sys

REPLACEMENTS = (
    ('mount_(BOOT_PARTITION, "/mnt/userdata", "ext4", 0, 0)',
     'mount_(BOOT_PARTITION, "/mnt/userdata", "f2fs", 0, 0)'),
    ('mount_(BOOT_PARTITION, "/newroot", "ext4", 0, 0)',
     'mount_(BOOT_PARTITION, "/newroot", "f2fs", 0, 0)'),
)


def main():
    if len(sys.argv) != 2:
        raise SystemExit("usage: patch-initramfs.py <init.c>")
    path = pathlib.Path(sys.argv[1])
    text = path.read_text(encoding="utf-8")
    for old, new in REPLACEMENTS:
        if text.count(old) != 1:
            raise SystemExit(f"{path}: expected one occurrence of {old!r}")
        text = text.replace(old, new)
    path.write_text(text, encoding="utf-8")
    print(f"{path}: patched BOOT_PARTITION mounts to f2fs")


if __name__ == "__main__":
    main()
