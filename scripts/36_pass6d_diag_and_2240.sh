#!/bin/bash
set -euo pipefail

mkdir -p /root/build /mnt/out
mountpoint -q /root/build || mount /dev/vdc /root/build
mkdir -p /root/build/tmp
chmod 1777 /root/build/tmp
mountpoint -q /tmp || mount --bind /root/build/tmp /tmp
export TMPDIR=/tmp

K=/root/build/linux-7.3.8

echo "=== STEP 0: Dump HCI_* defines from ufs-exynos.c for reference ==="
head -n 95 "$K/drivers/ufs/host/ufs-exynos.c"

echo "=== STEP 1: Cap simple-framebuffer height to 2240 (100% above cracked bottom OLED glass!) ==="
python3 - <<'PYEOF'
from pathlib import Path

p = Path("/root/build/linux-7.3.8/arch/arm64/boot/dts/exynos/exynos8895-dreamlte.dts")
txt = p.read_text()
old_fb = """\t\tframebuffer: framebuffer@cc000000 {
\t\t\tcompatible = "simple-framebuffer";
\t\t\treg = <0 0xcc000000 (1440 * 2960 * 4)>;
\t\t\twidth = <1440>;
\t\t\theight = <2960>;
\t\t\tstride = <(1440 * 4)>;
\t\t\tformat = "a8r8g8b8";
\t\t};"""
new_fb = """\t\tframebuffer: framebuffer@cc000000 {
\t\t\tcompatible = "simple-framebuffer";
\t\t\treg = <0 0xcc000000 (1440 * 2240 * 4)>;
\t\t\twidth = <1440>;
\t\t\theight = <2240>;
\t\t\tstride = <(1440 * 4)>;
\t\t\tformat = "a8r8g8b8";
\t\t};"""
if old_fb in txt:
    txt = txt.replace(old_fb, new_fb, 1)
    p.write_text(txt)
    print("[OK] Capped framebuffer height to 2240 (above cracked bottom glass)!")
else:
    print("[INFO] framebuffer height already updated")
PYEOF

echo "=== STEP 2: Add crisp pr_err breadcrumbs to exynos8895-g3d-pd.c & ufs-exynos.c ==="
python3 - <<'PYEOF'
from pathlib import Path

# 2a. ufs-exynos.c breadcrumbs
p = Path("/root/build/linux-7.3.8/drivers/ufs/host/ufs-exynos.c")
txt = p.read_text()

patches = [
    (
        "\tret = exynos_ufs_get_clk_info(ufs);",
        '\tdev_err(dev, "[UFS-1] exynos_ufs_init: drv_init done, getting clk info...\\n");\n\tret = exynos_ufs_get_clk_info(ufs);\n\tdev_err(dev, "[UFS-2] clk_info ret=%d pclk=%lu mclk=%lu div=%u\\n", ret, ufs->pclk_rate, ufs->mclk_rate, ufs->pclk_div);'
    ),
    (
        "\t\tret = exynos_ufs_host_reset(hba);",
        '\t\tdev_err(hba->dev, "[UFS-3] hce PRE_CHANGE: host_reset...\\n");\n\t\tret = exynos_ufs_host_reset(hba);\n\t\tdev_err(hba->dev, "[UFS-4] host_reset ret=%d, dev_hw_reset...\\n", ret);'
    ),
    (
        "\texynos_ufs_calc_pwm_clk_div(ufs);",
        '\tdev_err(hba->dev, "[UFS-5] hce POST_CHANGE: calc_pwm_clk_div...\\n");\n\texynos_ufs_calc_pwm_clk_div(ufs);'
    ),
    (
        "\t/* m-phy */\n\texynos_ufs_phy_init(ufs);",
        '\tdev_err(hba->dev, "[UFS-6] pre_link done, calling phy_init...\\n");\n\t/* m-phy */\n\texynos_ufs_phy_init(ufs);\n\tdev_err(hba->dev, "[UFS-7] phy_init done!\\n");'
    ),
    (
        "\t/* Exynos 8895 PCS/UniPro init sequence (from Samsung exynos8895-ds.dtsi) */",
        '\tdev_err(hba->dev, "[UFS-5b] exynos8895_ufs_pre_link: lanes rx=%u tx=%u prd=%u\\n", ufs->avail_ln_rx, ufs->avail_ln_tx, prd);\n\t/* Exynos 8895 PCS/UniPro init sequence (from Samsung exynos8895-ds.dtsi) */'
    ),
]
for old, new in patches:
    if new not in txt:
        assert old in txt, f"Not found in ufs-exynos.c: {old!r}"
        txt = txt.replace(old, new, 1)
p.write_text(txt)
print("[OK] Added UFS-1..UFS-7 breadcrumbs to ufs-exynos.c")

# 2b. exynos8895-g3d-pd.c breadcrumbs
gp = Path("/root/build/linux-7.3.8/drivers/pmdomain/samsung/exynos8895-g3d-pd.c")
gtxt = gp.read_text()
if "[G3D-1]" not in gtxt:
    gtxt = gtxt.replace(
        '\tdev_info(dev, "G3D initial PMU status=0x%08x, switch_clk=%lu Hz\\n",',
        '\tdev_err(dev, "[G3D-1] initial PMU status=0x%08x, switch_clk=%lu Hz\\n",'
    )
    gtxt = gtxt.replace(
        '\tdev_info(dev, "Exynos8895 G3D power domain ON!',
        '\tdev_err(dev, "[G3D-2] Exynos8895 G3D power domain ON!'
    )
    gp.write_text(gtxt)
    print("[OK] Added G3D-1..G3D-2 breadcrumbs to exynos8895-g3d-pd.c")
PYEOF

echo "=== STEP 3: Fast 2-file compile + DTB + repack ==="
cd "$K"
make -j8 ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- Image exynos/exynos8895-dreamlte.dtb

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
tar --format=ustar -cf /root/build/s8-debian-pass6d-diag.tar boot.img
mkfs.vfat -F 32 /dev/vdb >/dev/null
mount /dev/vdb /mnt/out
cp /root/build/s8-debian-pass6d-diag.tar /mnt/out/
sha256sum /root/build/boot.img /root/build/s8-debian-pass6d-diag.tar > /mnt/out/build_info_pass6d.txt
cat /mnt/out/build_info_pass6d.txt

cd /
umount /mnt/out
umount /tmp
umount /root/build
echo "=== PASS 6D COMPLETE ==="
