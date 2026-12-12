#!/bin/sh
mkdir -p /root/build
mount /dev/vdc /root/build
K=/root/build/linux-7.3.8

echo "=== 1. phy-samsung-ufs.c lines 140-285 ==="
sed -n '140,285p' $K/drivers/phy/samsung/phy-samsung-ufs.c

echo "=== 2. ufs-exynos.c exynos7_ufs_pre_link .. exynosauto_ufs_pre_link ==="
grep -n -A 55 "static int exynos7_ufs_pre_link" $K/drivers/ufs/host/ufs-exynos.c
echo "---"
grep -n -A 65 "static int exynosauto_ufs_drv_init" $K/drivers/ufs/host/ufs-exynos.c
echo "---"
grep -n -A 65 "static int exynosauto_ufs_pre_link" $K/drivers/ufs/host/ufs-exynos.c

echo "=== 3. ufs-exynos.c exynos_ufs_pre_link tail (lines 1140-1250) ==="
sed -n '1140,1250p' $K/drivers/ufs/host/ufs-exynos.c

umount /root/build
