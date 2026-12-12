#!/bin/bash
set -euo pipefail

mkdir -p /root/build /mnt/out
mountpoint -q /root/build || mount /dev/vdc /root/build
mkdir -p /root/build/tmp && chmod 1777 /root/build/tmp
mountpoint -q /tmp || mount --bind /root/build/tmp /tmp
export TMPDIR=/tmp

K=/root/build/linux-7.3.8
ROOTFS=/root/build/debian-arm64-rootfs
cd "$K"

echo "=== 1. Inspect dw_pcie_host_get_resources & brcmf_pcie_get_resource ==="
grep -n -A 45 "static int dw_pcie_host_get_resources" "$K/drivers/pci/controller/dwc/pcie-designware-host.c"
grep -n -A 35 "brcmf_pcie_get_resource(" "$K/drivers/net/wireless/broadcom/brcm80211/brcmfmac/pcie.c" | head -n 40
grep -n -A 30 "brcmf_pcie_request_irq(" "$K/drivers/net/wireless/broadcom/brcm80211/brcmfmac/pcie.c" | head -n 35

echo "=== 2. Update pci-exynos8895.c ==="
cat <<'EOF_DRV' > "$K/drivers/pci/controller/dwc/pci-exynos8895.c"
// SPDX-License-Identifier: GPL-2.0
/*
 * Exynos 8895 PCIe0 host controller driver (for Galaxy S8 / dreamlte BCM4361)
 * Ported to mainline Linux 7.x DesignWare PCIe core from Samsung Exynos 8895 CAL.
 */

#include <linux/clk.h>
#include <linux/delay.h>
#include <linux/gpio/consumer.h>
#include <linux/interrupt.h>
#include <linux/kernel.h>
#include <linux/mfd/syscon.h>
#include <linux/module.h>
#include <linux/of.h>
#include <linux/pci.h>
#include <linux/platform_device.h>
#include <linux/regmap.h>

#include "pcie-designware.h"

/* ELBI registers */
#define PCIE_IRQ_PULSE			0x000
#define IRQ_INTA_ASSERT			BIT(0)
#define IRQ_INTB_ASSERT			BIT(2)
#define IRQ_INTC_ASSERT			BIT(4)
#define IRQ_INTD_ASSERT			BIT(6)
#define IRQ_LINK_DOWN			BIT(30)
#define PCIE_IRQ_LEVEL			0x004
#define PCIE_IRQ_SPECIAL		0x008
#define PCIE_IRQ_EN_PULSE		0x00c
#define PCIE_IRQ_EN_LEVEL		0x010
#define PCIE_IRQ_EN_SPECIAL		0x014
#define PCIE_SW_WAKE			0x018
#define PCIE_BUS_EN			BIT(1)
#define PCIE_APP_LTSSM_ENABLE		0x02c
#define PCIE_IRQ_TOE_EN_PULSE2		0x034
#define PCIE_L1_BUG_FIX_ENABLE		0x038
#define PCIE_ELBI_RDLH_LINKUP		0x074
#define PCIE_PM_DSTATE			0x088
#define PCIE_APP_REQ_EXIT_L1_MODE	0x0f4
#define APP_REQ_EXIT_L1_MODE		BIT(0)
#define L1_REQ_NAK_CONTROL_MASTER	BIT(4)
#define PCIE_LINKDOWN_RST_CTRL_SEL	0x1b8
#define PCIE_LINKDOWN_RST_MANUAL	BIT(1)
#define PCIE_SOFT_CORE_RESET		0x1d0
#define PCIE_STATE_HISTORY_CHECK	0x274
#define HISTORY_BUFFER_ENABLE		BIT(0)
#define PCIE_PCS_G_RST			0x288
#define PCIE_PHY_PCS_PMA_RST		0x28c
#define PCIE_MAC_RST			0x290
#define PCIE_QCH_SEL			0x2c8

/* PMU registers (syscon 0x16480000) */
#define PMU_WAKEUP_MASK			0x0610
#define PMU_WAKEUP_MASK_PCIE_WIFI0	BIT(5)
#define PMU_PCIE0_PHY_CONTROL		0x071c
#define PMU_PCIE_PHY_CONTROL_MASK	BIT(0)

