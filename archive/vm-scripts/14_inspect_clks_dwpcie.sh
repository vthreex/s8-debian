#!/bin/sh
mkdir -p /root/build
mount /dev/vdc /root/build
K=/root/build/linux-7.3.8

echo "=== 1. dt-bindings clock exynos8895 FSYS1 ==="
grep -rn -iE "FSYS1|PCIE" $K/include/dt-bindings/clock/*8895*

echo "=== 2. clk-exynos8895.c fsys1_gate_clks ==="
grep -n -A 75 "fsys1_gate_clks" $K/drivers/clk/samsung/clk-exynos8895.c

echo "=== 3. pcie-designware-host.c iatu & host_init ==="
grep -n -A 70 "static int dw_pcie_iatu_setup" $K/drivers/pci/controller/dwc/pcie-designware-host.c
grep -n -A 60 "int dw_pcie_host_init(" $K/drivers/pci/controller/dwc/pcie-designware-host.c

echo "=== 4. pcie-designware.h struct dw_pcie_ops & dw_pcie_host_ops ==="
grep -n -A 35 "struct dw_pcie_host_ops {" $K/drivers/pci/controller/dwc/pcie-designware.h
grep -n -A 35 "struct dw_pcie_ops {" $K/drivers/pci/controller/dwc/pcie-designware.h

echo "=== 5. brcmfmac/pcie.c FW_DEF & PCI table & DAR ==="
grep -n -C 3 "BRCMF_FW_DEF\|BRCMF_FW_ENTRY\|BRCMF_PCIE_DEVICE" $K/drivers/net/wireless/broadcom/brcm80211/brcmfmac/pcie.c | head -n 95
grep -n -C 5 "DAR\|4375\|4377\|corerev >= 23\|BRCMF_PCIE_REG_DAR" $K/drivers/net/wireless/broadcom/brcm80211/brcmfmac/pcie.c | head -n 60

echo "=== 6. exynos8895-dreamlte.dts ==="
cat $K/arch/arm64/boot/dts/exynos/exynos8895-dreamlte.dts

umount /root/build
