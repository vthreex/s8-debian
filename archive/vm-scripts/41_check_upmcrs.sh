#!/bin/sh
mkdir -p /root/build
mount /dev/vdc /root/build
K=/root/build/linux-7.3.8

echo "=== 1. ufshcd.c upmcrs & pwr ctrl cmd ==="
grep -n -C 25 "pwr ctrl cmd" $K/drivers/ufs/core/ufshcd.c

echo "=== 2. ufs-exynos.c exynos_ufs_config_sync_pattern_mask & exynos_ufs_pre_pwr_mode ==="
grep -n -C 15 "exynos_ufs_config_sync_pattern_mask" $K/drivers/ufs/host/ufs-exynos.c

umount /root/build
