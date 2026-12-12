#!/bin/sh
mkdir -p /root/build
mount /dev/vdc /root/build
K=/root/build/linux-7.3.8
R=/root/build/debian-arm64-rootfs

echo "=== 1. phy-exynos7-ufs.c ==="
cat $K/drivers/phy/samsung/phy-exynos7-ufs.c

echo "=== 2. phy-exynosautov9-ufs.c (head 40 & tail 40) ==="
head -n 40 $K/drivers/phy/samsung/phy-exynosautov9-ufs.c
echo "---"
tail -n 40 $K/drivers/phy/samsung/phy-exynosautov9-ufs.c

echo "=== 3. ufs-exynos.c drvs & of_match ==="
tail -n 140 $K/drivers/ufs/host/ufs-exynos.c

echo "=== 4. exynos8895.dtsi fsys0/pmu ==="
grep -n -C 8 "fsys0\|pmu_system_controller\|11020000\|16480000" $K/arch/arm64/boot/dts/exynos/exynos8895.dtsi | head -n 80

echo "=== 5. .config systemd & UFS check ==="
grep -E "^#? ?CONFIG_(SCSI|BLK_DEV_SD|SCSI_UFSHCD|SCSI_UFS_EXYNOS|PHY_SAMSUNG_UFS|AUTOFS|FHANDLE|EPOLL|SIGNALFD|TIMERFD|INOTIFY_USER|DEVTMPFS|TMPFS|EXT4_FS|CGROUP|BPF|SECCOMP|UNIX|NET|DMIID|OVERLAY_FS|FUSE_FS|BLK_DEV_LOOP|SWAP|ZRAM|INPUT_UINPUT|INPUT_EVDEV|HID|USB_HID)=" $K/.config | sort

echo "=== 6. busybox / rootfs tools check ==="
ls -la $R/bin/busybox $R/usr/bin/busybox $R/sbin/mkfs.ext4 $R/usr/sbin/mkfs.ext4 $R/sbin/switch_root $R/usr/sbin/switch_root $R/sbin/blockdev $R/usr/sbin/blockdev 2>&1 || true
ls -la $R/init

umount /root/build
