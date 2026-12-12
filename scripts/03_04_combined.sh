#!/bin/bash
set -euo pipefail

mkdir -p /root/build
mountpoint -q /root/build || mount /dev/vdc /root/build
mkdir -p /root/build/tmp && chmod 1777 /root/build/tmp
mountpoint -q /tmp || mount --bind /root/build/tmp /tmp
export TMPDIR=/tmp

echo "=== STEP 1: Verify network & binfmt_misc for arm64 ==="
for i in 1 2 3 4 5; do
    if ip -4 route | grep -q default; then break; fi
    IFACE=$(ip -o link show | awk -F': ' '$2 != "lo" {print $2; exit}')
    [ -n "$IFACE" ] && ip link set "$IFACE" up || true
    dhclient "$IFACE" 2>/dev/null || true
    sleep 1
done
update-binfmts --enable qemu-aarch64 2>/dev/null || true

ROOTFS=/root/build/debian-arm64-rootfs
rm -rf "$ROOTFS"

echo "=== STEP 2: Bootstrap REAL Debian 12 (bookworm) arm64 rootfs via mmdebstrap ==="
mmdebstrap \
    --arch=arm64 \
    --variant=minbase \
    --include=bash,coreutils,util-linux,procps,evtest,fbset,iproute2,kmod \
    --dpkgopt='path-exclude=/usr/share/doc/*' \
    --dpkgopt='path-exclude=/usr/share/man/*' \
    --dpkgopt='path-exclude=/usr/share/info/*' \
    --dpkgopt='path-exclude=/usr/share/locale/*' \
    bookworm "$ROOTFS" http://deb.debian.org/debian

echo "=== STEP 3: Trim caches while keeping real Debian dpkg/apt intact ==="
rm -rf "$ROOTFS/var/cache/apt/archives/"*.deb \
       "$ROOTFS/var/lib/apt/lists/"* \
       "$ROOTFS/usr/share/doc/"* \
       "$ROOTFS/usr/share/man/"* \
       "$ROOTFS/usr/share/info/"* \
       "$ROOTFS/usr/share/locale/"* \
       "$ROOTFS/tmp/"*

echo "debian-s8" > "$ROOTFS/etc/hostname"
cat > "$ROOTFS/etc/hosts" << 'EOF'
127.0.0.1 localhost debian-s8
EOF

echo "=== STEP 4: Install Pass 1 /init (fbcon banner + hardware probe + live touch/button test + Debian shell) ==="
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

hostname -F /etc/hostname 2>/dev/null || true
ip link set lo up 2>/dev/null || true

# Redirect stdin/stdout/stderr to framebuffer console tty1 (fallback to tty0/console)
if [ -c /dev/tty1 ]; then
    exec </dev/tty1 >/dev/tty1 2>&1
elif [ -c /dev/tty0 ]; then
    exec </dev/tty0 >/dev/tty0 2>&1
fi

# Disable screen blanking & cursor blink clutter
printf '\033[9;0]\033[14;0]'
clear

echo "============================================================"
echo "   DEBIAN GNU/LINUX ON SAMSUNG GALAXY S8 (dreamlte / 8895)"
echo "   Pass 1: Mainline Linux + uniLoader + Real Debian arm64"
echo "============================================================"
echo ""
echo "[OS]     $(grep PRETTY_NAME /etc/os-release | cut -d= -f2 | tr -d '\"')"
echo "[KERNEL] $(uname -srmo)"
echo "[ARCH]   $(dpkg --print-architecture) | dpkg $(dpkg --version | head -n1 | awk '{print $NF}')"
echo "[CPUS]   $(nproc) online cores"
echo "[MEMORY] $(free -h | awk '/Mem:/ {print $2 " total, " $7 " avail"}')"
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

# Check if a persistent Debian rootfs is on microSD (Pass 2 ready!)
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

# Start live input monitor in background so pressing buttons or touching screen gives instant live feedback!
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

echo "=== STEP 5: Pack Debian arm64 rootfs into ramdisk.cpio.xz (CRC32 for kernel) ==="
du -sh "$ROOTFS"
(cd "$ROOTFS" && find . -print0 | cpio --null -ov --format=newc 2>/dev/null | xz --check=crc32 -6 -T0 > /root/build/ramdisk.cpio.xz)
ls -lh /root/build/ramdisk.cpio.xz
echo "=== INITRAMFS_BUILD_COMPLETE ==="


