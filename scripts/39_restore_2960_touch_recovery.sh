#!/bin/bash
set -euo pipefail

mkdir -p /root/build /mnt/out
mountpoint -q /root/build || mount /dev/vdc /root/build
mkdir -p /root/build/tmp
chmod 1777 /root/build/tmp
mountpoint -q /tmp || mount --bind /root/build/tmp /tmp
export TMPDIR=/tmp

K=/root/build/linux-7.3.8

echo "=== STEP 1: Restore native 1440x2960 framebuffer for 1:1 touch alignment (s8-osk + KDE libinput) ==="
python3 - <<'PYEOF'
from pathlib import Path

p = Path("/root/build/linux-7.3.8/arch/arm64/boot/dts/exynos/exynos8895-dreamlte.dts")
txt = p.read_text()
old_fb = """\t\tframebuffer: framebuffer@cc000000 {
\t\t\tcompatible = "simple-framebuffer";
\t\t\treg = <0 0xcc000000 (1440 * 2240 * 4)>;
\t\t\twidth = <1440>;
\t\t\theight = <2240>;
\t\t\tstride = <(1440 * 4)>;
\t\t\tformat = "a8r8g8b8";
\t\t};"""
new_fb = """\t\tframebuffer: framebuffer@cc000000 {
\t\t\tcompatible = "simple-framebuffer";
\t\t\treg = <0 0xcc000000 (1440 * 2960 * 4)>;
\t\t\twidth = <1440>;
\t\t\theight = <2960>;
\t\t\tstride = <(1440 * 4)>;
\t\t\tformat = "a8r8g8b8";
\t\t};"""
assert old_fb in txt, "2240 framebuffer block not found!"
txt = txt.replace(old_fb, new_fb, 1)
p.write_text(txt)
print("[OK] Restored native 1440x2960 simple-framebuffer!")
PYEOF

echo "=== STEP 2: DTB-only compile (zero kernel C recompile!) ==="
cd "$K"
make -j8 ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- exynos/exynos8895-dreamlte.dtb

echo "=== STEP 3: Repack uniLoader + recovery.img + s8-debian-pass6f-recovery.tar ==="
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
PYEOF

cd /root/build
tar --format=ustar -cf /root/build/s8-debian-pass6f-recovery.tar recovery.img
mkfs.vfat -F 32 /dev/vdb >/dev/null
mount /dev/vdb /mnt/out
cp /root/build/s8-debian-pass6f-recovery.tar /mnt/out/
sha256sum /root/build/recovery.img /root/build/s8-debian-pass6f-recovery.tar > /mnt/out/build_info_pass6f.txt
cat /mnt/out/build_info_pass6f.txt

cd /
umount /mnt/out
umount /tmp
umount /root/build
echo "=== PASS 6F COMPLETE ==="
