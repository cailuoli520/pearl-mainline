#!/usr/bin/env python3
"""Grow Pearl's F2FS root before Xaga's first userdata mount."""

import pathlib
import sys

GROW_ROOTFS = r'''/* F2FS uses a little-endian superblock at byte 1024. */
static void grow_rootfs(void)
{
    static const unsigned short label[] = u"archpearl";
    static const char *argv[] = { "/bin/resize.f2fs", BOOT_PARTITION, 0 };
    static const char *envp[] = { "PATH=/bin", 0 };
    struct __attribute__((packed)) {
        unsigned magic, version, log_sector_size, log_sectors_per_block;
        unsigned log_blocksize, log_blocks_per_seg, segs_per_sec, secs_per_zone;
        unsigned checksum_offset;
        unsigned long long block_count;
        unsigned char layout_and_uuid[80];
        unsigned short volume_name[sizeof(label) / sizeof(label[0])];
    } sb;
    unsigned long long bytes;
    long fd, pid, rc;
    int status = 0;

    wait_for_dev(BOOT_PARTITION);
    fd = openat(AT_FDCWD, BOOT_PARTITION, O_RDONLY, 0);
    if (fd < 0)
        return;
    rc = ksys(67 /* pread64 */, fd, (long)&sb, sizeof(sb), 1024, 0);
    if (rc != sizeof(sb) || ioctl_(fd, 0x80081272 /* BLKGETSIZE64 */, &bytes)) {
        close_(fd);
        kmsg("CINIT: cannot read userdata size for F2FS growth\n");
        return;
    }
    close_(fd);
    /* Only grow our 4 KiB Pearl filesystem, with at least one free 2 MiB segment. */
    if (sb.magic != 0xf2f52010 || sb.log_blocksize != 12 || !sb.block_count ||
        sb.block_count >= bytes / 4096 || bytes / 4096 - sb.block_count < 512)
        return;
    for (unsigned i = 0; i < sizeof(label) / sizeof(label[0]); i++)
        if (sb.volume_name[i] != label[i])
            return;

    kmsg("CINIT: growing F2FS to userdata size\n");
    pid = clone_(17 /* SIGCHLD */, 0, 0, 0, 0);
    if (pid == 0) {
        execve_(argv[0], argv, envp);
        exit_(127);
    }
    if (pid < 0) {
        kmsg("CINIT: cannot start resize.f2fs\n");
        return;
    }
    do {
        rc = ksys(260 /* wait4 */, pid, (long)&status, 0, 0, 0);
    } while (rc == -4 /* EINTR */);
    if (rc != pid || status)
        kmsg_num("CINIT: resize.f2fs failed, wait status ", rc < 0 ? rc : status, "\n");
    else
        kmsg("CINIT: F2FS growth complete\n");
}

'''

REPLACEMENTS = (
    ('static int userdata_mount(void)', GROW_ROOTFS + 'static int userdata_mount(void)'),
    ('    mkdir_p("/mnt/userdata");', '    grow_rootfs();\n    mkdir_p("/mnt/userdata");'),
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
