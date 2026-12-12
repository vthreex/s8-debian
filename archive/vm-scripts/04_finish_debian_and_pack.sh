#!/bin/bash
set -euo pipefail

mkdir -p /root/build /mnt/out
if ! mountpoint -q /root/build; then
    e2fsck -p /dev/vdc >/dev/null 2>&1 || true
    mount /dev/vdc /root/build
fi
mkdir -p /root/build/tmp && chmod 1777 /root/build/tmp
mountpoint -q /tmp || mount --bind /root/build/tmp /tmp
export TMPDIR=/tmp

ROOTFS=/root/build/debian-arm64-rootfs
echo "=== STEP 1: Verify existing Debian 12 arm64 rootfs ==="
ls -la "$ROOTFS" "$ROOTFS/bin/bash" "$ROOTFS/usr/bin/dpkg" "$ROOTFS/etc/os-release"
cat "$ROOTFS/etc/os-release"

# Remove any stale dpkg lock left by cancelled mmdebstrap & trim caches
rm -f "$ROOTFS/var/lib/dpkg/lock"* "$ROOTFS/var/lib/dpkg/triggers/Lock" 2>/dev/null || true
rm -rf "$ROOTFS/var/cache/apt/archives/"*.deb \
       "$ROOTFS/var/lib/apt/lists/"* \
       "$ROOTFS/usr/share/doc/"* \
       "$ROOTFS/usr/share/man/"* \
       "$ROOTFS/usr/share/info/"* \
       "$ROOTFS/usr/share/locale/"* \
       "$ROOTFS/tmp/"* \
       "$ROOTFS/usr/bin/qemu-aarch64-static" 2>/dev/null || true

# Ensure essential symlinks & merged-usr sanity
mkdir -p "$ROOTFS/proc" "$ROOTFS/sys" "$ROOTFS/dev" "$ROOTFS/run" "$ROOTFS/tmp" "$ROOTFS/mnt/sd" "$ROOTFS/root"
echo "debian-s8" > "$ROOTFS/etc/hostname"
cat > "$ROOTFS/etc/hosts" << 'EOF'
127.0.0.1 localhost debian-s8
EOF

echo "=== STEP 2: Install Pass 1 /init (real Debian arm64 + fbcon + live button/touch monitor) ==="
cat > "$ROOTFS/init" << 'EOF'
#!/bin/bash
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export HOME=/root
export TERM=linux

mount -t proc proc /proc
mount -t sysfs sysfs /sys
mount -t devtmpfs devtmpfs /dev 2>/dev/null || true
mkdir -p /dev/pts /run /tmp /mnt/sd
mount -t devpts devpts /dev/pts 2>/dev/null || true
mount -t tmpfs tmpfs /run 2>/dev/null || true
mount -t tmpfs tmpfs /tmp 2>/dev/null || true
mount -t pstore pstore /sys/fs/pstore 2>/dev/null || true

# Run native arm64 ldconfig on first boot (instant on real Exynos 8895!)
/sbin/ldconfig 2>/dev/null || true
hostname -F /etc/hostname 2>/dev/null || true
ip link set lo up 2>/dev/null || true

# Redirect console to framebuffer tty1 (fallback tty0)
if [ -c /dev/tty1 ]; then
    exec </dev/tty1 >/dev/tty1 2>&1
elif [ -c /dev/tty0 ]; then
    exec </dev/tty0 >/dev/tty0 2>&1
fi

# Disable screen blanking
printf '\033[9;0]\033[14;0]'
clear

echo "============================================================"
echo "   DEBIAN GNU/LINUX ON SAMSUNG GALAXY S8 (dreamlte / 8895)"
echo "   Pass 1: Mainline Linux 7.3.8 + uniLoader + Debian arm64"
echo "============================================================"
echo ""
echo "[OS]     $(grep PRETTY_NAME /etc/os-release | cut -d= -f2 | tr -d '\"')"
echo "[KERNEL] $(uname -srmo)"
echo "[ARCH]   $(dpkg --print-architecture 2>/dev/null || uname -m) | dpkg $(dpkg --version 2>/dev/null | head -n1 | awk '{print $NF}')"
echo "[CPUS]   $(nproc) online cores"
echo "[MEMORY] $(free -h 2>/dev/null | awk '/Mem:/ {print $2 " total, " $7 " avail"}')"
echo ""

