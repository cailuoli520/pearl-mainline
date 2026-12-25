#!/usr/bin/env python3
"""Create/modify the default login account in an offline Arch Linux rootfs."""

import os
import shutil
import sys
import time

SUPPLEMENTARY_GROUPS = (
    "wheel", "audio", "video", "input", "render", "tty",
    "aid_inet", "aid_net_raw",
)


def read_lines(path):
    try:
        with open(path, encoding="utf-8") as f:
            return f.read().splitlines()
    except FileNotFoundError:
        return []


def write_lines(path, lines):
    with open(path, "w", encoding="utf-8") as f:
        f.write("\n".join(lines) + "\n")


def edit_membership(path, user, uid, gid, gshadow):
    lines = read_lines(path)
    out = []
    found_primary = False
    for line in lines:
        if not line or line.startswith("#"):
            out.append(line)
            continue
        fields = line.split(":")
        name = fields[0]
        if name == user:
            if gshadow:
                fields = [name, "!", "", ""]
            else:
                fields = [name, "x", str(gid), ""]
            found_primary = True
        elif name in SUPPLEMENTARY_GROUPS:
            fields += [""] * (4 - len(fields))
            members = [m for m in fields[3].split(",") if m]
            if user not in members:
                members.append(user)
            fields[3] = ",".join(members)
        out.append(":".join(fields))
    if not found_primary:
        out.append(f"{user}:!::" if gshadow else f"{user}:x:{gid}:")
    write_lines(path, out)


def main():
    if len(sys.argv) != 5:
        raise SystemExit("usage: rootfs-accounts.py ROOTFS USER PASSWORD_HASH UID")
    root, user, pw_hash, uid_s = sys.argv[1:5]
    uid = int(uid_s)
    gid = uid
    etc = os.path.join(root, "etc")
    home = "/root" if user == "root" else f"/home/{user}"

    passwd = os.path.join(etc, "passwd")
    lines = [l for l in read_lines(passwd) if not l.startswith(user + ":")]
    lines.append(f"{user}:x:{uid}:{gid}::{home}:/bin/bash")
    write_lines(passwd, lines)

    days = int(time.time() // 86400)
    shadow = os.path.join(etc, "shadow")
    lines = [l for l in read_lines(shadow) if not l.startswith(user + ":")]
    lines.append(f"{user}:{pw_hash}:{days}:0:99999:7:::")
    write_lines(shadow, lines)
    os.chmod(shadow, 0o600)

    edit_membership(os.path.join(etc, "group"), user, uid, gid, False)
    gshadow = os.path.join(etc, "gshadow")
    if os.path.exists(gshadow):
        edit_membership(gshadow, user, uid, gid, True)
        os.chmod(gshadow, 0o600)

    home_dir = os.path.join(root, home.lstrip("/"))
    if os.path.islink(home_dir):
        os.unlink(home_dir)
    os.makedirs(home_dir, mode=0o755, exist_ok=True)
    skel = os.path.join(etc, "skel")
    if os.path.isdir(skel):
        for name in os.listdir(skel):
            src = os.path.join(skel, name)
            dst = os.path.join(home_dir, name)
            if os.path.exists(dst) or os.path.islink(dst):
                continue
            if os.path.isdir(src):
                shutil.copytree(src, dst)
            else:
                shutil.copy2(src, dst)
    for dirpath, _dirnames, filenames in os.walk(home_dir):
        os.chown(dirpath, uid, gid)
        for name in filenames:
            os.chown(os.path.join(dirpath, name), uid, gid)

    sudoers_dir = os.path.join(etc, "sudoers.d")
    os.makedirs(sudoers_dir, mode=0o750, exist_ok=True)
    sudoers = os.path.join(sudoers_dir, "10-mt6895")
    with open(sudoers, "w", encoding="utf-8") as f:
        f.write("%wheel ALL=(ALL:ALL) ALL\n")
    os.chmod(sudoers, 0o440)

    print(f"account: {user} uid={uid} gid={gid} home={home}")


if __name__ == "__main__":
    main()
