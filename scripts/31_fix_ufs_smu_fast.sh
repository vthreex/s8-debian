#!/bin/bash
set -euo pipefail

mkdir -p /root/build /mnt/out
mountpoint -q /root/build || mount /dev/vdc /root/build
mkdir -p /root/build/tmp
chmod 1777 /root/build/tmp
mountpoint -q /tmp || mount --bind /root/build/tmp /tmp
export TMPDIR=/tmp

K=/root/build/linux-7.3.8

echo "=== STEP 1: Add EXYNOS_UFS_OPT_UFSPR_SECURE to exynos8895_ufs_drvs (prevents TZPC hang on 0x11130000!) ==="
python3 - <<'PYEOF'
from pathlib import Path

p = Path("/root/build/linux-7.3.8/drivers/ufs/host/ufs-exynos.c")
txt = p.read_text()

old_opts = """\t.opts\t\t\t= EXYNOS_UFS_OPT_HAS_APB_CLK_CTRL |
\t\t\t\t  EXYNOS_UFS_OPT_BROKEN_AUTO_CLK_CTRL |
\t\t\t\t  EXYNOS_UFS_OPT_BROKEN_RX_SEL_IDX |
\t\t\t\t  EXYNOS_UFS_OPT_SKIP_CONNECTION_ESTAB |
\t\t\t\t  EXYNOS_UFS_OPT_USE_SW_HIBERN8_TIMER,
\t.iocc_mask\t\t= UFS_EXYNOS8895_SHARABLE,"""

new_opts = """\t.opts\t\t\t= EXYNOS_UFS_OPT_HAS_APB_CLK_CTRL |
\t\t\t\t  EXYNOS_UFS_OPT_BROKEN_AUTO_CLK_CTRL |
\t\t\t\t  EXYNOS_UFS_OPT_BROKEN_RX_SEL_IDX |
\t\t\t\t  EXYNOS_UFS_OPT_SKIP_CONNECTION_ESTAB |
\t\t\t\t  EXYNOS_UFS_OPT_USE_SW_HIBERN8_TIMER |
\t\t\t\t  EXYNOS_UFS_OPT_UFSPR_SECURE,
\t.iocc_mask\t\t= UFS_EXYNOS8895_SHARABLE,"""

assert old_opts in txt, "exynos8895_ufs_drvs opts block not found!"
txt = txt.replace(old_opts, new_opts, 1)

# Add clean boot breadcrumbs in exynos_ufs_init & exynos_ufs_config_smu
if "Exynos8895 UFS: skipping TZPC-protected UFSP" not in txt:
    smu_old = "\tif (ufs->opts & EXYNOS_UFS_OPT_UFSPR_SECURE)\n\t\treturn;"
    smu_new = '\tif (ufs->opts & EXYNOS_UFS_OPT_UFSPR_SECURE) {\n\t\tdev_info(ufs->hba->dev, "Exynos8895 UFS: skipping TZPC-protected UFSP/SMU MMIO\\n");\n\t\treturn;\n\t}'
    assert smu_old in txt, "UFSPR_SECURE check not found"
    txt = txt.replace(smu_old, smu_new, 1)

p.write_text(txt)
print("[OK] Patched drivers/ufs/host/ufs-exynos.c with EXYNOS_UFS_OPT_UFSPR_SECURE!")
PYEOF

echo "=== STEP 2: 1-file incremental compile (ufs-exynos.o -> Image) ==="
cd "$K"
date
make -j8 ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- Image
date
ls -lh arch/arm64/boot/Image

echo "=== STEP 3: Repack uniLoader + boot.img + s8-debian-pass6b-ufs-fix.tar (reusing cached ramdisk.cpio.xz!) ==="
UNILOADER=/root/build/src/uniLoader
cd "$UNILOADER"
cp /root/build/linux-7.3.8/arch/arm64/boot/Image blob/Image
cp /root/build/linux-7.3.8/arch/arm64/boot/dts/exynos/exynos8895-dreamlte.dtb blob/dtb
cp /root/build/ramdisk.cpio.xz blob/ramdisk
make ARCH=aarch64 CROSS_COMPILE=aarch64-linux-gnu- -j8
ls -lh "$UNILOADER/uniLoader"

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

boot_img = pad(hdr) + pad(kernel) + pad(ramdisk) + pad(dt) + b"SEANDROIDENFORCE"
with open(out_boot_img, "wb") as f:
    f.write(boot_img)

print(f"Packed {out_boot_img}: {len(boot_img)} bytes ({len(boot_img)/1048576:.2f} MiB)")
if len(boot_img) > 40960000:
    raise SystemExit("ERROR: exceeds 40MB BOOT limit!")
PYEOF

cd /root/build
tar --format=ustar -cf /root/build/s8-debian-pass6b-ufs-fix.tar boot.img
mkfs.vfat -F 32 /dev/vdb >/dev/null
mount /dev/vdb /mnt/out
cp /root/build/s8-debian-pass6b-ufs-fix.tar /mnt/out/
sha256sum /root/build/boot.img /root/build/s8-debian-pass6b-ufs-fix.tar > /mnt/out/build_info_pass6b.txt
cat /mnt/out/build_info_pass6b.txt

cd /
umount /mnt/out
umount /tmp
umount /root/build
echo "=== PASS 6B FAST FIX COMPLETE ==="
