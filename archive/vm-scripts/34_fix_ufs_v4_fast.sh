#!/bin/bash
set -euo pipefail

mkdir -p /root/build /mnt/out
mountpoint -q /root/build || mount /dev/vdc /root/build
mkdir -p /root/build/tmp
chmod 1777 /root/build/tmp
mountpoint -q /tmp || mount --bind /root/build/tmp /tmp
export TMPDIR=/tmp

K=/root/build/linux-7.3.8

echo "=== STEP 1: Rewrite exynos8895 UFS callbacks to match Exynos 8895 UFS v4 (exynos8895-ds.dtsi) ==="
python3 - <<'PYEOF'
from pathlib import Path

p = Path("/root/build/linux-7.3.8/drivers/ufs/host/ufs-exynos.c")
txt = p.read_text()

# Remove our previous exynos8895 block so we replace it cleanly
start_marker = "#define UFS_EXYNOS8895_SHARABLE"
end_marker = "static const struct of_device_id exynos_ufs_of_match[] = {"
i0 = txt.index(start_marker)
i1 = txt.index(end_marker)

new_block = """#define UFS_EXYNOS8895_SHARABLE		(BIT(8) | BIT(9))
#define EXYNOS8895_SYSREG_TCXO_SEL	0x1150

static int exynos8895_ufs_drv_init(struct exynos_ufs *ufs)
{
	int ret;

	ret = exynos_ufs_shareability(ufs);
	if (ret)
		return ret;

	if (ufs->sysreg)
		regmap_update_bits(ufs->sysreg, EXYNOS8895_SYSREG_TCXO_SEL,
				   BIT(0), BIT(0));

	return 0;
}

static int exynos8895_ufs_pre_link(struct exynos_ufs *ufs)
{
	struct ufs_hba *hba = ufs->hba;
	u32 prd = ufs->mclk_rate ? DIV_ROUND_UP(NSEC_PER_SEC, ufs->mclk_rate) : 5;
	int i;

	if (ufs->avail_ln_rx == 0 || ufs->avail_ln_tx == 0) {
		ufshcd_dme_get(hba, UIC_ARG_MIB(PA_AVAILRXDATALANES),
			       &ufs->avail_ln_rx);
		ufshcd_dme_get(hba, UIC_ARG_MIB(PA_AVAILTXDATALANES),
			       &ufs->avail_ln_tx);
		if (!ufs->avail_ln_rx)
			ufs->avail_ln_rx = 2;
		if (!ufs->avail_ln_tx)
			ufs->avail_ln_tx = 2;
	}

	/* Exynos 8895 PCS/UniPro init sequence (from Samsung exynos8895-ds.dtsi) */
	ufshcd_dme_set(hba, UIC_ARG_MIB(0x200), 0x40);
	for_each_ufs_rx_lane(ufs, i) {
		ufshcd_dme_set(hba, UIC_ARG_MIB_SEL(0x12, i), prd);
		ufshcd_dme_set(hba, UIC_ARG_MIB_SEL(0x5c, i), 0x38);
		ufshcd_dme_set(hba, UIC_ARG_MIB_SEL(0x0f, i), 0x00);
		ufshcd_dme_set(hba, UIC_ARG_MIB_SEL(0x65, i), 0x01);
		ufshcd_dme_set(hba, UIC_ARG_MIB_SEL(0x69, i), 0x01);
		ufshcd_dme_set(hba, UIC_ARG_MIB_SEL(0x21, i), 0x00);
		ufshcd_dme_set(hba, UIC_ARG_MIB_SEL(0x22, i), 0x00);
		ufshcd_dme_set(hba, UIC_ARG_MIB_SEL(0x84, i), 0x01);
	}
	for_each_ufs_tx_lane(ufs, i) {
		ufshcd_dme_set(hba, UIC_ARG_MIB_SEL(0xaa, i), prd);
		ufshcd_dme_set(hba, UIC_ARG_MIB_SEL(0x04, i), 0x01);
	}
	ufshcd_dme_set(hba, UIC_ARG_MIB(0x200), 0x00);

	ufshcd_dme_set(hba, UIC_ARG_MIB(0x9536), 0x4e20);
	ufshcd_dme_set(hba, UIC_ARG_MIB(PA_LOCAL_TX_LCC_ENABLE), 0x0);

	return 0;
}

static int exynos8895_ufs_post_link(struct exynos_ufs *ufs)
{
	struct ufs_hba *hba = ufs->hba;
	int i;

	ufshcd_dme_set(hba, UIC_ARG_MIB(0x9529), 0x01);
	ufshcd_dme_set(hba, UIC_ARG_MIB(0x15a4), 0xfa);
	ufshcd_dme_set(hba, UIC_ARG_MIB(0x9529), 0x00);

	ufshcd_dme_set(hba, UIC_ARG_MIB(0x200), 0x40);
	for_each_ufs_rx_lane(ufs, i) {
		ufshcd_dme_set(hba, UIC_ARG_MIB_SEL(0x35, i), 0x05);
		ufshcd_dme_set(hba, UIC_ARG_MIB_SEL(0x73, i), 0x01);
		ufshcd_dme_set(hba, UIC_ARG_MIB_SEL(0x41, i), 0x02);
		ufshcd_dme_set(hba, UIC_ARG_MIB_SEL(0x42, i), 0xac);
	}
	ufshcd_dme_set(hba, UIC_ARG_MIB(0x200), 0x00);

	return 0;
}

static struct exynos_ufs_uic_attr exynos8895_uic_attr = {
	.tx_trailingclks		= 0x10,
	.pa_dbg_clk_period_off		= PA_DBG_CLK_PERIOD,
	.pa_dbg_opt_suite1_val		= 0x2e820183,
	.pa_dbg_opt_suite1_off		= PA_DBG_OPTION_SUITE,
};

static const struct exynos_ufs_drv_data exynos8895_ufs_drvs = {
	.uic_attr		= &exynos8895_uic_attr,
	.quirks			= UFSHCD_QUIRK_PRDT_BYTE_GRAN |
				  UFSHCI_QUIRK_SKIP_RESET_INTR_AGGR |
				  UFSHCD_QUIRK_BROKEN_OCS_FATAL_ERROR |
				  UFSHCD_QUIRK_SKIP_DEF_UNIPRO_TIMEOUT_SETTING,
	.opts			= EXYNOS_UFS_OPT_HAS_APB_CLK_CTRL |
				  EXYNOS_UFS_OPT_BROKEN_AUTO_CLK_CTRL |
				  EXYNOS_UFS_OPT_SKIP_CONFIG_PHY_ATTR |
				  EXYNOS_UFS_OPT_BROKEN_RX_SEL_IDX |
				  EXYNOS_UFS_OPT_UFSPR_SECURE,
	.iocc_mask		= UFS_EXYNOS8895_SHARABLE,
	.drv_init		= exynos8895_ufs_drv_init,
	.pre_link		= exynos8895_ufs_pre_link,
	.post_link		= exynos8895_ufs_post_link,
	.pre_pwr_change		= exynosauto_ufs_pre_pwr_change,
};

"""

