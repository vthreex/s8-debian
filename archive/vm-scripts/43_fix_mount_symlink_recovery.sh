#!/bin/bash
set -euo pipefail

mkdir -p /root/build /mnt/out
mountpoint -q /root/build || mount /dev/vdc /root/build
mkdir -p /root/build/tmp
chmod 1777 /root/build/tmp
mountpoint -q /tmp || mount --bind /root/build/tmp /tmp
export TMPDIR=/tmp

ROOTFS=/root/build/debian-arm64-rootfs

echo "=== STEP 1: Ensure busybox symlinks for mount/umount/chroot exist in initramfs ==="
for cmd in mount umount chroot; do
    if [ ! -e "$ROOTFS/usr/bin/$cmd" ] && [ ! -e "$ROOTFS/usr/sbin/$cmd" ]; then
        ln -sf busybox "$ROOTFS/usr/bin/$cmd"
        echo "  + /usr/bin/$cmd -> busybox"
    fi
done

echo "=== STEP 2: Verify mount/umount/switch_root & /init ==="
ls -la "$ROOTFS/bin/mount" "$ROOTFS/bin/umount" "$ROOTFS/sbin/switch_root" "$ROOTFS/usr/sbin/dropbear"
bash -n "$ROOTFS/init"

echo "=== STEP 3: Repack ramdisk.cpio.xz, uniLoader, recovery.img, s8-debian-pass7b-final-recovery.tar ==="
(cd "$ROOTFS" && find . -print0 | cpio --null -o --format=newc 2>/dev/null | xz --check=crc32 -9 -T0 > /root/build/ramdisk.cpio.xz)
ls -lh /root/build/ramdisk.cpio.xz

UNILOADER=/root/build/src/uniLoader
cd "$UNILOADER"
cp /root/build/linux-7.3.8/arch/arm64/boot/Image blob/Image
cp /root/build/linux-7.3.8/arch/arm64/boot/dts/exynos/exynos8895-dreamlte.dtb blob/dtb
cp /root/build/ramdisk.cpio.xz blob/ramdisk
make ARCH=aarch64 CROSS_COMPILE=aarch64-linux-gnu- -j8

python3 - << 'PYEOF'
import hashlib, struct, gzip

uniloader_path = "/root/build/src/uniLoader/uniLoader"
stock_dt_path  = "/root/build/src/stock_dt.img"
out_rec_img    = "/root/build/recovery.img"

kernel = open(uniloader_path, "rb").read()
dt     = open(stock_dt_path, "rb").read()

empty_cpio = b"070701" + b"0" * 104 + b"TRAILER!!!\x00"
empty_cpio += b"\x00" * ((4 - (len(empty_cpio) % 4)) % 4)
ramdisk = gzip.compress(empty_cpio, mtime=0)

pagesize       = 2048
base           = 0x10000000
kernel_addr    = base + 0x00008000
ramdisk_addr   = base + 0x01000000
second_addr    = base + 0x00f00000
tags_addr      = base + 0x00000100
cmdline        = b""
board_name     = b"SRPPH16A001KU"

sha = hashlib.sha1()
sha.update(kernel)
sha.update(struct.pack("<I", len(kernel)))
sha.update(ramdisk)
sha.update(struct.pack("<I", len(ramdisk)))
sha.update(b"")
sha.update(struct.pack("<I", 0))
sha.update(dt)
sha.update(struct.pack("<I", len(dt)))
boot_id = sha.digest() + b"\x00" * 12

hdr = struct.pack(
    "<8sIIIIIIIIII16s512s32s1024s",
    b"ANDROID!",
    len(kernel), kernel_addr,
    len(ramdisk), ramdisk_addr,
    0, second_addr, tags_addr, pagesize, len(dt), 0,
    board_name.ljust(16, b"\x00")[:16],
    cmdline.ljust(512, b"\x00")[:512],
    boot_id,
    b"\x00" * 1024
)

def pad(data, ps=pagesize):
    rem = len(data) % ps
    return data if rem == 0 else data + b"\x00" * (ps - rem)

rec_img = pad(hdr) + pad(kernel) + pad(ramdisk) + pad(dt) + b"SEANDROIDENFORCE"
with open(out_rec_img, "wb") as f:
    f.write(rec_img)

print(f"Packed {out_rec_img}: {len(rec_img)} bytes ({len(rec_img)/1048576:.2f} MiB)")
if len(rec_img) > 48000000:
    raise SystemExit("ERROR: exceeds 46MB RECOVERY limit!")
PYEOF

cd /root/build
tar --format=ustar -cf /root/build/s8-debian-pass7b-final-recovery.tar recovery.img
mkfs.vfat -F 32 /dev/vdb >/dev/null
mount /dev/vdb /mnt/out
cp /root/build/s8-debian-pass7b-final-recovery.tar /mnt/out/
sha256sum /root/build/recovery.img /root/build/s8-debian-pass7b-final-recovery.tar > /mnt/out/build_info_pass7b.txt
cat /mnt/out/build_info_pass7b.txt

cd /
umount /mnt/out
umount /tmp
umount /root/build
echo "=== PASS 7B FINAL RECOVERY COMPLETE ==="
