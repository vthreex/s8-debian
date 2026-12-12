#!/bin/sh
set -e
mkdir -p /root/build /mnt/out
mount /dev/vdc /root/build
mount /dev/vdb /mnt/out
K=/root/build/linux-7.3.8

echo "=== 1. brcmfmac 4361/4347 check ==="
grep -rnE "4361|4347|441f|440a|4359|43ef" $K/drivers/net/wireless/broadcom/brcm80211/ || true

echo "=== 2. brcmfmac chip.c rambase & sr_capable ==="
grep -n -C 5 "brcmf_chip_tcm_rambase\|brcmf_chip_sr_capable\|BRCM_CC_4359\|BRCM_CC_4364" $K/drivers/net/wireless/broadcom/brcm80211/brcmfmac/chip.c || true

echo "=== 3. pci-exynos.c ==="
cat $K/drivers/pci/controller/dwc/pci-exynos.c

echo "=== 4. clk-exynos8895.c fsys1/pcie ==="
grep -rn -C 3 -iE "fsys1|pcie" $K/drivers/clk/samsung/clk-exynos8895.c | head -n 90

echo "=== 5. exynos8895.dtsi pinctrl/pmu/sysreg/fsys1 ==="
grep -n -C 5 -E "16480000|11420000|11400000|gpj1|fsys1|pmu_system_controller" $K/arch/arm64/boot/dts/exynos/exynos8895.dtsi $K/arch/arm64/boot/dts/exynos/exynos8895-pinctrl.dtsi || true

echo "=== 6. uniLoader board-dreamlte.c ==="
cat /root/build/src/uniLoader/board/samsung/board-dreamlte.c

echo "=== DONE ==="
umount /mnt/out
umount /root/build
