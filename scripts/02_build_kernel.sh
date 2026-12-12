#!/bin/bash
set -euo pipefail

mkdir -p /root/build
if ! mountpoint -q /root/build; then
    e2fsck -p /dev/vdc >/dev/null 2>&1 || true
    mount /dev/vdc /root/build
fi
mkdir -p /root/build/tmp && chmod 1777 /root/build/tmp
mountpoint -q /tmp || mount --bind /root/build/tmp /tmp
export TMPDIR=/tmp
cd /root/build/linux-7.3.8

echo "=== STEP 1: Generate minimal allnoconfig + Exynos 8895 dreamlte config ==="
make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- allnoconfig

./scripts/config \
    --enable 64BIT \
    --enable EXPERT \
    --enable ARCH_EXYNOS \
    --enable SOC_SAMSUNG \
    --enable PM \
    --enable PM_GENERIC_DOMAINS \
    --enable EXYNOS_PM_DOMAINS \
    --enable SMP \
    --set-val NR_CPUS 8 \
    --enable ARM_PSCI_FW \
    --enable ARM_GIC \
    --enable OF \
    --enable OF_RESERVED_MEM \
    --enable BINFMT_ELF \
    --enable BINFMT_SCRIPT \
    --enable PRINTK \
    --enable PRINTK_TIME \
    --enable BUG \
    --enable MULTIUSER \
    --enable FUTEX \
    --enable EPOLL \
    --enable SIGNALFD \
    --enable TIMERFD \
    --enable EVENTFD \
    --enable AIO \
    --enable IO_URING \
    --enable SHMEM \
    --enable ADVISE_SYSCALLS \
    --enable MEMBARRIER \
    --enable KALLSYMS \
    --enable POSIX_TIMERS \
    --enable HIGH_RES_TIMERS \
    --enable NO_HZ_IDLE \
    --enable PREEMPT_VOLUNTARY \
    --enable SYSVIPC \
    --enable POSIX_MQUEUE \
    --enable FHANDLE \
    --enable INOTIFY_USER \
    --enable FANOTIFY \
    --enable CGROUPS \
    --enable NAMESPACES \
    --enable MEMCG \
    --enable CGROUP_PIDS \
    --enable CGROUP_CPUACCT \
    --enable TTY \
    --enable UNIX98_PTYS \
    --enable VT \
    --enable VT_CONSOLE \
    --enable VT_HW_CONSOLE_BINDING \
    --enable NET \
    --enable UNIX \
    --enable INET \
    --enable PACKET \
    --enable COMMON_CLK \
    --enable COMMON_CLK_SAMSUNG \
    --enable EXYNOS_ARM64_COMMON_CLK \
    --enable EXYNOS_PMU \
    --enable EXYNOS_CHIPID \
    --enable EXYNOS_USI \
    --enable CLKSRC_EXYNOS_MCT \
    --enable PINCTRL \
    --enable PINCTRL_SAMSUNG \
    --enable PINCTRL_EXYNOS \
    --enable PINCTRL_EXYNOS_ARM64 \
    --enable GPIOLIB \
    --enable OF_GPIO \
    --enable MFD_SYSCON \
    --enable REGULATOR \
    --enable REGULATOR_FIXED_VOLTAGE \
    --enable SERIAL_CORE \
    --enable SERIAL_CORE_CONSOLE \
    --enable SERIAL_SAMSUNG \
    --enable SERIAL_SAMSUNG_CONSOLE \
    --enable PSTORE \
    --enable PSTORE_CONSOLE \
    --enable PSTORE_RAM \
    --enable FB \
    --enable FB_CORE \
    --enable FB_DEVICE \
    --enable FB_SIMPLE \
    --enable FB_CFB_FILLRECT \
    --enable FB_CFB_COPYAREA \
    --enable FB_CFB_IMAGEBLIT \
    --enable FRAMEBUFFER_CONSOLE \
    --enable FRAMEBUFFER_CONSOLE_DETECT_PRIMARY \
    --enable FONT_SUPPORT \
    --enable FONTS \
    --enable FONT_TER16x32 \
    --enable FONT_8x16 \
    --enable LOGO \
    --enable LOGO_LINUX_CLUT224 \
    --enable I2C \
    --enable I2C_CHARDEV \
    --enable I2C_EXYNOS5 \
    --enable INPUT \
    --enable INPUT_EVDEV \
    --enable INPUT_KEYBOARD \
    --enable KEYBOARD_GPIO \
    --enable INPUT_TOUCHSCREEN \
    --enable TOUCHSCREEN_S6SY761 \
    --enable BLOCK \
    --enable BLK_DEV \
    --enable BLK_DEV_INITRD \
    --enable RD_GZIP \
    --enable RD_XZ \
    --enable MMC \
    --enable MMC_BLOCK \
    --enable MMC_DW \
    --enable MMC_DW_PLTFM \
    --enable MMC_DW_EXYNOS \
    --enable DEVTMPFS \
    --enable DEVTMPFS_MOUNT \
    --enable PROC_FS \
    --enable SYSFS \
    --enable TMPFS \
    --enable TMPFS_POSIX_ACL \
    --enable EXT4_FS \
    --enable VFAT_FS \
    --enable NLS \
    --enable NLS_CODEPAGE_437 \
    --enable NLS_ISO8859_1 \
    --enable NLS_UTF8 \
    --enable MSDOS_PARTITION \
    --enable EFI_PARTITION \
    --set-str CMDLINE "console=tty0 loglevel=7 ignore_loglevel fbcon=font:TER16x32 clk_ignore_unused pd_ignore_unused root=/dev/ram0 rdinit=/init" \
    --enable CMDLINE_FORCE

