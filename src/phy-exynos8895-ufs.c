// SPDX-License-Identifier: GPL-2.0-only
/*
 * UFS PHY driver data for Samsung Exynos 8895 SoC (Galaxy S8 / dreamlte)
 * Calibration tables derived from Samsung Exynos 8895 device tree.
 */

#include <linux/delay.h>
#include <linux/iopoll.h>

#include "phy-samsung-ufs.h"

#define EXYNOS8895_EMBEDDED_COMBO_PHY_CTRL		0x724
#define EXYNOS8895_EMBEDDED_COMBO_PHY_CTRL_MASK		0x1
#define EXYNOS8895_EMBEDDED_COMBO_PHY_CTRL_EN		BIT(0)

#define EXYNOS8895_TRSV_CH_OFFSET			0x50
#define EXYNOS8895_CDR_LOCK_STATUS_OFF			0x1fc
#define EXYNOS8895_CDR_LOCK_BIT				BIT(0)

#define PHY_TRSV_REG_CFG_8895(o, v, d) \
	PHY_TRSV_REG_CFG_OFFSET(o, v, d, EXYNOS8895_TRSV_CH_OFFSET)

/* Calibration for PHY initialization */
static const struct samsung_ufs_phy_cfg exynos8895_pre_init_cfg[] = {
	PHY_COMN_REG_CFG(0x023, 0x80, PWR_MODE_ANY),
	PHY_COMN_REG_CFG(0x01d, 0x10, PWR_MODE_ANY),

	PHY_TRSV_REG_CFG_8895(0x044, 0xb5, PWR_MODE_ANY),
	PHY_TRSV_REG_CFG_8895(0x04d, 0x43, PWR_MODE_ANY),
	PHY_TRSV_REG_CFG_8895(0x05b, 0x20, PWR_MODE_ANY),
	PHY_TRSV_REG_CFG_8895(0x05e, 0xc0, PWR_MODE_ANY),
	PHY_TRSV_REG_CFG_8895(0x038, 0x12, PWR_MODE_ANY),
	PHY_TRSV_REG_CFG_8895(0x059, 0x58, PWR_MODE_ANY),

	PHY_COMN_REG_CFG(0x023, 0xc0, PWR_MODE_ANY),
	PHY_COMN_REG_CFG(0x023, 0x00, PWR_MODE_ANY),

	END_UFS_PHY_CFG,
};

/* Calibration for HS mode (G3 Rate A/B tuning) */
static const struct samsung_ufs_phy_cfg exynos8895_pre_pwr_hs_cfg[] = {
	PHY_TRSV_REG_CFG_8895(0x032, 0xbc, PWR_MODE_HS_ANY),
	PHY_TRSV_REG_CFG_8895(0x03c, 0x7f, PWR_MODE_HS_ANY),
	PHY_TRSV_REG_CFG_8895(0x048, 0xc0, PWR_MODE_HS_ANY),

	PHY_TRSV_REG_CFG_8895(0x04a, 0x00, PWR_MODE_HS_G3_ANY),
	PHY_TRSV_REG_CFG_8895(0x04b, 0x00, PWR_MODE_HS_ANY),
	PHY_TRSV_REG_CFG_8895(0x04d, 0x63, PWR_MODE_HS_G3_ANY),

	PHY_TRSV_REG_CFG_8895(0x042, 0x5d, PWR_MODE_HS_ANY),
	PHY_TRSV_REG_CFG_8895(0x043, 0x90, PWR_MODE_HS_ANY),

	END_UFS_PHY_CFG,
};

static const struct samsung_ufs_phy_cfg *exynos8895_ufs_phy_cfgs[CFG_TAG_MAX] = {
	[CFG_PRE_INIT]		= exynos8895_pre_init_cfg,
	[CFG_PRE_PWR_HS]	= exynos8895_pre_pwr_hs_cfg,
};

static int exynos8895_ufs_phy_wait_cal(struct phy *phy, u8 lane)
{
	if (lane == 0)
		usleep_range(200, 250);
	return 0;
}

static int exynos8895_ufs_phy_wait_cdr_lock(struct phy *phy, u8 lane)
{
	struct samsung_ufs_phy *ufs_phy = get_samsung_ufs_phy(phy);
	u32 off = EXYNOS8895_CDR_LOCK_STATUS_OFF +
		  (lane * (EXYNOS8895_TRSV_CH_OFFSET << 2));
	u32 val;
	int err;

	err = readl_poll_timeout(ufs_phy->reg_pma + off, val,
				 (val & EXYNOS8895_CDR_LOCK_BIT), 10, 100000);
	if (err)
		dev_err(ufs_phy->dev,
			"failed to get phy cdr lock on lane %u (off=0x%x val=0x%x)\n",
			lane, off, val);
	return err;
}

static const char * const exynos8895_ufs_phy_clks[] = {
	"ref_clk",
};

const struct samsung_ufs_phy_drvdata exynos8895_ufs_phy = {
	.cfgs = exynos8895_ufs_phy_cfgs,
	.isol = {
		.offset = EXYNOS8895_EMBEDDED_COMBO_PHY_CTRL,
		.mask = EXYNOS8895_EMBEDDED_COMBO_PHY_CTRL_MASK,
		.en = EXYNOS8895_EMBEDDED_COMBO_PHY_CTRL_EN,
	},
	.clk_list = exynos8895_ufs_phy_clks,
	.num_clks = ARRAY_SIZE(exynos8895_ufs_phy_clks),
	.cdr_lock_status_offset = EXYNOS8895_CDR_LOCK_STATUS_OFF >> 2,
	.wait_for_cal = exynos8895_ufs_phy_wait_cal,
	.wait_for_cdr = exynos8895_ufs_phy_wait_cdr_lock,
};
