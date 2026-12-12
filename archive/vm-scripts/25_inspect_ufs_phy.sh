#!/bin/sh
mkdir -p /root/build
mount /dev/vdc /root/build
K=/root/build/linux-7.3.8

echo "=== 1. drivers/phy/samsung/ UFS files ==="
ls -la $K/drivers/phy/samsung/*ufs* 2>&1 || true
grep -rn "compatible" $K/drivers/phy/samsung/*ufs* 2>&1 || true

echo "=== 2. drivers/phy/samsung/phy-exynos7-ufs.c ==="
cat $K/drivers/phy/samsung/phy-exynos7-ufs.c 2>/dev/null | head -n 120 || true

echo "=== 3. ufs-exynos.c exynos7_ufs_drvs ==="
sed -n '2150,2245p' $K/drivers/ufs/host/ufs-exynos.c

echo "=== 4. exynos8895-pinctrl.dtsi ufs pins ==="
grep -rn -C 5 "ufs" $K/arch/arm64/boot/dts/exynos/exynos8895-pinctrl.dtsi || true

umount /root/build