if [ -d /sys/class/graphics/fb0 ]; then
    echo "[DISPLAY] /dev/fb0 ACTIVE:"
    echo "   mode: $(cat /sys/class/graphics/fb0/virtual_size 2>/dev/null) @ $(cat /sys/class/graphics/fb0/bits_per_pixel 2>/dev/null)bpp"
    echo "   name: $(cat /sys/class/graphics/fb0/name 2>/dev/null)"
else
    echo "[DISPLAY] /dev/fb0 not found"
fi
echo ""

echo "[INPUT DEVICES]"
if [ -r /proc/bus/input/devices ]; then
    grep -E '^(N: Name=|H: Handlers=)' /proc/bus/input/devices | sed 's/^/   /'
else
    echo "   (none)"
fi
echo ""

echo "[STORAGE / MICROSD]"
lsblk -o NAME,SIZE,TYPE,FSTYPE,LABEL 2>/dev/null | sed 's/^/   /' || ls -la /dev/mmc* 2>/dev/null || echo "   (no block devices detected)"
echo ""

# Optional Pass 2 hook: auto-boot persistent Debian rootfs on microSD if present
for part in /dev/mmcblk0p2 /dev/mmcblk0p1; do
    if [ -b "$part" ]; then
        if mount -o ro "$part" /mnt/sd 2>/dev/null; then
            if [ -x /mnt/sd/sbin/init ] && [ -f /mnt/sd/etc/debian_version ]; then
                echo "[BOOT] Found persistent Debian on $part! Booting in 5s..."
                sleep 5
                umount /mnt/sd
                mount -o rw "$part" /mnt/sd
                exec switch_root /mnt/sd /sbin/init
            fi
            umount /mnt/sd 2>/dev/null || true
        fi
    fi
done

echo "[DMESG HIGHLIGHTS]"
dmesg | grep -iE 'exynos|simplefb|s6sy761|mmc|gpio-keys|ramoops|fb0|touch' | tail -n 12 | sed 's/^/   /'
echo ""

echo "============================================================"
echo " LIVE INPUT MONITOR ACTIVE (press Vol/Power/Bixby or Touch!)"
echo " Dropping into real Debian arm64 bash shell below."
echo "============================================================"
echo ""

for ev in /dev/input/event*; do
    [ -c "$ev" ] || continue
    (
        evtest "$ev" 2>/dev/null | while IFS= read -r line; do
            case "$line" in
                *"type 1 (EV_KEY)"*|*"ABS_MT_POSITION_X"*|*"ABS_MT_POSITION_Y"*|*"BTN_TOUCH"*)
                    echo "[INPUT $ev] $line"
                    ;;
            esac
        done
    ) &
done

while true; do
    /bin/bash -i
    echo "[init] shell exited, respawning..."
    sleep 1
done
EOF
chmod 755 "$ROOTFS/init"

echo "=== STEP 3: Pack Debian arm64 rootfs into ramdisk.cpio.xz ==="
du -sh "$ROOTFS"
(cd "$ROOTFS" && find . -print0 | cpio --null -o --format=newc 2>/dev/null | xz --check=crc32 -6 -T0 > /root/build/ramdisk.cpio.xz)
ls -lh /root/build/ramdisk.cpio.xz

echo "=== STEP 4: Build uniLoader for dreamlte ==="
KERNEL=/root/build/linux-7.3.8/arch/arm64/boot/Image
DTB=/root/build/linux-7.3.8/arch/arm64/boot/dts/exynos/exynos8895-dreamlte.dtb
RAMDISK=/root/build/ramdisk.cpio.xz
STOCK_DT=/root/build/src/stock_dt.img
UNILOADER=/root/build/src/uniLoader

ls -lh "$KERNEL" "$DTB" "$RAMDISK" "$STOCK_DT"

cd "$UNILOADER"
mkdir -p blob
cp "$KERNEL" blob/Image
cp "$DTB" blob/dtb
cp "$RAMDISK" blob/ramdisk

make ARCH=aarch64 CROSS_COMPILE=aarch64-linux-gnu- mrproper
make ARCH=aarch64 CROSS_COMPILE=aarch64-linux-gnu- dreamlte_defconfig
make ARCH=aarch64 CROSS_COMPILE=aarch64-linux-gnu- -j8