/* SYSREG block_base (0x11421044) */
#define SYSREG_PCIE_PHY_CTRL		0x0c
#define BIFURCATION_MODE_DISABLE	BIT(16)
#define LINK0_ENABLE			BIT(14)
#define PCS_LANE0_ENABLE		BIT(12)

/* DBI registers */
#define PM_CAP_ID_OFFSET		0x40
#define EXP_CAP_ID_OFFSET		0x70
#define PCIE_MISC_CONTROL		0x8bc
#define DBI_RO_WR_EN			BIT(0)
#define PCIE_AUX_CLK_FREQ_OFF		0xb40
#define PCIE_AUX_CLK_FREQ_26MHZ		0x1a
#define PCIE_L1_SUBSTATES_OFF		0xb44
#define PCIE_L1_SUB_VAL			0xea

struct exynos8895_pcie {
	struct dw_pcie		pci;
	void __iomem		*phy_base;
	void __iomem		*pcs_base;
	void __iomem		*sysreg_base;
	struct regmap		*pmureg;
	struct clk_bulk_data	*clks;
	int			num_clks;
	struct gpio_desc	*perst_gpio;
	struct gpio_desc	*wlan_en_gpio;
	bool			phy_ready;
};

#define to_exynos8895_pcie(x)	container_of((x), struct exynos8895_pcie, pci)

static const u32 exynos8895_phy_cmn_val[48] = {
	0x01, 0xE1, 0x05, 0x00, 0x88, 0x88, 0x88, 0x04,
	0x31, 0x45, 0x65, 0x24, 0x33, 0x08, 0xA4, 0xFC,
	0xC6, 0x05, 0xE6, 0x80, 0x00, 0x00, 0x00, 0x00,
	0x60, 0x11, 0x00, 0x90, 0x10, 0x04, 0x4E, 0x8E,
	0xC0, 0xFF, 0x9B, 0x52, 0x22, 0x73, 0x47, 0x8C,
	0x40, 0x00, 0x22, 0xFF, 0xFF, 0xFF, 0x00, 0x80,
};

static const u32 exynos8895_phy_trsv_val[156] = {
	/* Ch0 */
	0x31, 0x40, 0x37, 0x99, 0x85, 0x00, 0xC0, 0xFF,
	0xFF, 0x3F, 0x8C, 0xC8, 0x02, 0x01, 0x88, 0x80,
	0x06, 0x90, 0x68, 0x66, 0x09, 0x31, 0x42, 0x44,
	0xC6, 0x18, 0x03, 0x33, 0x58, 0xE7, 0x20, 0x22,
	0x80, 0x38, 0x05, 0x85, 0x00, 0x00, 0x00, 0x7E,
	0x00, 0x00, 0x55, 0x15, 0xAC, 0xAA, 0x3E, 0x00,
	0x00, 0x00, 0x00, 0x3F, 0x00, 0xFF, 0xFF, 0xFF,
	0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
	0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x40,
	0x05, 0x85, 0xFF, 0x00, 0x00, 0x00, 0x00, 0x00,
	/* Ch1 */
	0x81, 0x40, 0x37, 0x99, 0x85, 0x00, 0xC0, 0xFF,
	0xFF, 0x3F, 0x8C, 0xC8, 0x02, 0x01, 0x88, 0x80,
	0x06, 0x90, 0x68, 0x66, 0x09, 0x31, 0x42, 0x44,
	0xC6, 0x18, 0x03, 0x33, 0x58, 0xE7, 0x20, 0x22,
	0x80, 0x38, 0x05, 0x85, 0x00, 0x00, 0x00, 0x7E,
	0x00, 0x00, 0x55, 0x15, 0xAC, 0xAA, 0x3E, 0x00,
	0x00, 0x00, 0x00, 0x3F, 0x00, 0xFF, 0xFF, 0xFF,
	0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
	/* Gen1 */
	0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x40,
	0x05, 0x85, 0xFF, 0x00,
};

static inline void exynos8895_phy_check_rx_elecidle(struct exynos8895_pcie *ep,
						    int val)
{
	u32 reg;

	reg = readl(ep->pcs_base + 0xec);
	reg &= ~BIT(3);
	if (val)
		reg |= BIT(3);
	writel(reg, ep->pcs_base + 0xec);
}

