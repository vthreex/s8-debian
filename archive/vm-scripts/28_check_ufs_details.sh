#!/bin/sh
mkdir -p /root/build
mount /dev/vdc /root/build
K=/root/build/linux-7.3.8

echo "=== 1. ufs-exynos.c exynos7 & exynosauto structs/funcs ==="
grep -n -C 5 "exynos_ufs_drvs\|exynosauto_ufs_drvs\|UFS_SHAREABILITY\|SHARABLE\|core_clk\|sclk_unipro\|vcc" $K/drivers/ufs/host/ufs-exynos.c | head -n 90

echo "=== 2. ufs-exynos.c lines 1730-1890 ==="
sed -n '1730,1890p' $K/drivers/ufs/host/ufs-exynos.c

echo "=== 3. exynos8895-dreamlte.dts regulators/tail ==="
tail -n 90 $K/arch/arm64/boot/dts/exynos/exynos8895-dreamlte.dts

echo "=== 4. check Kconfig SCSI_UFS_EXYNOS deps ==="
grep -n -A 15 "config SCSI_UFS_EXYNOS" $K/drivers/ufs/host/Kconfig
grep -n -A 15 "config PHY_SAMSUNG_UFS" $K/drivers/phy/samsung/Kconfig

echo "=== 5. check existing /init ==="
cat /root/build/debian-arm64-rootfs/init

umount /root/build
