#!/bin/sh
mkdir -p /root/build
mount /dev/vdc /root/build
K=/root/build/linux-7.3.8

echo "=== 1. Check ufs-exynos.c & phy-exynos-ufs.c for exynos8895 / exynos7 ==="
grep -rn "exynos8895\|exynos7\|exynos850\|exynosautov9" $K/drivers/ufs/host/ufs-exynos* $K/drivers/phy/samsung/phy-exynos-ufs* | head -n 50

echo "=== 2. Check clk-exynos8895.c FSYS0 UFS clocks ==="
grep -rn -i "ufs" $K/include/dt-bindings/clock/*8895* | head -n 40

echo "=== 3. Check current .config for SCSI / UFS / EFI_PARTITION / EXT4 / F2FS / TMPFS / OVERLAY ==="
grep -E "^CONFIG_(BLOCK|SCSI|BLK_DEV_SD|SCSI_UFSHCD|SCSI_UFS_EXYNOS|PHY_SAMSUNG_UFS|EFI_PARTITION|MSDOS_PARTITION|EXT4_FS|F2FS_FS|VFAT_FS|TMPFS|DEVTMPFS|CGROUPS|NAMESPACES|MEMCG|FUSE_FS|DRM_PANFROST)=" $K/.config || true

echo "=== 4. Check exynos8895.dtsi fsys0 & ufs ==="
grep -n -C 15 "cmu_fsys0\|11120000" $K/arch/arm64/boot/dts/exynos/exynos8895.dtsi | head -n 55

umount /root/build