static void exynos8895_phy_config(struct exynos8895_pcie *ep)
{
	void __iomem *elbi = ep->pci.elbi_base;
	void __iomem *phy = ep->phy_base;
	void __iomem *pcs = ep->pcs_base;
	void __iomem *sysreg = ep->sysreg_base;
	u32 val;
	int i;

	writel(readl(sysreg) & ~BIT(1), sysreg);
	val = readl(sysreg + 0x0c);
	val = (((val & ~(0xf << 4)) & ~(0xf << 2)) | (0x3 << 2)) & ~BIT(1);
	writel(val, sysreg + 0x0c);

	/* MAC RST */
	writel(0x0, elbi + PCIE_MAC_RST);
	udelay(10);
	/* PHY PCS & PMA (CMN) RST */
	writel(0x0, elbi + PCIE_PHY_PCS_PMA_RST);
	udelay(10);
	/* pcs_g_rst pulse */
	writel(0x1, elbi + PCIE_PCS_G_RST);
	udelay(10);
	writel(0x0, elbi + PCIE_PCS_G_RST);
	udelay(10);
	writel(0x1, elbi + PCIE_PCS_G_RST);
	udelay(10);

	/* PHY Common block */
	for (i = 0; i < ARRAY_SIZE(exynos8895_phy_cmn_val); i++)
		writel(exynos8895_phy_cmn_val[i], phy + (i * 4));

	/* PHY Transceiver/Receiver block */
	for (i = 0; i < ARRAY_SIZE(exynos8895_phy_trsv_val); i++)
		writel(exynos8895_phy_trsv_val[i], phy + ((0x30 + i) * 4));

	/* TX amplitude control */
	writel(0x14, phy + (0x5c * 4));

	/* TX latency & PCS refclk out control */
	writel(0x70, pcs + 0xf8);
	writel(0x87, pcs + 0x100);
	writel(0x50, pcs + 0x104);

	/* PRGM_TIMEOUT_L1SS_VAL */
	val = readl(pcs + 0x0c);
	val &= ~BIT(1);
	val |= BIT(4);
	writel(val, pcs + 0x0c);

	/* Release MAC and PHY resets */
	writel(0x1, elbi + PCIE_MAC_RST);
	udelay(10);
	writel(0x1, elbi + PCIE_PHY_PCS_PMA_RST);
	udelay(10);

	/* Exynos 8895 (Kangchen) requires rewriting PHY tables after reset release */
	for (i = 0; i < ARRAY_SIZE(exynos8895_phy_cmn_val); i++)
		writel(exynos8895_phy_cmn_val[i], phy + (i * 4));

	for (i = 0; i < ARRAY_SIZE(exynos8895_phy_trsv_val); i++)
		writel(exynos8895_phy_trsv_val[i], phy + ((0x30 + i) * 4));
}

static bool exynos8895_pcie_link_up(struct dw_pcie *pci)
{
	u32 val;

	if (!pci->elbi_base)
		return false;

	val = readl(pci->elbi_base + PCIE_ELBI_RDLH_LINKUP) & 0x1f;
	return (val >= 0x0d && val <= 0x14);
}

static u32 exynos8895_pcie_read_dbi(struct dw_pcie *pci, void __iomem *base,
				    u32 reg, size_t size)
{
	struct exynos8895_pcie *ep = to_exynos8895_pcie(pci);
	bool linked = exynos8895_pcie_link_up(pci);
	u32 val = 0;

	if (!linked && ep->phy_ready)
		exynos8895_phy_check_rx_elecidle(ep, 1);

	dw_pcie_read(base + reg, size, &val);

	if (!linked && ep->phy_ready)
		exynos8895_phy_check_rx_elecidle(ep, 0);

	return val;
}

static void exynos8895_pcie_write_dbi(struct dw_pcie *pci, void __iomem *base,
				      u32 reg, size_t size, u32 val)
{
	struct exynos8895_pcie *ep = to_exynos8895_pcie(pci);
	bool linked = exynos8895_pcie_link_up(pci);

	if (!linked && ep->phy_ready)
		exynos8895_phy_check_rx_elecidle(ep, 1);

	dw_pcie_write(base + reg, size, val);

	if (!linked && ep->phy_ready)
		exynos8895_phy_check_rx_elecidle(ep, 0);
}

