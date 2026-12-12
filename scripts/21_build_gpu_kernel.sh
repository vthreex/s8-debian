#!/bin/bash
set -euo pipefail

mkdir -p /root/build /root/build/tmp
mountpoint -q /root/build || mount /dev/vdc /root/build
chmod 1777 /root/build/tmp
mountpoint -q /tmp || mount --bind /root/build/tmp /tmp
export TMPDIR=/tmp

K=/root/build/linux-7.3.8
cd "$K"

echo "=== 1. Install exynos8895-g3d-pd.c ==="
cat <<'EOF_G3D' > "$K/drivers/pmdomain/samsung/exynos8895-g3d-pd.c"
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

EOF_G3D

echo "=== 2. Patch pmdomain Makefile + exynos8895.dtsi + exynos8895-dreamlte.dts ==="
python3 - <<'PYEOF'
K = "/root/build/linux-7.3.8"
def readf(p):
    with open(p, "r") as f: return f.read()
def writef(p, s):
    with open(p, "w") as f: f.write(s)

# 2a) drivers/pmdomain/samsung/Makefile
p = f"{K}/drivers/pmdomain/samsung/Makefile"
s = readf(p)
if "exynos8895-g3d-pd.o" not in s:
    s += "obj-$(CONFIG_EXYNOS_PM_DOMAINS)\t\t+= exynos8895-g3d-pd.o\n"
    writef(p, s)
print("[OK] pmdomain/samsung/Makefile patched")

# 2b) exynos8895.dtsi: add pd_g3d + gpu@13900000 inside soc@0
p = f"{K}/arch/arm64/boot/dts/exynos/exynos8895.dtsi"
s = readf(p)
if "gpu: gpu@13900000" not in s:
    anchor = "\t\tpcie0: pcie@116a0000 {"
    assert anchor in s, "pcie0 anchor not found!"
    gpu_nodes = """\t\tpd_g3d: power-domain@13800000 {
\t\t\tcompatible = "samsung,exynos8895-g3d-pd";
\t\t\treg = <0x13800000 0x8000>;
\t\t\tsamsung,pmu-syscon = <&pmu_system_controller>;
\t\t\tclocks = <&cmu_top CLK_DOUT_CMU_G3D_SWITCH>;
\t\t\t#power-domain-cells = <0>;
\t\t};

\t\tgpu: gpu@13900000 {
\t\t\tcompatible = "arm,mali-bifrost";
\t\t\treg = <0x13900000 0x5000>;
\t\t\tinterrupts = <GIC_SPI 60 IRQ_TYPE_LEVEL_HIGH>,
\t\t\t\t     <GIC_SPI 61 IRQ_TYPE_LEVEL_HIGH>,
\t\t\t\t     <GIC_SPI 59 IRQ_TYPE_LEVEL_HIGH>;
\t\t\tinterrupt-names = "job", "mmu", "gpu";
\t\t\tclocks = <&cmu_top CLK_DOUT_CMU_G3D_SWITCH>;
\t\t\tpower-domains = <&pd_g3d>;
\t\t\tstatus = "disabled";
\t\t};

"""
    s = s.replace(anchor, gpu_nodes + anchor, 1)
    writef(p, s)
print("[OK] exynos8895.dtsi patched with pd_g3d + gpu@13900000")

# 2c) exynos8895-dreamlte.dts: enable &gpu
p = f"{K}/arch/arm64/boot/dts/exynos/exynos8895-dreamlte.dts"
s = readf(p)
if "&gpu {" not in s:
    s += """
&gpu {
	mali-supply = <&reg_placeholder>;
	status = "okay";
};
"""
    writef(p, s)
print("[OK] exynos8895-dreamlte.dts patched with &gpu")
PYEOF

echo "=== 3. Update .config for Panfrost (Mali-G71) + simpledrm + fbdev emulation ==="
cp .config .config.bak.pregpu
./scripts/config \
  --enable PM \
  --enable PM_GENERIC_DOMAINS \
  --enable PM_GENERIC_DOMAINS_OF \
  --enable EXYNOS_PM_DOMAINS \
  --enable IOMMU_SUPPORT \
  --enable IOMMU_IO_PGTABLE \
  --enable IOMMU_IO_PGTABLE_LPAE \
  --enable PM_DEVFREQ \
  --enable DEVFREQ_GOV_SIMPLE_ONDEMAND \
  --enable DRM \
  --enable DRM_KMS_HELPER \
  --enable DRM_FBDEV_EMULATION \
  --enable DRM_CLIENT_SETUP \
  --enable DRM_CLIENT_DEFAULT_FBDEV \
  --enable DRM_SIMPLEDRM \
  --enable DRM_PANFROST \
  --enable FB_DEFERRED_IO \
  --enable SYNC_FILE \
  --enable DMA_SHARED_BUFFER \
  --disable FB_SIMPLE

make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- olddefconfig

echo "=== Key resolved GPU/DRM configs ==="
grep -E "^CONFIG_(DRM|DRM_SIMPLEDRM|DRM_PANFROST|DRM_FBDEV_EMULATION|DRM_CLIENT_DEFAULT_FBDEV|FB_SIMPLE|EXYNOS_PM_DOMAINS|IOMMU_IO_PGTABLE_LPAE)=" .config

echo "=== 4. Build Image + DTB ==="
make -j8 ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- Image exynos/exynos8895-dreamlte.dtb
ls -lh arch/arm64/boot/Image arch/arm64/boot/dts/exynos/exynos8895-dreamlte.dtb

cd /
umount /tmp
umount /root/build
echo "=== GPU_KERNEL_BUILD_COMPLETE ==="