# Debian 12 (`bookworm`, `arm64`) on Samsung Galaxy S8 (`dreamlte` / Exynos 8895)

Native **Debian GNU/Linux 12 (`arm64`)** running on **mainline Linux `7.3.8`** for the bootloader-unlocked **Samsung Galaxy S8 (`SM-G950F`, Exynos 8895, `dreamlte`)**, packaged as Odin-flashable `AP` `.tar` images (`boot.img` / `recovery.img` via [`uniLoader`](https://github.com/ivoszbg/uniLoader)).

## Hardware Bring-Up Status
- **Boot & Display**: Mainline Linux `7.3.8` via `uniLoader`, Exynos 8895 `DSIM0` (`s6e3ha6`) OLED AOD enter→exit + brightness fix, `DRM_SIMPLEDRM` + `DRM_FBDEV_EMULATION` (`1440×2960`, `16×32` Terminus `fbcon`).
- **Touchscreen & OSK**: Mainline `s6sy761` touchscreen + custom framebuffer virtual keyboard (`src/s8_osk.c`, positioned above damaged bottom glass) + hardware `gpio-keys`.
- **Built-in Wi-Fi (BCM4361 / BCM4347)**: Custom mainline Exynos 8895 PCIe0 host driver (PHY/PMU init, `WLAN_REG_ON`, `PERST#`, BAR2 prefetchable quirk) + `brcmfmac` (`14e4:441f`) + Galaxy S8 EU firmware (`src/wifi_fw/`) + interactive Wi-Fi TUI (`src/peniscommunicationsinc`, shortcut `pcinc`). **Verified working on hardware (`ping google.com`).**
- **ARM Mali-G71 MP20 GPU**: Exynos 8895 G3D PMUCAL power-domain driver + mainline `DRM_PANFROST` + `src/s8_gpu_info.c`. **Verified working on hardware (`0x60a0 r0p0`, all 20 shader cores active at 800 MHz).**
- **Internal UFS 2.1 Storage & Persistent 53 GiB Debian 12 + KDE Plasma**: Exynos 8895 UFS PHY + `ufs-exynos` `UFS_VER_0004` support (including `HCI_MPHY_REFCLK_SEL`, `RX_LANE_0=4`, `EXYNOS_UFS_OPT_UFSPR_SECURE`, and `UNIP_DME_PWR_IND_RESULT` `0x78EC` direct UPMCRS read) + full-capacity `USERDATA` `ext4` & KDE Plasma installer (`src/s8-install-userdata`) + smart auto-`switch_root` `/init` + Volume-Down rescue trigger (`src/s8_vol_down.c`) + Dropbear SSH rescue. **Verified working on hardware (`FAST series_B G_3 L_2`, Toshiba 64 GB UFS 2.1, persistent 53 GiB ext4 booting systemd + KDE Plasma).**

## Building

Runs on any x86_64 or arm64 Linux box. No VM is needed: the kernel and uniLoader are cross-compiled, and the Debian rootfs is bootstrapped with `mmdebstrap` + `qemu-user-static`.

```sh
# Debian / Ubuntu host deps
sudo apt install gcc-aarch64-linux-gnu build-essential bc bison flex libssl-dev \
    python3 git curl cpio xz-utils patch mmdebstrap qemu-user-static binfmt-support debian-archive-keyring

sudo ./build.sh          # or: sudo make
```

The full build needs root, because `mmdebstrap` and the initramfs need real root ownership. On a 4-core box it takes about 10 minutes. It:

1. downloads `linux-7.3.8.tar.xz` (SHA-256 pinned) and clones `uniLoader` at a pinned commit (`versions.env`)
2. applies `patches/linux/*.patch`, configures with `kernel/dreamlte_defconfig`, and builds `Image` + `exynos8895-dreamlte.dtb`
3. bootstraps a minimal Debian 12 arm64 rootfs (`rootfs/packages.txt`), adds `rootfs/overlay/` (the `/init`, configs), the static S8 tools, the Wi-Fi firmware, and the scripts, then packs it into `ramdisk.cpio.xz`
4. applies `patches/uniloader/*.patch` and builds uniLoader with the kernel, DTB, and initramfs embedded
5. wraps that into Samsung v0 `boot.img` / `recovery.img` (`tools/mkbootimg_s8.py`, stock DTBH + `SEANDROIDENFORCE`) and writes:
   - `out/s8-debian-recovery.tar` and `out/s8-debian-boot.tar` (Odin `AP` slot)
   - `out/build_info.txt` (sizes + SHA-256)

You can also run single stages: `./build.sh fetch|kernel|rootfs|initramfs|uniloader|images|clean|distclean` (or the same names as `make` targets). The kernel and uniLoader trees under `build/` stay patched between runs. Run `./build.sh clean` to start fresh; it keeps the downloads.

Env overrides: `JOBS`, `BUILD_DIR`, `OUT_DIR`, `CROSS_COMPILE`, plus anything in `versions.env`.

### SSH + auto Wi-Fi
The initramfs auto-connects to a saved Wi-Fi network and starts `dropbear` so you can `ssh root@<phone-ip>`. Device secrets are never committed:

- `secrets/saved.tsv` (or `S8_WIFI_SAVED=/path`): one line, `SSID<TAB>PSK`. It only connects to that exact SSID.
- `S8_ROOT_PASSWORD`: the root password. It defaults to `root`, and the build warns about it.
- `S8_SSH_AUTHORIZED_KEYS=/path/to/authorized_keys`: key login (recommended).

`sudo` drops env vars, so pass them inline: `sudo S8_ROOT_PASSWORD=... S8_SSH_AUTHORIZED_KEYS=$HOME/.ssh/id_ed25519.pub ./build.sh`.

### Kernel changes
| Patch | What |
|---|---|
| `0001` | Prefer Terminus 16×32 for `fbcon` |
| `0002` | Exynos 8895 PCIe0 DWC host driver (`pci-exynos8895.c`) + DWC pre-mapped CFG0 tweak |
| `0003` | `brcmfmac` BCM4361/BCM4347 PCIe IDs + firmware |
| `0004` | Exynos 8895 G3D power domain (`exynos8895-g3d-pd.c`) |
| `0005` | Exynos 8895 UFS PHY (`phy-exynos8895-ufs.c`) |
| `0006` | `ufs-exynos` Exynos 8895 / `UFS_VER_0004` support (WIP) |
| `0007` | `exynos8895.dtsi` / `dreamlte` DTS: PCIe0, G3D + Mali, UFS |
| `0008` | `ufs-exynos` + `ufshcd`: Exynos 8895 direct UniPro UPMCRS read (HS-G3 2-lane) |

To change the kernel config: `make -C build/linux-7.3.8 ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- menuconfig savedefconfig`, then copy `defconfig` over `kernel/dreamlte_defconfig`.

## Repository Layout
- `build.sh`, `Makefile`, `versions.env`: the build
- `patches/linux/`, `patches/uniloader/`, `kernel/dreamlte_defconfig`: kernel + bootloader changes
- `rootfs/`: package list and overlay (`/init`, hostname, apt config, neofetch config) for the initramfs
- `src/`: userspace tools (`s8_osk.c`, `s8_gpu_info.c`, `s8_vol_down.c`, `s8_early_mount.c`, `peniscommunicationsinc`, `s8-install-userdata`, `neofetch`), BCM4361 firmware, stock DTBH
- `tools/mkbootimg_s8.py`: Samsung boot/recovery image packer
- `reference/downstream/`: Samsung downstream Exynos 8895 sources used while porting (not built)
- `archive/`: the retired Windows/QEMU numbered scripts (`01_`..`39_`) and the old per-pass SHA-256 manifests
