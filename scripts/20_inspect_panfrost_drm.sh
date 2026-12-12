#!/bin/sh
mkdir -p /root/build
mount /dev/vdc /root/build
K=/root/build/linux-7.3.8

echo "=== 1. panfrost Kconfig ==="
cat $K/drivers/gpu/drm/panfrost/Kconfig

echo "=== 2. panfrost_device_init (clocks/regulators/pm_domains/opp) ==="
grep -n -A 60 "int panfrost_device_init(" $K/drivers/gpu/drm/panfrost/panfrost_device.c
grep -n -A 45 "static int panfrost_clk_init(" $K/drivers/gpu/drm/panfrost/panfrost_device.c
grep -n -A 45 "static int panfrost_regulator_init(" $K/drivers/gpu/drm/panfrost/panfrost_device.c

echo "=== 3. DRM_SIMPLEDRM & DRM_FBDEV_EMULATION Kconfig ==="
grep -n -A 20 "config DRM_SIMPLEDRM" $K/drivers/gpu/drm/tiny/Kconfig
grep -n -A 15 "config DRM_FBDEV_EMULATION" $K/drivers/gpu/drm/Kconfig

echo "=== 4. exynos-pm-domains Makefile & Kconfig ==="
cat $K/drivers/pmdomain/samsung/Makefile

echo "=== 5. rootfs /etc/apt/sources.list & /etc/passwd ==="
cat /root/build/debian-arm64-rootfs/etc/apt/sources.list 2>/dev/null || true
grep -E "^(root|_apt):" /root/build/debian-arm64-rootfs/etc/passwd 2>/dev/null || true

umount /root/build