set -euo pipefail

mkdir -p /root/build /mnt/out
mountpoint -q /root/build || mount /dev/vdc /root/build

echo "=== STEP 1: Check inputs ==="
KERNEL=/root/build/linux-7.3.8/arch/arm64/boot/Image
DTB=/root/build/linux-7.3.8/arch/arm64/boot/dts/exynos/exynos8895-dreamlte.dtb
RAMDISK=/root/build/ramdisk.cpio.xz
STOCK_DT=/root/build/src/stock_dt.img
UNILOADER=/root/build/src/uniLoader

ls -lh "$KERNEL" "$DTB" "$RAMDISK" "$STOCK_DT"

echo "=== STEP 2: Build uniLoader for dreamlte ==="
cd "$UNILOADER"
mkdir -p blob
cp "$KERNEL" blob/Image
cp "$DTB" blob/dtb
cp "$RAMDISK" blob/ramdisk

make ARCH=aarch64 CROSS_COMPILE=aarch64-linux-gnu- mrproper
make ARCH=aarch64 CROSS_COMPILE=aarch64-linux-gnu- dreamlte_defconfig
make ARCH=aarch64 CROSS_COMPILE=aarch64-linux-gnu- -j8

ls -lh "$UNILOADER/uniLoader"
UNI_SIZE=$(stat -c %s "$UNILOADER/uniLoader")
echo "uniLoader size: $UNI_SIZE bytes"

echo "=== STEP 3: Pack Android boot.img (v0 + Samsung DTBH + SEANDROIDENFORCE) ==="
python3 - << 'PYEOF'
import hashlib, os, struct, gzip

uniloader_path = "/root/build/src/uniLoader/uniLoader"
stock_dt_path  = "/root/build/src/stock_dt.img"
out_boot_img   = "/root/build/boot.img"

kernel = open(uniloader_path, "rb").read()
dt     = open(stock_dt_path, "rb").read()

# Create minimal valid empty gzipped cpio ramdisk so S-Boot sees ramdisk_size > 0
# (uniLoader boots its own embedded Debian ramdisk)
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
board_name     = b"SRPPH16A001KU"  # standard dreamlte board string (16 bytes max)

# Android boot.img v0 SHA1 ID
sha = hashlib.sha1()
sha.update(kernel)
sha.update(struct.pack("<I", len(kernel)))
sha.update(ramdisk)
sha.update(struct.pack("<I", len(ramdisk)))
sha.update(b"")
sha.update(struct.pack("<I", 0))
sha.update(dt)
sha.update(struct.pack("<I", len(dt)))
boot_id = sha.digest() + b"\x00" * 12  # 32 bytes

# Struct boot_img_hdr (v0 with Samsung/QC dt_size at offset 40)
hdr = struct.pack(
    "<8sIIIIIIIIII16s512s32s1024s",
    b"ANDROID!",
    len(kernel),
    kernel_addr,
    len(ramdisk),
    ramdisk_addr,
    0,              # second_size
    second_addr,
    tags_addr,
    pagesize,
    len(dt),        # unused/dt_size for Exynos DTBH
    0,              # os_version
    board_name.ljust(16, b"\x00")[:16],
    cmdline.ljust(512, b"\x00")[:512],
    boot_id,
    b"\x00" * 1024  # extra_cmdline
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

# Samsung S8 dreamlte BOOT partition is 40 MiB (41,943,040 bytes; conservative 40,960,000 bytes)
if len(boot_img) > 40960000:
    raise SystemExit(f"ERROR: boot.img ({len(boot_img)} bytes) exceeds 40,960,000-byte BOOT partition limit!")
PYEOF

echo "=== STEP 4: Create Odin-flashable USTAR .tar (AP slot) ==="
cd /root/build
tar --format=ustar -cf /root/build/s8-debian-pass1.tar boot.img
tar -tvf /root/build/s8-debian-pass1.tar
ls -lh /root/build/boot.img /root/build/s8-debian-pass1.tar

echo "=== STEP 5: Export to /dev/vdb (out.img) ==="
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
