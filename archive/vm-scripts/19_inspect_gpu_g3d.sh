#!/bin/sh
mkdir -p /root/build
mount /dev/vdc /root/build
K=/root/build/linux-7.3.8

echo "=== 1. Linux 7.3.8 clk-exynos8895.c G3D clocks ==="
grep -rn -i "g3d" $K/drivers/clk/samsung/clk-exynos8895.c $K/include/dt-bindings/clock/*8895* | head -n 60

echo "=== 2. Linux 7.3.8 exynos8895.dtsi G3D / pd / pmu ==="
grep -rn -iE "g3d|mali|power-domain|pmu" $K/arch/arm64/boot/dts/exynos/exynos8895.dtsi | head -n 40

echo "=== 3. Linux 7.3.8 panfrost compatibles & exynos quirks ==="
grep -rn "arm,mali-bifrost\|samsung," $K/drivers/gpu/drm/panfrost/ | head -n 30

echo "=== 4. Linux 7.3.8 exynos-pm-domains & exynos8895 PMU ==="
grep -rn "exynos8895\|exynos5433\|power-domain" $K/drivers/pmdomain/samsung/ $K/drivers/soc/samsung/exynos-pmu* | head -n 40

echo "=== 5. Check rootfs apt/dpkg status ==="
ls -la /root/build/debian-arm64-rootfs/usr/bin/apt* /root/build/debian-arm64-rootfs/etc/apt/ 2>&1 || true

umount /root/build
