#!/bin/bash
set -euo pipefail

mkdir -p /root/build /mnt/out
mountpoint -q /root/build || mount /dev/vdc /root/build
mkdir -p /root/build/tmp
chmod 1777 /root/build/tmp
mountpoint -q /tmp || mount --bind /root/build/tmp /tmp
export TMPDIR=/tmp

K=/root/build/linux-7.3.8

echo "=== STEP 1: Patch ufs-exynos.c (skip Exynos7 0x9540 sync_pattern_mask + export exynos8895_ufs_get_upmcrs) ==="
python3 - <<'PYEOF'
from pathlib import Path

p = Path("/root/build/linux-7.3.8/drivers/ufs/host/ufs-exynos.c")
txt = p.read_text()

# 1a. Skip Exynos7-only 0x9540 sync_pattern_mask on Exynos 8895 (SKIP_CONFIG_PHY_ATTR)
old_sync = "\t\texynos_ufs_config_sync_pattern_mask(ufs, dev_req_params);"
new_sync = "\t\tif (!(ufs->opts & EXYNOS_UFS_OPT_SKIP_CONFIG_PHY_ATTR))\n\t\t\texynos_ufs_config_sync_pattern_mask(ufs, dev_req_params);"
if "if (!(ufs->opts & EXYNOS_UFS_OPT_SKIP_CONFIG_PHY_ATTR))\n\t\t\texynos_ufs_config_sync_pattern_mask" not in txt:
    assert old_sync in txt, "sync_pattern_mask call not found"
    txt = txt.replace(old_sync, new_sync, 1)

# 1b. Add exynos8895_ufs_get_upmcrs() matching Samsung UFS_VER_0004 UFSHCD_QUIRK_GET_UPMCRS_DIRECT
if "exynos8895_ufs_get_upmcrs" not in txt:
    anchor = "static const struct of_device_id exynos_ufs_of_match[] = {"
    assert anchor in txt, "of_match anchor not found"
    fn = """u8 exynos8895_ufs_get_upmcrs(struct ufs_hba *hba, struct uic_command *cmd)
{
\tstruct exynos_ufs *ufs = ufshcd_get_variant(hba);
\tu32 val = 0;

\tif (!ufs || !of_device_is_compatible(hba->dev->of_node, "samsung,exynos8895-ufs"))
\t\treturn 0;

\tif (cmd->command == UIC_CMD_DME_SET &&
\t    cmd->argument1 == UIC_ARG_MIB(PA_PWRMODE))
\t\tval = unipro_readl(ufs, 0x78EC);
\telse if (cmd->command == UIC_CMD_DME_HIBER_ENTER)
\t\tval = unipro_readl(ufs, 0x7868);
\telse if (cmd->command == UIC_CMD_DME_HIBER_EXIT)
\t\tval = unipro_readl(ufs, 0x7878);

\tdev_info(hba->dev, "Exynos8895 UPMCRS direct read (cmd=0x%x) -> 0x%x\\n",
\t\t cmd->command, val);
\treturn val & 0x7;
}
EXPORT_SYMBOL_GPL(exynos8895_ufs_get_upmcrs);

"""
    txt = txt.replace(anchor, fn + anchor, 1)

p.write_text(txt)
print("[OK] Patched drivers/ufs/host/ufs-exynos.c")

# 1c. Patch drivers/ufs/core/ufshcd.c to consult exynos8895_ufs_get_upmcrs when HCS.UPMCRS == 0
cp = Path("/root/build/linux-7.3.8/drivers/ufs/core/ufshcd.c")
ctxt = cp.read_text()

if "exynos8895_ufs_get_upmcrs" not in ctxt:
    decl_anchor = "static int ufshcd_uic_pwr_ctrl(struct ufs_hba *hba, struct uic_command *cmd)"
    assert decl_anchor in ctxt, "ufshcd_uic_pwr_ctrl not found"
    ctxt = ctxt.replace(
        decl_anchor,
        "extern u8 exynos8895_ufs_get_upmcrs(struct ufs_hba *hba, struct uic_command *cmd);\n\n" + decl_anchor,
        1
    )

    old_chk = """check_upmcrs:
\tstatus = ufshcd_get_upmcrs(hba);
\tif (status != PWR_LOCAL) {"""
    new_chk = """check_upmcrs:
\tstatus = ufshcd_get_upmcrs(hba);
\tif (status == PWR_OK) {
\t\tu8 direct = exynos8895_ufs_get_upmcrs(hba, cmd);
\t\tif (direct)
\t\t\tstatus = direct;
\t}
\tif (status != PWR_LOCAL) {"""
    assert old_chk in ctxt, "check_upmcrs block not found"
    ctxt = ctxt.replace(old_chk, new_chk, 1)
    cp.write_text(ctxt)
    print("[OK] Patched drivers/ufs/core/ufshcd.c with Exynos 8895 UPMCRS direct read!")
PYEOF

echo "=== STEP 2: Fast 2-file compile (ufshcd.o + ufs-exynos.o -> Image) ==="
cd "$K"
date
make -j8 ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- Image
date

echo "=== STEP 3: Repack uniLoader + recovery.img + s8-debian-pass7-ufs-recovery.tar (reusing SSH+AutoWiFi ramdisk!) ==="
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
tar --format=ustar -cf /root/build/s8-debian-pass7-ufs-recovery.tar recovery.img
mkfs.vfat -F 32 /dev/vdb >/dev/null
mount /dev/vdb /mnt/out
cp /root/build/s8-debian-pass7-ufs-recovery.tar /mnt/out/
sha256sum /root/build/recovery.img /root/build/s8-debian-pass7-ufs-recovery.tar > /mnt/out/build_info_pass7.txt
cat /mnt/out/build_info_pass7.txt

cd /
umount /mnt/out
umount /tmp
umount /root/build
echo "=== PASS 7 UFS UPMCRS FIX COMPLETE ==="
