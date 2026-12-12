// SPDX-License-Identifier: GPL-2.0
/*
 * Exynos 8895 G3D (Mali-G71 MP20) Power Domain & CMU_G3D bring-up driver.
 * Implements Samsung Exynos 8895 PMUCAL g3d_on[] sequence so mainline Panfrost
 * can probe and drive the Mali-G71 MP20 GPU cleanly.
 */

#include <linux/clk.h>
#include <linux/delay.h>
#include <linux/io.h>
#include <linux/mfd/syscon.h>
#include <linux/of.h>
#include <linux/platform_device.h>
#include <linux/pm_domain.h>
#include <linux/regmap.h>

/* PMU (0x16480000) G3D power domain registers */
#define PMU_EMBEDDED_G3D_CONFIGURATION	0x40e0
#define PMU_EMBEDDED_G3D_STATUS		0x40e4
#define PMU_EMBEDDED_G3D_DURATION	0x40f0
#define PMU_G3D_PWR_ON			0x0f

/* CMU_G3D (0x13800000) registers */
#define CMU_G3D_MUX_SWITCH_USER		0x0100
#define CMU_G3D_PLL_CON0		0x0120
#define CMU_G3D_PLL_CON0_PMUCAL		0x0140
#define CMU_G3D_PLL_CON2_PMUCAL		0x0148
#define CMU_G3D_MUX_BUSD		0x1000
#define CMU_G3D_GATE_AGPU		0x201c

struct exynos8895_g3d_pd {
	struct generic_pm_domain pd;
	struct device *dev;
	void __iomem *cmu_g3d;
	struct regmap *pmu;
	struct clk *switch_clk;
};

static int exynos8895_g3d_power_on(struct generic_pm_domain *genpd)
{
	return 0;
}

static int exynos8895_g3d_power_off(struct generic_pm_domain *genpd)
{
	return 0;
}

static int exynos8895_g3d_pd_probe(struct platform_device *pdev)
{
	struct device *dev = &pdev->dev;
	struct exynos8895_g3d_pd *g3d;
	u32 val, status = 0, pll_con0;
	int i, ret;

	g3d = devm_kzalloc(dev, sizeof(*g3d), GFP_KERNEL);
	if (!g3d)
		return -ENOMEM;

	g3d->dev = dev;

	g3d->cmu_g3d = devm_platform_ioremap_resource(pdev, 0);
	if (IS_ERR(g3d->cmu_g3d))
		return PTR_ERR(g3d->cmu_g3d);

	g3d->pmu = syscon_regmap_lookup_by_phandle(dev->of_node, "samsung,pmu-syscon");
	if (IS_ERR(g3d->pmu)) {
		dev_err(dev, "failed to get samsung,pmu-syscon\n");
		return PTR_ERR(g3d->pmu);
	}

	g3d->switch_clk = devm_clk_get_enabled(dev, NULL);
	if (IS_ERR(g3d->switch_clk)) {
		dev_err(dev, "failed to enable G3D switch clock: %ld\n",
			PTR_ERR(g3d->switch_clk));
		return PTR_ERR(g3d->switch_clk);
	}

	regmap_read(g3d->pmu, PMU_EMBEDDED_G3D_STATUS, &status);
	dev_info(dev, "G3D initial PMU status=0x%08x, switch_clk=%lu Hz\n",
		 status, clk_get_rate(g3d->switch_clk));

	/*
	 * Samsung Exynos 8895 PMUCAL g3d_on[] sequence:
	 * 1) Enable CMU_G3D PLL/mux controls
	 * 2) Program PMU duration register (0x40f0)
	 * 3) Assert EMBEDDED_G3D_CONFIGURATION = 0xF and wait for STATUS == 0xF
	 */
	writel(0x30000003, g3d->cmu_g3d + CMU_G3D_PLL_CON2_PMUCAL);

	val = readl(g3d->cmu_g3d + CMU_G3D_PLL_CON0_PMUCAL);
	val |= BIT(4);
	writel(val, g3d->cmu_g3d + CMU_G3D_PLL_CON0_PMUCAL);

	val = readl(g3d->cmu_g3d + CMU_G3D_MUX_SWITCH_USER);
	val |= BIT(4);
	writel(val, g3d->cmu_g3d + CMU_G3D_MUX_SWITCH_USER);

	regmap_write(g3d->pmu, PMU_EMBEDDED_G3D_DURATION, 0xfffff363);
	regmap_update_bits(g3d->pmu, PMU_EMBEDDED_G3D_CONFIGURATION,
			   PMU_G3D_PWR_ON, PMU_G3D_PWR_ON);

	for (i = 0; i < 5000; i++) {
		regmap_read(g3d->pmu, PMU_EMBEDDED_G3D_STATUS, &status);
		if ((status & PMU_G3D_PWR_ON) == PMU_G3D_PWR_ON)
			break;
		udelay(10);
	}

	if ((status & PMU_G3D_PWR_ON) != PMU_G3D_PWR_ON) {
		dev_err(dev, "G3D power domain timed out (status=0x%08x)\n", status);
		return -ETIMEDOUT;
	}

	/* Ensure Mali-G71 bus clock has a live source (fallback to G3D_SWITCH if PLL_G3D unlocked) */
	pll_con0 = readl(g3d->cmu_g3d + CMU_G3D_PLL_CON0);
	if (!(pll_con0 & BIT(29))) {
		val = readl(g3d->cmu_g3d + CMU_G3D_MUX_BUSD);
		val |= BIT(0); /* select MUX_CLKCMU_G3D_SWITCH_USER */
		writel(val, g3d->cmu_g3d + CMU_G3D_MUX_BUSD);
	}

	/* Ensure AGPU clock gate is open */
	val = readl(g3d->cmu_g3d + CMU_G3D_GATE_AGPU);
	val |= BIT(21);
	writel(val, g3d->cmu_g3d + CMU_G3D_GATE_AGPU);

	dev_info(dev, "Exynos8895 G3D power domain ON! (status=0x%08x pll=0x%08x busd=0x%08x agpu=0x%08x)\n",
		 status, pll_con0,
		 readl(g3d->cmu_g3d + CMU_G3D_MUX_BUSD),
		 readl(g3d->cmu_g3d + CMU_G3D_GATE_AGPU));

	g3d->pd.name = "pd-g3d";
	g3d->pd.power_on = exynos8895_g3d_power_on;
	g3d->pd.power_off = exynos8895_g3d_power_off;
	g3d->pd.flags = GENPD_FLAG_ALWAYS_ON;

	ret = pm_genpd_init(&g3d->pd, NULL, false);
	if (ret)
		return ret;

	return of_genpd_add_provider_simple(dev->of_node, &g3d->pd);
}

static const struct of_device_id exynos8895_g3d_pd_of_match[] = {
	{ .compatible = "samsung,exynos8895-g3d-pd" },
	{ }
};

static struct platform_driver exynos8895_g3d_pd_driver = {
	.probe = exynos8895_g3d_pd_probe,
	.driver = {
		.name = "exynos8895-g3d-pd",
		.of_match_table = exynos8895_g3d_pd_of_match,
	},
};
builtin_platform_driver(exynos8895_g3d_pd_driver);
