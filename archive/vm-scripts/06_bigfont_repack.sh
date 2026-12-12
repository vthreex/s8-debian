#!/bin/bash
set -euo pipefail

mkdir -p /root/build /mnt/out
mountpoint -q /root/build || mount /dev/vdc /root/build
mkdir -p /root/build/tmp && chmod 1777 /root/build/tmp
mountpoint -q /tmp || mount --bind /root/build/tmp /tmp
export TMPDIR=/tmp

cd /root/build/linux-7.3.8

echo "=== STEP 1: Check fbcon/vt font height limits and fonts.c ==="
grep -nE 'FB_MAX_BLIT|height >|width >|MAX_FONT' drivers/video/fbdev/core/fbcon.c drivers/tty/vt/vt.c include/linux/fb.h 2>/dev/null | head -n 30 || true
grep -n -A12 'get_default_font' lib/fonts/fonts.c | head -n 45 || true

echo "=== STEP 2: Generate crisp 2x pixel-doubled 32x64 Terminus font (from font_ter16x32.c) ==="
# Backup original once so re-runs are idempotent
if [ ! -f lib/fonts/font_ter16x32.c.orig ]; then
    cp lib/fonts/font_ter16x32.c lib/fonts/font_ter16x32.c.orig
fi

python3 - << 'PYEOF'
import re

src = open("lib/fonts/font_ter16x32.c.orig", "r").read()

# Extract all 0x.. hex bytes inside fontdata_ter16x32's data array: { 0, 0, FONTDATAMAX, 0 }, { ... } };
m = re.search(r'\{[^}]*\}\s*,\s*\{(.*?)\}\s*\};', src, re.S)
assert m, "Could not find data array in font_ter16x32.c"
hex_bytes = [int(x, 16) for x in re.findall(r'0x[0-9a-fA-F]{2}', m.group(1))]
assert len(hex_bytes) == 256 * 32 * 2, f"Unexpected byte count: {len(hex_bytes)}"

# Double each bit horizontally (1 byte -> 2 bytes)
def double_byte(b):
    out = 0
    for i in range(8):
        bit = (b >> (7 - i)) & 1
        out = (out << 2) | (3 if bit else 0)
    return (out >> 8) & 0xFF, out & 0xFF

out_bytes = []
for ch in range(256):
    base = ch * 64
    for row in range(32):
        b0 = hex_bytes[base + row * 2]
        b1 = hex_bytes[base + row * 2 + 1]
        d0, d1 = double_byte(b0)
        d2, d3 = double_byte(b1)
        # Emit row twice for 2x vertical scale (32x64)
        out_bytes.extend([d0, d1, d2, d3])
        out_bytes.extend([d0, d1, d2, d3])

assert len(out_bytes) == 256 * 64 * 4

# Preserve exact headers, struct font_data, and macros from font_ter16x32.c.orig!
prefix = src[:m.start(1)]
suffix = src[m.end(1):]
prefix = re.sub(r'#define\s+FONTDATAMAX\s+\d+', f'#define FONTDATAMAX {len(out_bytes)}', prefix)
suffix = re.sub(r'\.width\s*=\s*16', '.width\t= 32', suffix)
suffix = re.sub(r'\.height\s*=\s*32', '.height\t= 64', suffix)
suffix = re.sub(r'\.pref\s*=\s*-?\d+', '.pref\t= 10', suffix)

rows = ["\n"]
for i in range(0, len(out_bytes), 16):
    chunk = ", ".join(f"0x{b:02x}" for b in out_bytes[i:i+16])
    rows.append(f"\t{chunk},\n")

open("lib/fonts/font_ter16x32.c", "w").write(prefix + "".join(rows) + suffix)
print(f"Generated 32x64 Terminus font: {len(out_bytes)} bytes (45x46 console on 1440x2960!)")
PYEOF

echo "=== STEP 3: Force CONFIG_FONT_TER16x32=y and disable tiny 8x16 ==="
# Directly set in .config and run olddefconfig
sed -i 's/^# CONFIG_FONT_TER16x32 is not set/CONFIG_FONT_TER16x32=y/' .config
sed -i 's/^CONFIG_FONT_8x16=y/# CONFIG_FONT_8x16 is not set/' .config
sed -i 's/^CONFIG_FONT_AUTOSELECT=y/# CONFIG_FONT_AUTOSELECT is not set/' .config
grep -q '^CONFIG_FONTS=y' .config || echo 'CONFIG_FONTS=y' >> .config
grep -q '^CONFIG_FONT_TER16x32=y' .config || echo 'CONFIG_FONT_TER16x32=y' >> .config
make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- olddefconfig

grep -E 'CONFIG_FONT' .config
if ! grep -q '^CONFIG_FONT_TER16x32=y' .config; then
    echo "FATAL: CONFIG_FONT_TER16x32 STILL NOT =y!"
    exit 1
