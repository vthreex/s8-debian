# Debian 12 (`bookworm`, `arm64`) on Samsung Galaxy S8 (`dreamlte` / Exynos 8895)

Native **Debian GNU/Linux 12 (`arm64`)** running on **mainline Linux `7.3.8`** for the bootloader-unlocked **Samsung Galaxy S8 (`SM-G950F`, Exynos 8895, `dreamlte`)**, packaged as Odin-flashable `AP` `.tar` images (`boot.img` / `recovery.img` via `uniLoader`).

## Hardware Bring-Up Status
- **Boot & Display**: Mainline Linux `7.3.8` via `uniLoader`, Exynos 8895 `DSIM0` (`s6e3ha6`) OLED AOD enter→exit + brightness fix, `DRM_SIMPLEDRM` + `DRM_FBDEV_EMULATION` (`1440×2960`, `16×32` Terminus `fbcon`).
- **Touchscreen & OSK**: Mainline `s6sy761` touchscreen + custom framebuffer virtual keyboard (`src/s8_osk.c`, positioned above damaged bottom glass) + hardware `gpio-keys`.
- **Built-in Wi-Fi (BCM4361 / BCM4347)**: Custom mainline Exynos 8895 PCIe0 host driver (`src/pci-exynos8895.c`, PHY/PMU init, `WLAN_REG_ON`, `PERST#`, BAR2 prefetchable quirk) + `brcmfmac` (`14e4:441f`) + Galaxy S8 EU firmware (`src/wifi_fw/`) + interactive Wi-Fi TUI (`src/peniscommunicationsinc`, shortcut `pcinc`). **Verified working on hardware (`ping google.com`).**
- **ARM Mali-G71 MP20 GPU**: Exynos 8895 G3D PMUCAL power-domain driver (`src/exynos8895-g3d-pd.c`) + mainline `DRM_PANFROST` + `src/s8_gpu_info.c`. **Verified working on hardware (`0x60a0 r0p0`, all 20 shader cores active at 800 MHz).**
- **Internal UFS 2.1 Storage & Persistent 53 GiB Debian 12 + KDE Plasma**: Exynos 8895 UFS PHY (`src/phy-exynos8895-ufs.c`) + `ufs-exynos` `UFS_VER_0004` support (including `HCI_MPHY_REFCLK_SEL`, `RX_LANE_0=4`, `EXYNOS_UFS_OPT_UFSPR_SECURE`, and `UNIP_DME_PWR_IND_RESULT` `0x78EC` direct UPMCRS read) + full-capacity `USERDATA` `ext4` & KDE Plasma installer (`src/s8-install-userdata`) + smart auto-`switch_root` `/init` + Volume-Down rescue trigger (`src/s8_vol_down.c`) + Dropbear SSH rescue. **Verified working on hardware (`FAST series_B G_3 L_2`, Toshiba 64 GB UFS 2.1, persistent 53 GiB ext4 booting systemd + KDE Plasma).**

## Repository Layout
- `RunVm.ps1` — Windows QEMU build runner (no WSL required)
- `src/` — Custom kernel drivers, userspace tools (`s8_osk.c`, `s8_gpu_info.c`, `s8_vol_down.c`, `peniscommunicationsinc`, `s8-install-userdata`), BCM4361 firmware, and Exynos 8895 downstream reference files
- `scripts/` — Reproducible VM build, patching, and Odin `.tar` packing scripts (`01_` through `39_`)
- `out/build_info*.txt` — SHA-256 verification manifests for each build pass (`.tar` binaries are gitignored)
