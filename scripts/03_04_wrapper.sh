#!/bin/bash
set -euo pipefail

mkdir -p /root/build /mnt/out
mountpoint -q /root/build || mount /dev/vdc /root/build
mkdir -p /root/build/tmp && chmod 1777 /root/build/tmp
mountpoint -q /tmp || mount --bind /root/build/tmp /tmp
export TMPDIR=/tmp

# Ensure systemd-binfmt / qemu-aarch64-static is active
systemctl restart systemd-binfmt 2>/dev/null || update-binfmts --enable qemu-aarch64 2>/dev/null || true
ls -la /proc/sys/fs/binfmt_misc/qemu-aarch64 || true

# Run Step 3: Build real Debian 12 arm64 initramfs
bash /root/build/scripts_03.sh

# Run Step 4: Build uniLoader + pack boot.img + Odin .tar + export to /dev/vdb
bash /root/build/scripts_04.sh
