#!/bin/bash
set -euo pipefail

mkdir -p /root/build /mnt/out
mountpoint -q /root/build || mount /dev/vdc /root/build

echo "=== STEP 1: Check inputs ==="
KERNEL=/root/build/linux-7.3.8/arch/arm64/boot/Image
DTB=/root/build/linux-7.3.8/arch/arm64/boot/dts/exynos/exynos8895-dreamlte.dtb
RAMDISK=/root/build/ramdisk.cpio.xz
STOCK_DT=/root/build/src/stock_dt.img
UNILOADER=/root/build/src/uniLoader

ls -lh "$KERNEL" "$DTB" "$RAMDISK" "$STOCK_DT"

echo "=== STEP 2: Build uniLoader for dreamlte ==="
cd "$UNILOADER"
mkdir -p blob
cp "$KERNEL" blob/Image
cp "$DTB" blob/dtb
cp "$RAMDISK" blob/ramdisk

make ARCH=aarch64 CROSS_COMPILE=aarch64-linux-gnu- mrproper
make ARCH=aarch64 CROSS_COMPILE=aarch64-linux-gnu- dreamlte_defconfig
make ARCH=aarch64 CROSS_COMPILE=aarch64-linux-gnu- -j8

ls -lh "$UNILOADER/uniLoader"
UNI_SIZE=$(stat -c %s "$UNILOADER/uniLoader")
echo "uniLoader size: $UNI_SIZE bytes"

echo "=== STEP 3: Pack Android boot.img (v0 + Samsung DTBH + SEANDROIDENFORCE) ==="
python3 - << 'PYEOF'
import hashlib, os, struct, gzip

uniloader_path = "/root/build/src/uniLoader/uniLoader"
stock_dt_path  = "/root/build/src/stock_dt.img"
out_boot_img   = "/root/build/boot.img"

kernel = open(uniloader_path, "rb").read()
dt     = open(stock_dt_path, "rb").read()

# Create minimal valid empty gzipped cpio ramdisk so S-Boot sees ramdisk_size > 0
# (uniLoader boots its own embedded Debian ramdisk)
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
board_name     = b"SRPPH16A001KU"  # standard dreamlte board string (16 bytes max)

# Android boot.img v0 SHA1 ID
sha = hashlib.sha1()
sha.update(kernel)
sha.update(struct.pack("<I", len(kernel)))
sha.update(ramdisk)
sha.update(struct.pack("<I", len(ramdisk)))
sha.update(b"")
sha.update(struct.pack("<I", 0))
sha.update(dt)
sha.update(struct.pack("<I", len(dt)))
boot_id = sha.digest() + b"\x00" * 12  # 32 bytes

# Struct boot_img_hdr (v0 with Samsung/QC dt_size at offset 40)
hdr = struct.pack(
    "<8sIIIIIIIIII16s512s32s1024s",
    b"ANDROID!",
    len(kernel),
    kernel_addr,
    len(ramdisk),
    ramdisk_addr,
    0,              # second_size
    second_addr,
    tags_addr,
    pagesize,
    len(dt),        # unused/dt_size for Exynos DTBH
    0,              # os_version
    board_name.ljust(16, b"\x00")[:16],
    cmdline.ljust(512, b"\x00")[:512],
    boot_id,
    b"\x00" * 1024  # extra_cmdline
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

# Samsung S8 dreamlte BOOT partition is 40 MiB (41,943,040 bytes; conservative 40,960,000 bytes)
if len(boot_img) > 40960000:
    raise SystemExit(f"ERROR: boot.img ({len(boot_img)} bytes) exceeds 40,960,000-byte BOOT partition limit!")
PYEOF

echo "=== STEP 4: Create Odin-flashable USTAR .tar (AP slot) ==="
cd /root/build
tar --format=ustar -cf /root/build/s8-debian-pass1.tar boot.img
tar -tvf /root/build/s8-debian-pass1.tar
ls -lh /root/build/boot.img /root/build/s8-debian-pass1.tar

echo "=== STEP 5: Export to /dev/vdb (out.img) ==="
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