static void exynos8895_pcie_setup_exynos_rc(struct exynos8895_pcie *ep)
{
	struct dw_pcie *pci = &ep->pci;
	u32 val;

	dw_pcie_dbi_ro_wr_en(pci);

	/* Samsung Exynos RC IDs */
	dw_pcie_writew_dbi(pci, PCI_VENDOR_ID, PCI_VENDOR_ID_SAMSUNG);
	dw_pcie_writew_dbi(pci, PCI_DEVICE_ID, 0xecec);

	/* Max link width x1, Gen2 capability, 64us L1 exit latency */
	val = dw_pcie_readl_dbi(pci, EXP_CAP_ID_OFFSET + PCI_EXP_LNKCAP);
	val &= ~(PCI_EXP_LNKCAP_L1EL | PCI_EXP_LNKCAP_MLW | PCI_EXP_LNKCAP_SLS);
	val |= (0x7 << 15) | (0x1 << 4) | PCI_EXP_LNKCAP_SLS_5_0GB;
	dw_pcie_writel_dbi(pci, EXP_CAP_ID_OFFSET + PCI_EXP_LNKCAP, val);

	/* 26 MHz auxiliary clock & L1 substates timer */
	dw_pcie_writel_dbi(pci, PCIE_AUX_CLK_FREQ_OFF, PCIE_AUX_CLK_FREQ_26MHZ);
	dw_pcie_writel_dbi(pci, PCIE_L1_SUBSTATES_OFF, PCIE_L1_SUB_VAL);

	/* Clear PM control */
	dw_pcie_writel_dbi(pci, PM_CAP_ID_OFFSET + PCI_PM_CTRL, 0x0);

	/* Target speed = Gen1 (2.5 GT/s) for reliable BCM4361 link bring-up */
	val = dw_pcie_readl_dbi(pci, EXP_CAP_ID_OFFSET + PCI_EXP_LNKCTL2);
	val &= ~0xf;
	val |= 0x1;
	dw_pcie_writel_dbi(pci, EXP_CAP_ID_OFFSET + PCI_EXP_LNKCTL2, val);

	dw_pcie_dbi_ro_wr_dis(pci);

	/* Enable 2-lane bifurcation mode + Link0 + PCS Lane0 */
	val = readl(ep->sysreg_base + SYSREG_PCIE_PHY_CTRL);
	val &= ~BIFURCATION_MODE_DISABLE;
	val |= LINK0_ENABLE | PCS_LANE0_ENABLE;
	writel(val, ep->sysreg_base + SYSREG_PCIE_PHY_CTRL);
}

static int exynos8895_pcie_core_and_phy_init(struct exynos8895_pcie *ep)
{
	struct dw_pcie *pci = &ep->pci;
	void __iomem *elbi = pci->elbi_base;
	u32 val;

	exynos8895_phy_check_rx_elecidle(ep, 1);

	/* Soft core reset */
	writel(0x0, elbi + PCIE_SOFT_CORE_RESET);
	udelay(20);
	writel(0x1, elbi + PCIE_SOFT_CORE_RESET);

	/* Deassert PERST# (HIGH) and let BCM4361 exit reset */
	if (ep->perst_gpio) {
		gpiod_set_value_cansleep(ep->perst_gpio, 1);
		usleep_range(18000, 22000);
	}

	/* L1 exit mode & manual linkdown reset */
	val = readl(elbi + PCIE_APP_REQ_EXIT_L1_MODE);
	val |= APP_REQ_EXIT_L1_MODE | L1_REQ_NAK_CONTROL_MASTER;
	writel(val, elbi + PCIE_APP_REQ_EXIT_L1_MODE);
	writel(PCIE_LINKDOWN_RST_MANUAL, elbi + PCIE_LINKDOWN_RST_CTRL_SEL);

	/* Disable aggressive QCH clock gating during operation */
	val = readl(elbi + PCIE_QCH_SEL);
	val &= ~0xfff;
	writel(val, elbi + PCIE_QCH_SEL);

	/* Configure Exynos 8895 PCIe PHY */
	exynos8895_phy_config(ep);

	/* Enable bus number */
	val = readl(elbi + PCIE_SW_WAKE);
	val &= ~PCIE_BUS_EN;
	writel(val, elbi + PCIE_SW_WAKE);

	writel(0x1, elbi + PCIE_L1_BUG_FIX_ENABLE);

	/* Enable link state history buffer for diagnostics */
	val = readl(elbi + PCIE_STATE_HISTORY_CHECK);
	val |= HISTORY_BUFFER_ENABLE;
	writel(val, elbi + PCIE_STATE_HISTORY_CHECK);

	ep->phy_ready = true;
	exynos8895_pcie_setup_exynos_rc(ep);

	return 0;
}

