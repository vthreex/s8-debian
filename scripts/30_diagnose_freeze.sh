#!/bin/sh
mkdir -p /root/build
mount /dev/vdc /root/build
K=/root/build/linux-7.3.8

echo "=== 1. EXYNOS_UFS_OPT_UFSPR_SECURE & exynos_ufs_config_smu ==="
grep -n -C 15 "UFSPR_SECURE\|config_smu\|reg_ufsp" $K/drivers/ufs/host/ufs-exynos.c

echo "=== 2. Check exynos_ufs_probe & hce_enable ==="
grep -n -C 20 "static int exynos_ufs_probe" $K/drivers/ufs/host/ufs-exynos.c

echo "=== 3. Check exynos8895.dtsi gpu & ufs nodes ==="
grep -n -C 15 "pd_g3d\|gpu@13900000\|ufs@11120000" $K/arch/arm64/boot/dts/exynos/exynos8895.dtsi

umount /root/build