fi
echo "=== CONFIG_FONT_TER16x32=y CONFIRMED ==="

echo "=== STEP 4: Incremental kernel rebuild (only font + link!) ==="
make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- -j8 Image
ls -lh arch/arm64/boot/Image

echo "=== STEP 5: Update /init banner width for crisp 45-col 32x64 display & repack ramdisk ==="
ROOTFS=/root/build/debian-arm64-rootfs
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

/sbin/ldconfig 2>/dev/null || true
hostname -F /etc/hostname 2>/dev/null || true
ip link set lo up 2>/dev/null || true

if [ -c /dev/tty1 ]; then
    exec </dev/tty1 >/dev/tty1 2>&1
elif [ -c /dev/tty0 ]; then
    exec </dev/tty0 >/dev/tty0 2>&1
fi

printf '\033[9;0]\033[14;0]'
clear

echo "=========================================="
echo "  DEBIAN 12 (bookworm) - GALAXY S8 8895"
echo "  Mainline Linux 7.3.8 + uniLoader (32x64)"
echo "=========================================="
echo "OS:  $(grep PRETTY_NAME /etc/os-release | cut -d= -f2 | tr -d '\"')"
echo "KRN: $(uname -sr) $(uname -m)"
echo "CPU: $(nproc) cores | RAM: $(free -h 2>/dev/null | awk '/Mem:/ {print $2 " (" $7 " free)"}')"
if [ -d /sys/class/graphics/fb0 ]; then
    echo "FB0: $(cat /sys/class/graphics/fb0/virtual_size 2>/dev/null) @ $(cat /sys/class/graphics/fb0/bits_per_pixel 2>/dev/null)bpp"
fi
echo ""
echo "[INPUTS]"
grep -E '^(N: Name=|H: Handlers=)' /proc/bus/input/devices 2>/dev/null | sed 's/^N: Name=/  /; s/^H: Handlers=/    -> /'
echo ""
echo "[STORAGE / SD]"
lsblk -o NAME,SIZE,FSTYPE,LABEL 2>/dev/null | sed 's/^/  /' || echo "  (none)"
echo ""

for part in /dev/mmcblk0p2 /dev/mmcblk0p1; do
    if [ -b "$part" ]; then
        if mount -o ro "$part" /mnt/sd 2>/dev/null; then
            if [ -x /mnt/sd/sbin/init ] && [ -f /mnt/sd/etc/debian_version ]; then
                echo "[BOOT] Debian on $part! Booting in 5s..."
                sleep 5
                umount /mnt/sd
                mount -o rw "$part" /mnt/sd
                exec switch_root /mnt/sd /sbin/init
            fi
            umount /mnt/sd 2>/dev/null || true
        fi
    fi
done

echo "[DMESG]"
dmesg | grep -iE 'exynos|simplefb|s6sy761|mmc|gpio-keys|fb0|touch' | tail -n 8
echo ""
echo "=========================================="
echo " TOUCH OR PRESS BUTTONS FOR LIVE EVENTS!"
echo "=========================================="

for ev in /dev/input/event*; do
    [ -c "$ev" ] || continue
    (
        evtest "$ev" 2>/dev/null | while IFS= read -r line; do
            case "$line" in
                *"type 1 (EV_KEY)"*|*"ABS_MT_POSITION_X"*|*"ABS_MT_POSITION_Y"*|*"BTN_TOUCH"*)
                    echo "[$(basename "$ev")] $line"
                    ;;
            esac
        done
    ) &
done

while true; do
    /bin/bash -i
    sleep 1
done
EOF
chmod 755 "$ROOTFS/init"

(cd "$ROOTFS" && find . -print0 | cpio --null -o --format=newc 2>/dev/null | xz --check=crc32 -9 -T0 > /root/build/ramdisk.cpio.xz)

echo "=== STEP 6: Rebuild uniLoader, pack boot.img & s8-debian-pass1-bigfont.tar ==="
UNILOADER=/root/build/src/uniLoader
cd "$UNILOADER"
cp /root/build/linux-7.3.8/arch/arm64/boot/Image blob/Image
cp /root/build/linux-7.3.8/arch/arm64/boot/dts/exynos/exynos8895-dreamlte.dtb blob/dtb
cp /root/build/ramdisk.cpio.xz blob/ramdisk
make ARCH=aarch64 CROSS_COMPILE=aarch64-linux-gnu- -j8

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
tar --format=ustar -cf /root/build/s8-debian-pass1-bigfont.tar boot.img
mkfs.vfat -F 32 /dev/vdb >/dev/null
mount /dev/vdb /mnt/out
cp /root/build/s8-debian-pass1-bigfont.tar /mnt/out/
sha256sum /root/build/boot.img /root/build/s8-debian-pass1-bigfont.tar > /mnt/out/build_info_bigfont.txt
cat /mnt/out/build_info_bigfont.txt
sync
umount /mnt/out
echo "=== BIGFONT_COMPLETE ==="