static int exynos8895_pcie_start_link(struct dw_pcie *pci)
{
	struct exynos8895_pcie *ep = to_exynos8895_pcie(pci);
	struct device *dev = pci->dev;
	void __iomem *elbi = pci->elbi_base;
	u32 val;
	int attempt, i;

	/* Re-apply Exynos RC tuning after dw_pcie_setup_rc() */
	exynos8895_pcie_setup_exynos_rc(ep);

	for (attempt = 1; attempt <= 5; attempt++) {
		if (attempt > 1) {
			dev_warn(dev, "PCIe0 link retry %d/5 (LTSSM=0x%08x)\n",
				 attempt, readl(elbi + PCIE_ELBI_RDLH_LINKUP));
			writel(0x0, elbi + PCIE_APP_LTSSM_ENABLE);
			if (ep->perst_gpio) {
				gpiod_set_value_cansleep(ep->perst_gpio, 0);
				msleep(20);
			}
			exynos8895_pcie_core_and_phy_init(ep);
			dw_pcie_setup_rc(&pci->pp);
			exynos8895_pcie_setup_exynos_rc(ep);
		}

		exynos8895_phy_check_rx_elecidle(ep, 0);

		/* Assert LTSSM enable */
		writel(0x1, elbi + PCIE_APP_LTSSM_ENABLE);

		for (i = 0; i < 2000; i++) {
			if (exynos8895_pcie_link_up(pci)) {
				val = readl(elbi + PCIE_ELBI_RDLH_LINKUP);
				dev_info(dev, "Exynos8895 PCIe0 link UP! (LTSSM=0x%08x, attempt=%d)\n",
					 val, attempt);
				/* Clear pending pulse IRQs */
				val = readl(elbi + PCIE_IRQ_PULSE);
				writel(val, elbi + PCIE_IRQ_PULSE);
				return 0;
			}
			udelay(100);
		}
	}

	dev_err(dev, "Exynos8895 PCIe0 link FAILED (LTSSM=0x%08x DSTATE=0x%08x)\n",
		readl(elbi + PCIE_ELBI_RDLH_LINKUP),
		readl(elbi + PCIE_PM_DSTATE));
	return -ETIMEDOUT;
}

static irqreturn_t exynos8895_pcie_irq_handler(int irq, void *arg)
{
	struct exynos8895_pcie *ep = arg;
	void __iomem *elbi = ep->pci.elbi_base;
	u32 pulse, level, special;

	pulse = readl(elbi + PCIE_IRQ_PULSE);
	if (pulse)
		writel(pulse, elbi + PCIE_IRQ_PULSE);

	if (pulse & IRQ_LINK_DOWN)
		dev_warn_ratelimited(ep->pci.dev, "Exynos8895 PCIe0 LINK DOWN! LTSSM=0x%08x\n",
				     readl(elbi + PCIE_ELBI_RDLH_LINKUP));

	level = readl(elbi + PCIE_IRQ_LEVEL);
	if (level)
		writel(level, elbi + PCIE_IRQ_LEVEL);

	special = readl(elbi + PCIE_IRQ_SPECIAL);
	if (special)
		writel(special, elbi + PCIE_IRQ_SPECIAL);

	return (pulse || level || special) ? IRQ_HANDLED : IRQ_NONE;
}

