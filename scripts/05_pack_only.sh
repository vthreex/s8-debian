#!/bin/bash
set -euo pipefail

mkdir -p /root/build /mnt/out
mountpoint -q /root/build || mount /dev/vdc /root/build
mkdir -p /root/build/tmp && chmod 1777 /root/build/tmp
mountpoint -q /tmp || mount --bind /root/build/tmp /tmp
export TMPDIR=/tmp

ROOTFS=/root/build/debian-arm64-rootfs
KERNEL=/root/build/linux-7.3.8/arch/arm64/boot/Image
DTB=/root/build/linux-7.3.8/arch/arm64/boot/dts/exynos/exynos8895-dreamlte.dtb
RAMDISK=/root/build/ramdisk.cpio.xz
STOCK_DT=/root/build/src/stock_dt.img
UNILOADER=/root/build/src/uniLoader

echo "=== STEP 1: Trim non-essential Debian data so boot.img fits well under 40MB ==="
du -sh "$ROOTFS"
du -sh "$ROOTFS/usr/"* "$ROOTFS/usr/lib/"* "$ROOTFS/usr/share/"* 2>/dev/null | sort -rh | head -n 20 || true

# Remove heavy static data not needed in Pass 1 initramfs (keeps real Debian bash/coreutils/dpkg/apt/evtest/fbset/iproute2/glibc intact)
rm -rf \
    "$ROOTFS/usr/lib/aarch64-linux-gnu/gconv" \
    "$ROOTFS/usr/share/i18n" \
    "$ROOTFS/usr/share/locale" \
    "$ROOTFS/usr/share/doc" \
    "$ROOTFS/usr/share/man" \
    "$ROOTFS/usr/share/info" \
    "$ROOTFS/usr/share/zoneinfo" \
    "$ROOTFS/usr/share/perl"* \
    "$ROOTFS/usr/lib/aarch64-linux-gnu/perl"* \
    "$ROOTFS/usr/bin/perl"* \
    "$ROOTFS/var/cache/"* \
    "$ROOTFS/var/lib/apt/lists/"* \
    "$ROOTFS/var/log/"* \
    "$ROOTFS/usr/include" 2>/dev/null || true

# Also remove any leftover .deb or backup files
find "$ROOTFS" -name '*.deb' -delete 2>/dev/null || true

du -sh "$ROOTFS"
echo "=== Repacking ramdisk.cpio.xz with xz -9 --check=crc32 ==="
(cd "$ROOTFS" && find . -print0 | cpio --null -o --format=newc 2>/dev/null | xz --check=crc32 -9 -T0 > "$RAMDISK")
ls -lh "$KERNEL" "$DTB" "$RAMDISK" "$STOCK_DT"

echo "=== STEP 2: Rebuild uniLoader for dreamlte ==="
cd "$UNILOADER"
mkdir -p blob
cp "$KERNEL" blob/Image
cp "$DTB" blob/dtb
cp "$RAMDISK" blob/ramdisk

make ARCH=aarch64 CROSS_COMPILE=aarch64-linux-gnu- -j8
ls -lh "$UNILOADER/uniLoader"

echo "=== STEP 3: Pack Android boot.img (v0 + Samsung DTBH + SEANDROIDENFORCE) ==="
python3 - << 'PYEOF'
import hashlib, struct, gzip

uniloader_path = "/root/build/src/uniLoader/uniLoader"
stock_dt_path  = "/root/build/src/stock_dt.img"
out_boot_img   = "/root/build/boot.img"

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
    len(kernel),
    kernel_addr,
    len(ramdisk),
    ramdisk_addr,
    0,
    second_addr,
    tags_addr,
    pagesize,
    len(dt),
    0,
    board_name.ljust(16, b"\x00")[:16],
    cmdline.ljust(512, b"\x00")[:512],
    boot_id,
    b"\x00" * 1024
)

def pad(data, ps=pagesize):
    rem = len(data) % ps
    return data if rem == 0 else data + b"\x00" * (ps - rem)

boot_img = pad(hdr) + pad(kernel) + pad(ramdisk) + pad(dt) + b"SEANDROIDENFORCE"
with open(out_boot_img, "wb") as f:
    f.write(boot_img)

print(f"Packed {out_boot_img}: {len(boot_img)} bytes ({len(boot_img)/1048576:.2f} MiB)")
print(f"  kernel(uniLoader): {len(kernel)} bytes")
print(f"  dummy ramdisk:     {len(ramdisk)} bytes")
print(f"  stock DTBH:        {len(dt)} bytes (magic={dt[:4]})")
print(f"  trailer:           SEANDROIDENFORCE")

if len(boot_img) > 40960000:
    raise SystemExit(f"ERROR: boot.img ({len(boot_img)} bytes) exceeds 40,960,000-byte BOOT partition limit!")
PYEOF

echo "=== STEP 4: Create Odin-flashable USTAR .tar (AP slot) & export to /dev/vdb ==="
cd /root/build
tar --format=ustar -cf /root/build/s8-debian-pass1.tar boot.img
tar -tvf /root/build/s8-debian-pass1.tar

mkfs.vfat -F 32 /dev/vdb >/dev/null
mount /dev/vdb /mnt/out
cp /root/build/s8-debian-pass1.tar /mnt/out/
{
    echo "=== S8 (dreamlte / SM-G950F) Debian Pass 1 Build Info ==="
    ls -lh /root/build/linux-7.3.8/arch/arm64/boot/Image
    ls -lh /root/build/linux-7.3.8/arch/arm64/boot/dts/exynos/exynos8895-dreamlte.dtb
    ls -lh /root/build/ramdisk.cpio.xz
    ls -lh /root/build/src/uniLoader/uniLoader
    ls -lh /root/build/boot.img
    ls -lh /root/build/s8-debian-pass1.tar
    sha256sum /root/build/boot.img /root/build/s8-debian-pass1.tar
} > /mnt/out/build_info.txt
cat /mnt/out/build_info.txt
sync
umount /mnt/out
echo "=== PACK_ODIN_COMPLETE ==="
