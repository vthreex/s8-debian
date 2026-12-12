#!/bin/sh
mkdir -p /root/build
mount /dev/vdc /root/build
K=/root/build/linux-7.3.8

echo "=== 1. phy-samsung-ufs.h ==="
cat $K/drivers/phy/samsung/phy-samsung-ufs.h

echo "=== 2. phy-samsung-ufs.c (lines 1-140 & 280-385) ==="
sed -n '1,140p' $K/drivers/phy/samsung/phy-samsung-ufs.c
echo "---"
sed -n '280,385p' $K/drivers/phy/samsung/phy-samsung-ufs.c

echo "=== 3. ufs-exynos.c parse_dt & init ==="
grep -n -A 65 "static int exynos_ufs_parse_dt(" $K/drivers/ufs/host/ufs-exynos.c || true
grep -n -A 45 "static int exynos_ufs_init(" $K/drivers/ufs/host/ufs-exynos.c || true

umount /root/build
