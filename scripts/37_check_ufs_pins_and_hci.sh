#!/bin/sh
mkdir -p /root/build
mount /dev/vdc /root/build
K=/root/build/linux-7.3.8

echo "=== 1. exynos8895-pinctrl.dtsi ufs pins ==="
grep -n -C 8 "ufs_" $K/arch/arm64/boot/dts/exynos/exynos8895-pinctrl.dtsi

echo "=== 2. ufs-exynos.c lines 1-95 (HCI_* offsets) ==="
sed -n '1,95p' $K/drivers/ufs/host/ufs-exynos.c

echo "=== 3. ufs-exynos.c exynos_ufs_ctrl_clkstop & setup_clocks ==="
grep -n -C 15 "exynos_ufs_ctrl_clkstop\|exynos_ufs_gate_clks\|exynos_ufs_ungate_clks" $K/drivers/ufs/host/ufs-exynos.c

echo "=== 4. check clk-exynos8895.c fsys0 gate & parent ==="
grep -n -C 12 "CLK_GOUT_FSYS0_UFS_EMBD" $K/drivers/clk/samsung/clk-exynos8895.c

umount /root/build
