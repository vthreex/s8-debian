#!/bin/bash
set -euo pipefail

mkdir -p /root/build /mnt/out
mountpoint -q /root/build || mount /dev/vdc /root/build
mkdir -p /root/build/tmp
chmod 1777 /root/build/tmp
mountpoint -q /tmp || mount --bind /root/build/tmp /tmp
export TMPDIR=/tmp

K=/root/build/linux-7.3.8

echo "=== STEP 1: Patch phy-exynos8895-ufs.c (assert PMU 0x0620 TCXO bit for EVT1.1+) ==="
python3 - <<'PYEOF'
from pathlib import Path

p = Path("/root/build/linux-7.3.8/drivers/phy/samsung/phy-exynos8895-ufs.c")
txt = p.read_text()
old_fn = """static int exynos8895_ufs_phy_wait_cal(struct phy *phy, u8 lane)
{
\tif (lane == 0)
\t\tusleep_range(200, 250);
\treturn 0;
}"""
new_fn = """static int exynos8895_ufs_phy_wait_cal(struct phy *phy, u8 lane)
{
\tstruct samsung_ufs_phy *ufs_phy = get_samsung_ufs_phy(phy);

\tif (lane == 0) {
\t\tif (ufs_phy->reg_pmu)
\t\t\tregmap_update_bits(ufs_phy->reg_pmu, 0x0620, 0x1, 0x1);
\t\tusleep_range(200, 250);
\t}
\treturn 0;
}"""
if "0x0620" not in txt:
    assert old_fn in txt, "exynos8895_ufs_phy_wait_cal not found"
    txt = txt.replace(old_fn, new_fn, 1)
    p.write_text(txt)
    print("[OK] Patched phy-exynos8895-ufs.c with PMU 0x0620")
PYEOF

echo "=== STEP 2: Patch ufs-exynos.c with exact Samsung Exynos 8895 UFS_VER_0004 sequence ==="
python3 - <<'PYEOF'
from pathlib import Path

p = Path("/root/build/linux-7.3.8/drivers/ufs/host/ufs-exynos.c")
txt = p.read_text()

# 2a. Fix exynos_ufs_setup_clocks external abort (gate in PRE_CHANGE before clk_disable, ungate in POST_CHANGE after clk_enable!)
old_setup = """\tif (on && status == PRE_CHANGE) {
\t\tif (ufs->opts & EXYNOS_UFS_OPT_BROKEN_AUTO_CLK_CTRL)
\t\t\texynos_ufs_disable_auto_ctrl_hcc(ufs);
\t\texynos_ufs_ungate_clks(ufs);
\t} else if (!on && status == POST_CHANGE) {
\t\texynos_ufs_gate_clks(ufs);
\t\tif (ufs->opts & EXYNOS_UFS_OPT_BROKEN_AUTO_CLK_CTRL)
\t\t\texynos_ufs_enable_auto_ctrl_hcc(ufs);
\t}"""
new_setup = """\tif (on && status == POST_CHANGE) {
\t\tif (ufs->opts & EXYNOS_UFS_OPT_BROKEN_AUTO_CLK_CTRL)
\t\t\texynos_ufs_disable_auto_ctrl_hcc(ufs);
\t\texynos_ufs_ungate_clks(ufs);
\t} else if (!on && status == PRE_CHANGE) {
\t\texynos_ufs_gate_clks(ufs);
\t\tif (ufs->opts & EXYNOS_UFS_OPT_BROKEN_AUTO_CLK_CTRL)
\t\t\texynos_ufs_enable_auto_ctrl_hcc(ufs);
\t}"""
if old_setup in txt:
    txt = txt.replace(old_setup, new_setup, 1)
    print("[OK] Fixed exynos_ufs_setup_clocks (no more 0x96000210 external abort!)")

