#!/bin/sh
mkdir -p /root/build
mount /dev/vdc /root/build
K=/root/build/linux-7.3.8

echo "=== 1. clk-exynos8895.c fsys0 UFS clocks ==="
grep -n -C 5 "UFS_EMBD\|FSYS0_UFS\|FSYS0_BUS" $K/drivers/clk/samsung/clk-exynos8895.c | head -n 70

echo "=== 2. ufs-exynos.h register offsets ==="
head -n 110 $K/drivers/ufs/host/ufs-exynos.h

echo "=== 3. exynos8895-dreamlte.dts chosen & framebuffer ==="
head -n 80 $K/arch/arm64/boot/dts/exynos/exynos8895-dreamlte.dts

echo "=== 4. check simpledrm / fbcon / panfrost in .config ==="
grep -E "^CONFIG_(DRM_SIMPLEDRM|FB_SIMPLE|DRM_PANFROST|DRM_FBDEV_EMULATION|FRAMEBUFFER_CONSOLE)=" $K/.config

umount /root/build