ls -lh "$UNILOADER/uniLoader"

echo "=== STEP 5: Pack Android boot.img (v0 + Samsung DTBH + SEANDROIDENFORCE) ==="
python3 - << 'PYEOF'
import hashlib, struct, gzip

uniloader_path = "/root/build/src/uniLoader/uniLoader"
stock_dt_path  = "/root/build/src/stock_dt.img"
out_boot_img   = "/root/build/boot.img"

kernel = open(uniloader_path, "rb").read()
dt     = open(stock_dt_path, "rb").read()

empty_cpio = b"070701" + b"0" * 104 + b"TRAILER!!!\x00"
empty_cpio += b"\x00" * ((4 - (len(empty_cpio) % 4)) % 4)
ramdisk = gzip.compress(empty_cpio, mtime=0)

pagesize       = 2048
base           = 0x10000000
kernel_addr    = base + 0x00008000
ramdisk_addr   = base + 0x01000000
second_addr    = base + 0x00f00000
tags_addr      = base + 0x00000100
cmdline        = b""
board_name     = b"SRPPH16A001KU"

sha = hashlib.sha1()
sha.update(kernel)
sha.update(struct.pack("<I", len(kernel)))
sha.update(ramdisk)
sha.update(struct.pack("<I", len(ramdisk)))
sha.update(b"")
sha.update(struct.pack("<I", 0))
sha.update(dt)
sha.update(struct.pack("<I", len(dt)))
boot_id = sha.digest() + b"\x00" * 12

hdr = struct.pack(
    "<8sIIIIIIIIII16s512s32s1024s",
    b"ANDROID!",
    len(kernel),
    kernel_addr,
    len(ramdisk),
    ramdisk_addr,
    0,
    second_addr,
    tags_addr,
    pagesize,
    len(dt),
    0,
    board_name.ljust(16, b"\x00")[:16],
    cmdline.ljust(512, b"\x00")[:512],
    boot_id,
    b"\x00" * 1024
)

def pad(data, ps=pagesize):
    rem = len(data) % ps
    return data if rem == 0 else data + b"\x00" * (ps - rem)

boot_img = pad(hdr) + pad(kernel) + pad(ramdisk) + pad(dt) + b"SEANDROIDENFORCE"
with open(out_boot_img, "wb") as f:
    f.write(boot_img)

print(f"Packed {out_boot_img}: {len(boot_img)} bytes ({len(boot_img)/1048576:.2f} MiB)")
print(f"  kernel(uniLoader): {len(kernel)} bytes")
print(f"  dummy ramdisk:     {len(ramdisk)} bytes")
print(f"  stock DTBH:        {len(dt)} bytes (magic={dt[:4]})")
print(f"  trailer:           SEANDROIDENFORCE")

if len(boot_img) > 40960000:
    raise SystemExit(f"ERROR: boot.img ({len(boot_img)} bytes) exceeds 40,960,000-byte BOOT partition limit!")
PYEOF

echo "=== STEP 6: Create Odin-flashable USTAR .tar (AP slot) & export to /dev/vdb ==="
cd /root/build
tar --format=ustar -cf /root/build/s8-debian-pass1.tar boot.img
tar -tvf /root/build/s8-debian-pass1.tar

mkfs.vfat -F 32 /dev/vdb >/dev/null
mount /dev/vdb /mnt/out
cp /root/build/s8-debian-pass1.tar /mnt/out/
{
    echo "=== S8 (dreamlte / SM-G950F) Debian Pass 1 Build Info ==="
    ls -lh /root/build/linux-7.3.8/arch/arm64/boot/Image
    ls -lh /root/build/linux-7.3.8/arch/arm64/boot/dts/exynos/exynos8895-dreamlte.dtb
    ls -lh /root/build/ramdisk.cpio.xz
    ls -lh /root/build/src/uniLoader/uniLoader
    ls -lh /root/build/boot.img
    ls -lh /root/build/s8-debian-pass1.tar
    sha256sum /root/build/boot.img /root/build/s8-debian-pass1.tar
} > /mnt/out/build_info.txt
cat /mnt/out/build_info.txt
sync
umount /mnt/out
echo "=== PACK_ODIN_COMPLETE ==="