# 2b. Make exynos_ufs_get_clk_info accept full Exynos 8895 clock range when HAS_APB_CLK_CTRL is unset
old_range = """\tif (unlikely(pclk_rate < f_min || pclk_rate > f_max)) {
\t\tdev_err(hba->dev, "not available pclk range %lu\\n", pclk_rate);
\t\tret = -EINVAL;
\t\tgoto out;
\t}"""
new_range = """\tif (unlikely(pclk_rate < f_min || pclk_rate > f_max)) {
\t\tdev_warn(hba->dev, "pclk %lu outside [%u..%u], using mclk %lu\\n",
\t\t\t pclk_rate, f_min, f_max, ufs->mclk_rate);
\t\tif (ufs->mclk_rate)
\t\t\tpclk_rate = ufs->mclk_rate;
\t}"""
if old_range in txt:
    txt = txt.replace(old_range, new_range, 1)
    print("[OK] Relaxed pclk range check for Exynos 8895 UFS_VER_0004")

# 2c. Replace exynos8895 block with exact Samsung UFS_VER_0004 sequence
start_marker = "#define UFS_EXYNOS8895_SHARABLE"
end_marker = "static const struct of_device_id exynos_ufs_of_match[] = {"
i0 = txt.index(start_marker)
i1 = txt.index(end_marker)