txt = txt[:i0] + new_block + txt[i1:]

# Also make exynos-ufshc probe asynchronously so boot NEVER stalls even if UFS retries!
old_drv = """\t.driver\t= {
\t\t.name\t= "exynos-ufshc","""
new_drv = """\t.driver\t= {
\t\t.name\t= "exynos-ufshc",
\t\t.probe_type = PROBE_PREFER_ASYNCHRONOUS,"""
if "PROBE_PREFER_ASYNCHRONOUS" not in txt:
    assert old_drv in txt, "exynos_ufs_pltform driver block not found"
    txt = txt.replace(old_drv, new_drv, 1)

p.write_text(txt)
print("[OK] Updated drivers/ufs/host/ufs-exynos.c with exact Exynos 8895 UFS v4 callbacks + async probe!")
PYEOF

echo "=== STEP 2: 1-file incremental compile (ufs-exynos.o -> Image) ==="
cd "$K"
date
make -j8 ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- Image
date
ls -lh arch/arm64/boot/Image

echo "=== STEP 3: Repack uniLoader + boot.img + s8-debian-pass6c-ufs-v4.tar ==="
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
tar --format=ustar -cf /root/build/s8-debian-pass6c-ufs-v4.tar boot.img
mkfs.vfat -F 32 /dev/vdb >/dev/null
mount /dev/vdb /mnt/out
cp /root/build/s8-debian-pass6c-ufs-v4.tar /mnt/out/
sha256sum /root/build/boot.img /root/build/s8-debian-pass6c-ufs-v4.tar > /mnt/out/build_info_pass6c.txt
cat /mnt/out/build_info_pass6c.txt

cd /
umount /mnt/out
umount /tmp
umount /root/build
echo "=== PASS 6C UFS V4 FIX COMPLETE ==="
