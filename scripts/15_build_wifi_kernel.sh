#!/bin/bash
set -e
mkdir -p /root/build /root/build/tmp
mount /dev/vdc /root/build
mount --bind /root/build/tmp /tmp

K=/root/build/linux-7.3.8
cd "$K"

echo "=== 1. Install pci-exynos8895.c ==="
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
 * Resize Broadcom's 4 MB BAR2 down to 3 MB (0x300000) so BAR2 fits at
 * 0x11800000-0x11afffff and BAR0 fits in the second iATU window at
 * CPU 0x11b00000 -> PCI 0x11c00000 without colliding with BAR2.
 */
static void exynos8895_brcm_bar2_quirk(struct pci_dev *dev)
{
	struct resource *r = &dev->resource[2];

	if (resource_size(r) == 0x400000) {
		r->end = r->start + 0x300000 - 1;
		dev_info(&dev->dev, "exynos8895: resized Broadcom BAR2 4MB -> 3MB\n");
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

echo "=== 2. Patch Makefile, brcmfmac, and DTS via Python ==="
python3 - <<'PYEOF'
import os, re

K = "/root/build/linux-7.3.8"

def readf(p):
    with open(p, "r") as f:
        return f.read()

def writef(p, s):
    with open(p, "w") as f:
        f.write(s)

# 2a) drivers/pci/controller/dwc/Makefile
p = f"{K}/drivers/pci/controller/dwc/Makefile"
s = readf(p)
if "pci-exynos8895.o" not in s:
    s = s.replace("obj-$(CONFIG_PCI_EXYNOS) += pci-exynos.o",
                  "obj-$(CONFIG_PCI_EXYNOS) += pci-exynos.o pci-exynos8895.o")
    writef(p, s)
print("[OK] Makefile patched")

# 2b) drivers/net/wireless/broadcom/brcm80211/include/brcm_hw_ids.h
p = f"{K}/drivers/net/wireless/broadcom/brcm80211/include/brcm_hw_ids.h"
s = readf(p)
if "BRCM_CC_4361_CHIP_ID" not in s:
    s = s.replace("#define BRCM_CC_4359_CHIP_ID\t\t0x4359",
                  "#define BRCM_CC_4359_CHIP_ID\t\t0x4359\n"
                  "#define BRCM_CC_4347_CHIP_ID\t\t0x4347\n"
                  "#define BRCM_CC_4361_CHIP_ID\t\t0x4361")
    s = s.replace("#define BRCM_PCIE_4359_DEVICE_ID\t0x43ef",
                  "#define BRCM_PCIE_4359_DEVICE_ID\t0x43ef\n"
                  "#define BRCM_PCIE_4347_DEVICE_ID\t0x440a\n"
                  "#define BRCM_PCIE_4347_2G_DEVICE_ID\t0x440b\n"
                  "#define BRCM_PCIE_4347_5G_DEVICE_ID\t0x440c\n"
                  "#define BRCM_PCIE_4361_DEVICE_ID\t0x441f\n"
                  "#define BRCM_PCIE_4361_2G_DEVICE_ID\t0x4420\n"
                  "#define BRCM_PCIE_4361_5G_DEVICE_ID\t0x4421")
    writef(p, s)
print("[OK] brcm_hw_ids.h patched")

# 2c) drivers/net/wireless/broadcom/brcm80211/brcmfmac/chip.c
p = f"{K}/drivers/net/wireless/broadcom/brcm80211/brcmfmac/chip.c"
s = readf(p)
if "BRCM_CC_4361_CHIP_ID" not in s:
    # tcm_rambase: 0x170000 alongside 43751/43752/4377
    assert "case BRCM_CC_43751_CHIP_ID:" in s
    s = s.replace("case BRCM_CC_43751_CHIP_ID:",
                  "case BRCM_CC_4347_CHIP_ID:\n\tcase BRCM_CC_4361_CHIP_ID:\n\tcase BRCM_CC_43751_CHIP_ID:", 2)
    writef(p, s)
print("[OK] brcmfmac/chip.c patched")

# 2d) drivers/net/wireless/broadcom/brcm80211/brcmfmac/pcie.c
p = f"{K}/drivers/net/wireless/broadcom/brcm80211/brcmfmac/pcie.c"
s = readf(p)
if "BRCM_CC_4361_CHIP_ID" not in s:
    s = s.replace('BRCMF_FW_DEF(4359C, "brcmfmac4359c-pcie");',
                  'BRCMF_FW_DEF(4359C, "brcmfmac4359c-pcie");\n'
                  'BRCMF_FW_CLM_DEF(4361B0, "brcmfmac4361b0-pcie");\n'
                  'BRCMF_FW_CLM_DEF(4361B2, "brcmfmac4361b2-pcie");')
    s = s.replace('\tBRCMF_FW_ENTRY(BRCM_CC_4359_CHIP_ID, 0xFFFFFE00, 4359C),',
                  '\tBRCMF_FW_ENTRY(BRCM_CC_4359_CHIP_ID, 0xFFFFFE00, 4359C),\n'
                  '\tBRCMF_FW_ENTRY(BRCM_CC_4347_CHIP_ID, 0x0000001F, 4361B0),\n'
                  '\tBRCMF_FW_ENTRY(BRCM_CC_4347_CHIP_ID, 0xFFFFFFE0, 4361B2),\n'
                  '\tBRCMF_FW_ENTRY(BRCM_CC_4361_CHIP_ID, 0x0000001F, 4361B0),\n'
                  '\tBRCMF_FW_ENTRY(BRCM_CC_4361_CHIP_ID, 0xFFFFFFE0, 4361B2),')
    s = s.replace('\tBRCMF_PCIE_DEVICE(BRCM_PCIE_4359_DEVICE_ID, WCC),',
                  '\tBRCMF_PCIE_DEVICE(BRCM_PCIE_4359_DEVICE_ID, WCC),\n'
                  '\tBRCMF_PCIE_DEVICE(BRCM_PCIE_4347_DEVICE_ID, WCC),\n'
                  '\tBRCMF_PCIE_DEVICE(BRCM_PCIE_4347_2G_DEVICE_ID, WCC),\n'
                  '\tBRCMF_PCIE_DEVICE(BRCM_PCIE_4347_5G_DEVICE_ID, WCC),\n'
                  '\tBRCMF_PCIE_DEVICE(BRCM_PCIE_4361_DEVICE_ID, WCC),\n'
                  '\tBRCMF_PCIE_DEVICE(BRCM_PCIE_4361_2G_DEVICE_ID, WCC),\n'
                  '\tBRCMF_PCIE_DEVICE(BRCM_PCIE_4361_5G_DEVICE_ID, WCC),')
    writef(p, s)
print("[OK] brcmfmac/pcie.c patched")

# 2e) arch/arm64/boot/dts/exynos/exynos8895.dtsi: add pcie0 node inside soc@0
p = f"{K}/arch/arm64/boot/dts/exynos/exynos8895.dtsi"
s = readf(p)
if "pcie0: pcie@116a0000" not in s:
    anchor = "\t\tsyscon_fsys1: syscon@11420000 {"
    assert anchor in s, "syscon_fsys1 anchor not found"
    pcie0_node = """\t\tpcie0: pcie@116a0000 {
\t\t\tcompatible = "samsung,exynos8895-pcie";
\t\t\treg = <0x116a0000 0x1000>,
\t\t\t      <0x116d0000 0x1000>,
\t\t\t      <0x11421044 0x30>,
\t\t\t      <0x11700000 0x1000>,
\t\t\t      <0x116c0000 0x200>,
\t\t\t      <0x11bff000 0x1000>;
\t\t\treg-names = "elbi", "phy", "sysreg", "dbi", "pcs", "config";
\t\t\t#address-cells = <3>;
\t\t\t#size-cells = <2>;
\t\t\tdevice_type = "pci";
\t\t\tbus-range = <0x00 0xff>;
\t\t\tranges = <0x82000000 0 0x11800000 0x11800000 0 0x300000>,
\t\t\t\t <0x82000000 0 0x11c00000 0x11b00000 0 0x0f0000>;
\t\t\tinterrupts = <GIC_SPI 345 IRQ_TYPE_LEVEL_HIGH>;
\t\t\t#interrupt-cells = <1>;
\t\t\tinterrupt-map-mask = <0 0 0 0>;
\t\t\tinterrupt-map = <0 0 0 0 &gic GIC_SPI 345 IRQ_TYPE_LEVEL_HIGH>;
\t\t\tnum-lanes = <1>;
\t\t\tsamsung,pmu-syscon = <&pmu_system_controller>;
\t\t\tclocks = <&cmu_fsys1 CLK_GOUT_FSYS1_PCIE_DBI_ACLK_0>,
\t\t\t\t <&cmu_fsys1 CLK_GOUT_FSYS1_PCIE_MSTR_ACLK_0>,
\t\t\t\t <&cmu_fsys1 CLK_GOUT_FSYS1_PCIE_SLV_ACLK_0>,
\t\t\t\t <&cmu_fsys1 CLK_GOUT_FSYS1_PCIE_PCIE_SUB_CTRL_INST_0_I_DRIVER_APB_CLK>,
\t\t\t\t <&cmu_fsys1 CLK_GOUT_FSYS1_PCIE_PHY_REF_CLK_IN>,
\t\t\t\t <&cmu_fsys1 CLK_GOUT_FSYS1_PCIE_IEEE1500_WRAPPER_FOR_PCIE_PHY_LC_X2_INST_0_I_SCL_APB_PCLK>,
\t\t\t\t <&cmu_fsys1 CLK_GOUT_FSYS1_PCIE_PIPE2_DIGITAL_X2_WRAP_INST_0_I_APB_PCLK_SCL>,
\t\t\t\t <&cmu_fsys1 CLK_GOUT_FSYS1_TOE_WIFI0_I_CLK>;
\t\t\tstatus = "disabled";
\t\t};

"""
    s = s.replace(anchor, pcie0_node + anchor, 1)
    writef(p, s)
print("[OK] exynos8895.dtsi patched")

# 2f) arch/arm64/boot/dts/exynos/exynos8895-dreamlte.dts: enable pcie0 + pinctrl
p = f"{K}/arch/arm64/boot/dts/exynos/exynos8895-dreamlte.dts"
s = readf(p)
if "&pcie0" not in s:
    s += """
&pinctrl_fsys1 {
	pcie0_clkreq: pcie0-clkreq-pins {
		samsung,pins = "gpj1-0";
		samsung,pin-function = <2>;
		samsung,pin-pud = <EXYNOS_PIN_PULL_UP>;
		samsung,pin-drv = <EXYNOS7_PIN_DRV_LV4>;
	};

	pcie0_perst: pcie0-perst-pins {
		samsung,pins = "gpj1-2";
		samsung,pin-function = <EXYNOS_PIN_FUNC_OUTPUT>;
		samsung,pin-pud = <EXYNOS_PIN_PULL_NONE>;
		samsung,pin-drv = <EXYNOS7_PIN_DRV_LV4>;
	};
};

&pcie0 {
	pinctrl-names = "default";
	pinctrl-0 = <&pcie0_clkreq &pcie0_perst &cfg_wlanen>;
	perst-gpios = <&gpj1 2 GPIO_ACTIVE_HIGH>;
	wlan-en-gpios = <&gpj1 3 GPIO_ACTIVE_HIGH>;
	status = "okay";
};
"""
    writef(p, s)
print("[OK] exynos8895-dreamlte.dts patched")
PYEOF

echo "=== 3. Update kernel .config for PCIe + BCM4361 Wi-Fi ==="
cp .config .config.bak.prewifi
./scripts/config \
  --enable PCI \
  --enable PCI_DOMAINS \
  --enable PCI_DOMAINS_GENERIC \
  --enable PCI_QUIRKS \
  --enable PCIEPORTBUS \
  --enable PCIE_DW \
  --enable PCIE_DW_HOST \
  --enable PCI_EXYNOS \
  --disable PCI_MSI \
  --enable PHY_EXYNOS_PCIE \
  --enable NET \
  --enable INET \
  --enable IPV6 \
  --enable PACKET \
  --enable UNIX \
  --enable NETDEVICES \
  --enable WIRELESS \
  --enable CFG80211 \
  --enable CFG80211_WEXT \
  --enable CFG80211_DEFAULT_PS \
  --enable WLAN \
  --enable WLAN_VENDOR_BROADCOM \
  --enable BRCMUTIL \
  --enable BRCMFMAC \
  --enable BRCMFMAC_PCIE \
  --enable BRCMDBG \
  --enable RFKILL \
  --enable FW_LOADER \
  --enable CRYPTO \
  --enable CRYPTO_AES \
  --enable CRYPTO_CCM \
  --enable CRYPTO_GCM \
  --enable CRYPTO_CMAC \
  --enable CRYPTO_SHA256 \
  --enable CRYPTO_ARC4 \
  --enable CRYPTO_MICHAEL_MIC \
  --enable CRYPTO_ECB \
  --enable CRYPTO_CBC \
  --enable CRYPTO_HMAC \
  --enable CRYPTO_USER_API \
  --enable CRYPTO_USER_API_HASH \
  --enable CRYPTO_USER_API_SKCIPHER \
  --enable NET_CORE \
  --enable IP_MULTICAST \
  --enable SYN_COOKIES

make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- olddefconfig

echo "=== Key resolved configs ==="
grep -E "^CONFIG_(PCI|PCI_EXYNOS|PCI_MSI|PCIE_DW|CFG80211|BRCMFMAC|BRCMFMAC_PCIE|WLAN_VENDOR_BROADCOM|RFKILL|FW_LOADER)=" .config

echo "=== 4. Incremental build Image + DTB ==="
make -j8 ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- Image exynos/exynos8895-dreamlte.dtb

ls -lh arch/arm64/boot/Image arch/arm64/boot/dts/exynos/exynos8895-dreamlte.dtb

umount /tmp
umount /root/build
echo "=== KERNEL WIFI BUILD SUCCESS ==="