make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- olddefconfig
# Second pass so symbols unlocked by EXPERT/FRAMEBUFFER_CONSOLE/I2C/MMC/etc. stick
./scripts/config \
    --enable FONT_SUPPORT --enable FONTS --enable FONT_TER16x32 --enable FONT_8x16 \
    --enable TOUCHSCREEN_S6SY761 --enable KEYBOARD_GPIO --enable MMC_DW_EXYNOS \
    --enable I2C_EXYNOS5 --enable EXYNOS_USI --enable EXYNOS_ARM64_COMMON_CLK \
    --enable PINCTRL_EXYNOS_ARM64 --enable CLKSRC_EXYNOS_MCT --enable FB_SIMPLE \
    --enable CMDLINE_FORCE
make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- olddefconfig
# Pass 3: FONTS is now =y, so FONT_TER16x32 / FONT_SUN12x22 stick cleanly
./scripts/config --enable FONTS --enable FONT_TER16x32 --enable FONT_SUN12x22 --enable FONT_8x16
make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- olddefconfig

echo "=== Verifying critical config symbols ==="
MISSING=0
for sym in ARCH_EXYNOS SMP BINFMT_ELF BINFMT_SCRIPT FB_SIMPLE FRAMEBUFFER_CONSOLE I2C_EXYNOS5 TOUCHSCREEN_S6SY761 KEYBOARD_GPIO MMC_DW_EXYNOS EXYNOS_USI EXYNOS_ARM64_COMMON_CLK PINCTRL_EXYNOS_ARM64 CLKSRC_EXYNOS_MCT RD_XZ DEVTMPFS_MOUNT CMDLINE_FORCE; do
    if ! grep -q "^CONFIG_${sym}=y" .config; then
        echo "FATAL: CONFIG_${sym} is NOT =y!"
        grep "CONFIG_${sym}" .config || true
        MISSING=1
    fi
done
grep -E 'CONFIG_FONT' .config || true
if [ "$MISSING" -ne 0 ]; then exit 1; fi
echo "=== ALL 17 CRITICAL SYMBOLS VERIFIED =y ==="

echo "=== STEP 2: Compile lean Image and exynos8895-dreamlte.dtb ==="
make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- -j8 Image exynos/exynos8895-dreamlte.dtb

ls -lh arch/arm64/boot/Image arch/arm64/boot/dts/exynos/exynos8895-dreamlte.dtb
echo "=== KERNEL_BUILD_COMPLETE ==="