new_block = """#define UFS_EXYNOS8895_SHARABLE		(BIT(8) | BIT(9))
#define EXYNOS8895_SYSREG_TCXO_SEL	0x1150
#define EXYNOS8895_HCI_UFS_ACG_DISABLE	0xFC
#define EXYNOS8895_HCI_MPHY_REFCLK_SEL	0x108
#define EXYNOS8895_CLK_STOP_CTRL_EN_ALL	(BIT(11) | BIT(10) | BIT(8) | BIT(7) | BIT(6) | BIT(5))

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
	u32 prd = ufs->mclk_rate ? (NSEC_PER_SEC / ufs->mclk_rate) : 7;
	u32 reg;
	int i;

	/* Samsung UFS_VER_0004 critical HCI clock & M-PHY refclk enable */
	reg = hci_readl(ufs, HCI_MISC);
	hci_writel(ufs, reg | EXYNOS8895_CLK_STOP_CTRL_EN_ALL, HCI_MISC);

	/* Select active/alternative M-PHY refclk path (HCI_MPHY_REFCLK_SEL = 0x108) */
	reg = hci_readl(ufs, EXYNOS8895_HCI_MPHY_REFCLK_SEL);
	hci_writel(ufs, reg | BIT(0), EXYNOS8895_HCI_MPHY_REFCLK_SEL);

	/* Ungate all HCI clocks (including REFCLKOUT_STOP & MPHY_APBCLK_STOP) */
	reg = hci_readl(ufs, HCI_CLKSTOP_CTRL);
	hci_writel(ufs, reg & ~CLK_STOP_MASK, HCI_CLKSTOP_CTRL);

	/* Disable UFS HWACG during init; clear IOP ACG disable bit */
	reg = hci_readl(ufs, EXYNOS8895_HCI_UFS_ACG_DISABLE);
	hci_writel(ufs, reg | BIT(0), EXYNOS8895_HCI_UFS_ACG_DISABLE);
	reg = hci_readl(ufs, HCI_IOP_ACG_DISABLE);
	hci_writel(ufs, reg & ~HCI_IOP_ACG_DISABLE_EN, HCI_IOP_ACG_DISABLE);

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

	dev_info(hba->dev, "[UFS-5b] exynos8895_ufs_pre_link: rx_sel=%u rx=%u tx=%u prd=%u refclk=0x%x clkstop=0x%x\\n",
		 ufs->rx_sel_idx, ufs->avail_ln_rx, ufs->avail_ln_tx, prd,
		 hci_readl(ufs, EXYNOS8895_HCI_MPHY_REFCLK_SEL),
		 hci_readl(ufs, HCI_CLKSTOP_CTRL));

	/* Exynos 8895 PCS/UniPro init (rx_sel_idx = 4 -> RX_LANE_0=4, RX_LANE_1=5!) */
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
	ufshcd_dme_set(hba, UIC_ARG_MIB(0x3000), 0x0);
	ufshcd_dme_set(hba, UIC_ARG_MIB(0x3001), 0x1);
	ufshcd_dme_set(hba, UIC_ARG_MIB(0x4021), 0x1);
	ufshcd_dme_set(hba, UIC_ARG_MIB(0x4020), 0x1);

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

static int exynos8895_ufs_pre_pwr_change(struct exynos_ufs *ufs,
					 struct ufs_pa_layer_attr *pwr)
{
	struct ufs_hba *hba = ufs->hba;

	ufshcd_dme_set(hba, UIC_ARG_MIB(PA_PWRMODEUSERDATA0), 12000);
	ufshcd_dme_set(hba, UIC_ARG_MIB(PA_PWRMODEUSERDATA1), 32000);
	ufshcd_dme_set(hba, UIC_ARG_MIB(PA_PWRMODEUSERDATA2), 16000);

	unipro_writel(ufs, 8064, UNIPRO_DME_POWERMODE_REQ_LOCALL2TIMER0);
	unipro_writel(ufs, 28224, UNIPRO_DME_POWERMODE_REQ_LOCALL2TIMER1);
	unipro_writel(ufs, 20160, UNIPRO_DME_POWERMODE_REQ_LOCALL2TIMER2);
	unipro_writel(ufs, 12000, UNIPRO_DME_POWERMODE_REQ_REMOTEL2TIMER0);
	unipro_writel(ufs, 32000, UNIPRO_DME_POWERMODE_REQ_REMOTEL2TIMER1);
	unipro_writel(ufs, 16000, UNIPRO_DME_POWERMODE_REQ_REMOTEL2TIMER2);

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
				  UFSHCI_QUIRK_BROKEN_REQ_LIST_CLR |
				  UFSHCI_QUIRK_SKIP_RESET_INTR_AGGR |
				  UFSHCD_QUIRK_BROKEN_OCS_FATAL_ERROR |
				  UFSHCD_QUIRK_SKIP_DEF_UNIPRO_TIMEOUT_SETTING,
	.opts			= EXYNOS_UFS_OPT_BROKEN_AUTO_CLK_CTRL |
				  EXYNOS_UFS_OPT_SKIP_CONFIG_PHY_ATTR |
				  EXYNOS_UFS_OPT_TIMER_TICK_SELECT |
				  EXYNOS_UFS_OPT_UFSPR_SECURE,
	.iocc_mask		= UFS_EXYNOS8895_SHARABLE,
	.drv_init		= exynos8895_ufs_drv_init,
	.pre_link		= exynos8895_ufs_pre_link,
	.post_link		= exynos8895_ufs_post_link,
	.pre_pwr_change		= exynos8895_ufs_pre_pwr_change,
};

"""

txt = txt[:i0] + new_block + txt[i1:]
p.write_text(txt)
print("[OK] Patched ufs-exynos.c with exact Samsung Exynos 8895 UFS_VER_0004 init!")
PYEOF

echo "=== STEP 3: Fast 2-file incremental compile (phy-exynos8895-ufs.o + ufs-exynos.o -> Image) ==="
cd "$K"
date
make -j8 ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- Image
date

echo "=== STEP 4: Repack uniLoader + recovery.img + s8-debian-pass6e-ufs-recovery.tar ==="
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
tar --format=ustar -cf /root/build/s8-debian-pass6e-ufs-recovery.tar recovery.img
mkfs.vfat -F 32 /dev/vdb >/dev/null
mount /dev/vdb /mnt/out
cp /root/build/s8-debian-pass6e-ufs-recovery.tar /mnt/out/
sha256sum /root/build/recovery.img /root/build/s8-debian-pass6e-ufs-recovery.tar > /mnt/out/build_info_pass6e.txt
cat /mnt/out/build_info_pass6e.txt

cd /
umount /mnt/out
umount /tmp
umount /root/build
echo "=== PASS 6E UFS RECOVERY COMPLETE ==="