static int exynos8895_pcie_host_init(struct dw_pcie_rp *pp)
{
	struct dw_pcie *pci = to_dw_pcie_from_pp(pp);
	struct exynos8895_pcie *ep = to_exynos8895_pcie(pci);
	struct device *dev = pci->dev;
	void __iomem *elbi = pci->elbi_base;
	u32 val;

	if (!elbi) {
		dev_err(dev, "elbi_base not mapped by dw_pcie!\n");
		return -ENODEV;
	}

	/* 1) Power cycle WLAN_REG_ON (BCM4361) and wait 200ms */
	if (ep->perst_gpio)
		gpiod_set_value_cansleep(ep->perst_gpio, 0);

	if (ep->wlan_en_gpio) {
		dev_info(dev, "Powering on BCM4361 via WLAN_REG_ON...\n");
		gpiod_set_value_cansleep(ep->wlan_en_gpio, 0);
		msleep(20);
		gpiod_set_value_cansleep(ep->wlan_en_gpio, 1);
		msleep(200);
	}

	/* 2) Release PMU wakeup mask & PCIe0 PHY isolation */
	if (ep->pmureg) {
		regmap_update_bits(ep->pmureg, PMU_WAKEUP_MASK,
				   PMU_WAKEUP_MASK_PCIE_WIFI0, 0);
		regmap_update_bits(ep->pmureg, PMU_PCIE0_PHY_CONTROL,
				   PMU_PCIE_PHY_CONTROL_MASK, 1);
	}

	/* 3) Clear PHY power-down (Ch0) */
	writel(0xc0, ep->phy_base + (0x20 * 4));
	writel(0x7e, ep->phy_base + (0xa7 * 4));

	/* 4) Core reset, PERST# HIGH, PHY init, Exynos RC setup */
	exynos8895_pcie_core_and_phy_init(ep);

	/* 5) Request shared IRQ BEFORE enabling INTx or probing endpoint */
	if (pp->irq >= 0) {
		int irq_ret = devm_request_irq(dev, pp->irq,
					       exynos8895_pcie_irq_handler,
					       IRQF_SHARED, "exynos8895-pcie",
					       ep);
		if (irq_ret) {
			dev_err(dev, "failed to request IRQ %d: %d\n",
				pp->irq, irq_ret);
			return irq_ret;
		}
	}

	/* 6) Enable INTx interrupts (INTA-INTD) */
	val = IRQ_INTA_ASSERT | IRQ_INTB_ASSERT |
	      IRQ_INTC_ASSERT | IRQ_INTD_ASSERT;
	writel(val, elbi + PCIE_IRQ_EN_PULSE);
	writel(0x0, elbi + PCIE_IRQ_TOE_EN_PULSE2);
	writel(0x0, elbi + PCIE_IRQ_EN_LEVEL);
	writel(0x0, elbi + PCIE_IRQ_EN_SPECIAL);

	return 0;
}

static int exynos8895_pcie_msi_init_noop(struct dw_pcie_rp *pp)
{
	/* Use INTx on GIC SPI 345 just like stock S8 (use-msi = "false") */
	return 0;
}

static const struct dw_pcie_host_ops exynos8895_pcie_host_ops = {
	.init = exynos8895_pcie_host_init,
	.msi_init = exynos8895_pcie_msi_init_noop,
};

static const struct dw_pcie_ops exynos8895_dw_pcie_ops = {
	.read_dbi = exynos8895_pcie_read_dbi,
	.write_dbi = exynos8895_pcie_write_dbi,
	.link_up = exynos8895_pcie_link_up,
	.start_link = exynos8895_pcie_start_link,
};

/*
 * Exynos 8895 PCIe0 MMIO window is only 4 MB (0x11800000-0x11bfffff).
 * Resize Broadcom's 4MB/8MB BAR2 down to 3 MB (0x300000) and mark it
 * prefetchable so it lands in the 3 MB prefetchable window (0x11800000)
 * while BAR0 lands in the 1 MB non-prefetchable window (CPU 0x11b00000 ->
 * PCI 0x11c00000) without colliding with BAR2 on the PCIe bus.
 */
static void exynos8895_brcm_bar2_quirk(struct pci_dev *dev)
{
	struct resource *r = &dev->resource[2];
	resource_size_t sz = resource_size(r);

	dev_info(&dev->dev, "exynos8895: Broadcom raw BAR0=%pR BAR2=%pR\n",
		 &dev->resource[0], r);

	if (sz >= 0x400000) {
		r->end = r->start + 0x300000 - 1;
		r->flags |= IORESOURCE_PREFETCH;
		dev_info(&dev->dev,
			 "exynos8895: resized Broadcom BAR2 (%pa -> 3MB prefetchable)\n",
			 &sz);
	}
}
DECLARE_PCI_FIXUP_HEADER(PCI_VENDOR_ID_BROADCOM, PCI_ANY_ID,
			 exynos8895_brcm_bar2_quirk);

