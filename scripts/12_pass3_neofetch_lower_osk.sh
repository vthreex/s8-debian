#!/bin/bash
set -euo pipefail

mkdir -p /root/build /mnt/out
mountpoint -q /root/build || mount /dev/vdc /root/build
mkdir -p /root/build/tmp && chmod 1777 /root/build/tmp
mountpoint -q /tmp || mount --bind /root/build/tmp /tmp
export TMPDIR=/tmp

ROOTFS=/root/build/debian-arm64-rootfs

echo "=== STEP 1: Unpack s8_osk.c & neofetch and install ==="
tar -xf /dev/vdd -C /tmp
aarch64-linux-gnu-gcc -O2 -static -Wall -Wextra -o "$ROOTFS/usr/local/bin/s8-osk" /tmp/s8_osk.c
chmod 755 "$ROOTFS/usr/local/bin/s8-osk"

sed 's/\r$//' /tmp/neofetch > "$ROOTFS/usr/bin/neofetch"
chmod 755 "$ROOTFS/usr/bin/neofetch"

# Pre-configure neofetch cleanly for the S8 phone console (fast, clean, Debian logo!)
mkdir -p "$ROOTFS/root/.config/neofetch"
cat > "$ROOTFS/root/.config/neofetch/config.conf" << 'EOF'
print_info() {
    info title
    info underline
    info "OS" distro
    info "Host" model
    info "Kernel" kernel
    info "Uptime" uptime
    info "Packages" packages
    info "Shell" shell
    info "Resolution" resolution
    info "CPU" cpu
    info "Memory" memory
    info cols
}
ascii_distro="debian"
EOF

echo "=== STEP 2: Update /init (rows 3..43 below top corners, quiet dmesg, lowered OSK y=1408..2240) ==="
cat > "$ROOTFS/init" << 'EOF'
#!/bin/bash
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export HOME=/root
export TERM=linux
export USER=root

/usr/local/sbin/s8-early-mount
/sbin/ldconfig 2>/dev/null || true
hostname -F /etc/hostname 2>/dev/null || true
ip link set lo up 2>/dev/null || true

# Silence noisy kernel printks so they never overwrite your bash prompt
dmesg -n 1 2>/dev/null || true

if [ -c /dev/tty1 ]; then
    exec </dev/tty1 >/dev/tty1 2>&1
elif [ -c /dev/tty0 ]; then
    exec </dev/tty0 >/dev/tty0 2>&1
fi

# Disable blanking; confine terminal cleanly to rows 3..43 (below curved top corners & above OSK at y=1408)
printf '\033[9;0]\033[14;0]\033[2J\033[3;43r\033[3;1H'
stty rows 41 cols 90 2>/dev/null || true

/usr/local/bin/s8-osk >/tmp/osk.log 2>&1 &
sleep 1

# Auto-run neofetch on boot so you see the full Debian S8 splash immediately!
/usr/bin/neofetch --off 2>/dev/null || true
/usr/bin/neofetch 2>/dev/null || true
echo "Controls: VOL+/VOL- or BL+/BL- = OLED BL | BIXBY = AOD reset | POS = TOP/FULL"
echo ""

export PS1='root@debian-s8:\w# '

while true; do
    if command -v setsid >/dev/null 2>&1 && [ -c /dev/tty1 ]; then
        setsid -c /bin/bash -i </dev/tty1 >/dev/tty1 2>&1
    else
        /bin/bash -i
    fi
    sleep 1
done
EOF
# Wait: remove the duplicate --off line in /init so neofetch runs cleanly once with full Debian ASCII art!
sed -i '/neofetch --off/d' "$ROOTFS/init"
chmod 755 "$ROOTFS/init"

echo "=== STEP 3: Repack ramdisk.cpio.xz & uniLoader ==="
(cd "$ROOTFS" && find . -print0 | cpio --null -o --format=newc 2>/dev/null | xz --check=crc32 -9 -T0 > /root/build/ramdisk.cpio.xz)

UNILOADER=/root/build/src/uniLoader
cd "$UNILOADER"
cp /root/build/linux-7.3.8/arch/arm64/boot/Image blob/Image
cp /root/build/linux-7.3.8/arch/arm64/boot/dts/exynos/exynos8895-dreamlte.dtb blob/dtb
cp /root/build/ramdisk.cpio.xz blob/ramdisk
make ARCH=aarch64 CROSS_COMPILE=aarch64-linux-gnu- -j8
ls -lh "$UNILOADER/uniLoader"

echo "=== STEP 4: Pack boot.img & s8-debian-pass3-neofetch.tar ==="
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
    len(kernel), kernel_addr,
    len(ramdisk), ramdisk_addr,
    0, second_addr, tags_addr, pagesize, len(dt), 0,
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
if len(boot_img) > 40960000:
    raise SystemExit("ERROR: exceeds 40MB BOOT limit!")
PYEOF

cd /root/build
tar --format=ustar -cf /root/build/s8-debian-pass3-neofetch.tar boot.img
mkfs.vfat -F 32 /dev/vdb >/dev/null
mount /dev/vdb /mnt/out
cp /root/build/s8-debian-pass3-neofetch.tar /mnt/out/
sha256sum /root/build/boot.img /root/build/s8-debian-pass3-neofetch.tar > /mnt/out/build_info_pass3.txt
cat /mnt/out/build_info_pass3.txt
sync
umount /mnt/out
echo "=== PASS3_NEOFETCH_COMPLETE ==="
