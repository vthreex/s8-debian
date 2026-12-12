#!/bin/sh
mkdir -p /root/build
mount /dev/vdc /root/build
K=/root/build/linux-7.3.8

echo "=== 1. ufs-exynos.c lines 520-760 (clk/phy/pre_link/hce) ==="
sed -n '520,760p' $K/drivers/ufs/host/ufs-exynos.c

echo "=== 2. ufs-exynos.c lines 900-1150 (exynos7_ufs_pre_link / exynosauto) ==="
sed -n '900,1150p' $K/drivers/ufs/host/ufs-exynos.c

echo "=== 3. ufs-exynos.c lines 1605-1740 (hce_enable_notify & setup_clocks) ==="
sed -n '1605,1740p' $K/drivers/ufs/host/ufs-exynos.c

umount /root/build