static int exynos8895_pcie_probe(struct platform_device *pdev)
{
	struct device *dev = &pdev->dev;
	struct device_node *np = dev->of_node;
	struct exynos8895_pcie *ep;
	struct dw_pcie *pci;
	struct dw_pcie_rp *pp;
	struct resource *cfg_res;
	int ret;

	ep = devm_kzalloc(dev, sizeof(*ep), GFP_KERNEL);
	if (!ep)
		return -ENOMEM;

	pci = &ep->pci;
	pp = &pci->pp;
	pci->dev = dev;
	pci->ops = &exynos8895_dw_pcie_ops;

	ep->phy_base = devm_platform_ioremap_resource_byname(pdev, "phy");
	if (IS_ERR(ep->phy_base))
		return PTR_ERR(ep->phy_base);

	ep->pcs_base = devm_platform_ioremap_resource_byname(pdev, "pcs");
	if (IS_ERR(ep->pcs_base))
		return PTR_ERR(ep->pcs_base);

	ep->sysreg_base = devm_platform_ioremap_resource_byname(pdev, "sysreg");
	if (IS_ERR(ep->sysreg_base))
		return PTR_ERR(ep->sysreg_base);

	ep->pmureg = syscon_regmap_lookup_by_phandle(np, "samsung,pmu-syscon");
	if (IS_ERR(ep->pmureg)) {
		dev_err(dev, "failed to get samsung,pmu-syscon\n");
		return PTR_ERR(ep->pmureg);
	}

	ep->num_clks = devm_clk_bulk_get_all_enabled(dev, &ep->clks);
	if (ep->num_clks < 0) {
		dev_err(dev, "failed to enable PCIe0 clocks: %d\n", ep->num_clks);
		return ep->num_clks;
	}

	ep->perst_gpio = devm_gpiod_get_optional(dev, "perst", GPIOD_OUT_LOW);
	if (IS_ERR(ep->perst_gpio))
		return PTR_ERR(ep->perst_gpio);

	ep->wlan_en_gpio = devm_gpiod_get_optional(dev, "wlan-en", GPIOD_OUT_LOW);
	if (IS_ERR(ep->wlan_en_gpio))
		return PTR_ERR(ep->wlan_en_gpio);

	pp->irq = platform_get_irq(pdev, 0);
	if (pp->irq < 0)
		return pp->irq;

	platform_set_drvdata(pdev, ep);

	/*
	 * Pre-map CFG0 ("config" at 0x11bff000) with devm_ioremap() WITHOUT
	 * reserving it in iomem_resource, so the 1 MB non-prefetchable bridge
	 * window (0x11b00000-0x11bfffff) can be allocated cleanly for BAR0
	 * (BAR0 only uses 0x11b00000-0x11b07fff; iATU OB0 matches CFG0 first).
	 */
	cfg_res = platform_get_resource_byname(pdev, IORESOURCE_MEM, "config");
	if (cfg_res) {
		pp->cfg0_base = cfg_res->start;
		pp->cfg0_size = resource_size(cfg_res);
		pp->va_cfg0_base = devm_ioremap(dev, pp->cfg0_base, pp->cfg0_size);
		if (!pp->va_cfg0_base)
			return -ENOMEM;
	}

	pp->ops = &exynos8895_pcie_host_ops;
	pp->msi_irq[0] = -ENODEV;

	ret = dw_pcie_host_init(pp);
	if (ret) {
		dev_err(dev, "dw_pcie_host_init failed: %d\n", ret);
		return ret;
	}

	dev_info(dev, "Exynos8895 PCIe0 host initialized (irq=%d, clks=%d)\n",
		 pp->irq, ep->num_clks);
	return 0;
}

static const struct of_device_id exynos8895_pcie_of_match[] = {
	{ .compatible = "samsung,exynos8895-pcie" },
	{ }
};
MODULE_DEVICE_TABLE(of, exynos8895_pcie_of_match);

static struct platform_driver exynos8895_pcie_driver = {
	.probe	= exynos8895_pcie_probe,
	.driver	= {
		.name = "exynos8895-pcie",
		.of_match_table = exynos8895_pcie_of_match,
	},
};
builtin_platform_driver(exynos8895_pcie_driver);

EOF_DRV

echo "=== 3. Patch pcie-designware-host.c (skip remap_cfg if va_cfg0_base pre-mapped) & exynos8895.dtsi (3MB pref + 1MB non-pref) ==="
python3 - <<'PYEOF'
K = "/root/build/linux-7.3.8"

def readf(p):
    with open(p, "r") as f: return f.read()
def writef(p, s):
    with open(p, "w") as f: f.write(s)

# 3a) pcie-designware-host.c
p = f"{K}/drivers/pci/controller/dwc/pcie-designware-host.c"
s = readf(p)
if "EXYNOS8895_PREMAPPED_CFG0" not in s:
    old_block = (
        "\t\tpp->va_cfg0_base = devm_pci_remap_cfg_resource(dev, res);\n"
        "\t\tif (IS_ERR(pp->va_cfg0_base))\n"
        "\t\t\treturn PTR_ERR(pp->va_cfg0_base);"
    )
    assert old_block in s, "old_block anchor not found!"
    new = (
        "\t\t/* EXYNOS8895_PREMAPPED_CFG0: allow driver to pre-map CFG0 without iomem reservation */\n"
        "\t\tif (!pp->va_cfg0_base) {\n"
        "\t\t\tpp->va_cfg0_base = devm_pci_remap_cfg_resource(dev, res);\n"
        "\t\t\tif (IS_ERR(pp->va_cfg0_base))\n"
        "\t\t\t\treturn PTR_ERR(pp->va_cfg0_base);\n"
        "\t\t}"
    )
    s = s.replace(old_block, new, 1)
    writef(p, s)
    print("[OK] pcie-designware-host.c patched")
else:
    print("[OK] pcie-designware-host.c already patched")

# 3b) exynos8895.dtsi: 3MB 64-bit prefetchable (0x11800000) + 1MB non-prefetchable (CPU 0x11b00000 -> PCI 0x11c00000)
p = f"{K}/arch/arm64/boot/dts/exynos/exynos8895.dtsi"
s = readf(p)
old_ranges = (
    "\t\t\tranges = <0x82000000 0 0x11800000 0x11800000 0 0x300000>,\n"
    "\t\t\t\t <0x82000000 0 0x11c00000 0x11b00000 0 0x0f0000>;"
)
new_ranges = (
    "\t\t\tranges = <0xc3000000 0 0x11800000 0x11800000 0 0x300000>,\n"
    "\t\t\t\t <0x82000000 0 0x11c00000 0x11b00000 0 0x100000>;"
)
if old_ranges in s:
    s = s.replace(old_ranges, new_ranges, 1)
    writef(p, s)
    print("[OK] exynos8895.dtsi ranges updated to 3MB pref + 1MB non-pref")
elif new_ranges in s:
    print("[OK] exynos8895.dtsi ranges already updated")
else:
    raise SystemExit("ERROR: ranges anchor not found in exynos8895.dtsi")
PYEOF

echo "=== 4. Fast incremental rebuild Image + DTB ==="
make -j8 ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- Image exynos/exynos8895-dreamlte.dtb
ls -lh arch/arm64/boot/Image arch/arm64/boot/dts/exynos/exynos8895-dreamlte.dtb

echo "=== 5. Repack uniLoader + boot.img + s8-debian-pass4-wifi.tar ==="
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
tar --format=ustar -cf /root/build/s8-debian-pass4-wifi.tar boot.img
mkfs.vfat -F 32 /dev/vdb >/dev/null
mount /dev/vdb /mnt/out
cp /root/build/s8-debian-pass4-wifi.tar /mnt/out/
sha256sum /root/build/boot.img /root/build/s8-debian-pass4-wifi.tar > /mnt/out/build_info_pass4.txt
cat /mnt/out/build_info_pass4.txt
sync
cd /
umount /mnt/out
umount /tmp
umount /root/build
echo "=== BAR2_FIX_COMPLETE ==="