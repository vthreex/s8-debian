#!/bin/bash
set -euo pipefail

mkdir -p /root/build /mnt/out
mountpoint -q /root/build || mount /dev/vdc /root/build
mkdir -p /root/build/tmp && chmod 1777 /root/build/tmp
mountpoint -q /tmp || mount --bind /root/build/tmp /tmp
export TMPDIR=/tmp

echo "=== STEP 1: Restore crisp native 16x32 Terminus font & enable CONFIG_INPUT_UINPUT=y ==="
cd /root/build/linux-7.3.8
if [ -f lib/fonts/font_ter16x32.c.orig ]; then
    cp lib/fonts/font_ter16x32.c.orig lib/fonts/font_ter16x32.c
fi
# Ensure .pref = 10 on TER16x32 so it is always preferred
sed -i 's/\.pref\s*=\s*-1/.pref\t= 10/' lib/fonts/font_ter16x32.c

./scripts/config --enable INPUT_MISC --enable INPUT_UINPUT --enable UHID
sed -i 's/^# CONFIG_FONT_TER16x32 is not set/CONFIG_FONT_TER16x32=y/' .config
make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- olddefconfig

grep -E 'CONFIG_(FONT_TER16x32|INPUT_UINPUT|TOUCHSCREEN_S6SY761|I2C_EXYNOS5|KEYBOARD_GPIO)' .config
if ! grep -q '^CONFIG_INPUT_UINPUT=y' .config; then
    echo "FATAL: CONFIG_INPUT_UINPUT is NOT =y!"
    exit 1
fi
if ! grep -q '^CONFIG_FONT_TER16x32=y' .config; then
    echo "FATAL: CONFIG_FONT_TER16x32 is NOT =y!"
    exit 1
fi

echo "=== STEP 2: Incremental kernel build (font 16x32 + uinput) ==="
make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- -j8 Image
ls -lh arch/arm64/boot/Image

echo "=== STEP 3: Cross-compile s8-osk (ARM64 native framebuffer OSK + touch) ==="
tar -xf /dev/vdd -C /tmp
ROOTFS=/root/build/debian-arm64-rootfs
mkdir -p "$ROOTFS/usr/local/bin"
aarch64-linux-gnu-gcc -O2 -Wall -Wextra -o "$ROOTFS/usr/local/bin/s8-osk" /tmp/s8_osk.c
chmod 755 "$ROOTFS/usr/local/bin/s8-osk"
file "$ROOTFS/usr/local/bin/s8-osk"
ls -lh "$ROOTFS/usr/local/bin/s8-osk"

echo "=== STEP 4: Update /init for 16x32 console (top 60 rows) + live Touch OSK (bottom 960px) ==="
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

# Disable blanking & confine terminal scroll region to top 59 rows (above OSK at y=1936)
printf '\033[9;0]\033[14;0]\033[1;59r\033[H\033[2J'
stty rows 59 cols 90 2>/dev/null || true

# Launch Touch On-Screen Keyboard daemon on bottom third of /dev/fb0
/usr/local/bin/s8-osk >/tmp/osk.log 2>&1 &
sleep 1

# Re-apply scroll region cleanly after OSK draws
printf '\033[1;59r\033[H'

echo "=========================================================================="
echo "  DEBIAN GNU/LINUX 12 (bookworm) - SAMSUNG GALAXY S8 (dreamlte / 8895)"
echo "  Mainline Linux 7.3.8 | 16x32 Terminus | DSIM0 AOD Fix | Touch OSK"
echo "=========================================================================="
echo "OS:     $(grep PRETTY_NAME /etc/os-release | cut -d= -f2 | tr -d '\"')"
echo "Kernel: $(uname -srmo)"
echo "CPUs:   $(nproc) cores | RAM: $(free -h 2>/dev/null | awk '/Mem:/ {print $2 " total, " $7 " avail"}')"
if [ -d /sys/class/graphics/fb0 ]; then
    echo "FB0:    $(cat /sys/class/graphics/fb0/virtual_size 2>/dev/null) @ $(cat /sys/class/graphics/fb0/bits_per_pixel 2>/dev/null)bpp | uinput: $(ls /dev/uinput 2>/dev/null || echo missing)"
fi
echo ""
echo "[INPUT DEVICES]"
grep -E '^(N: Name=|H: Handlers=)' /proc/bus/input/devices 2>/dev/null | sed 's/^N: Name=/  /; s/^H: Handlers=/    -> /'
echo ""
echo "[STORAGE / MICROSD]"
lsblk -o NAME,SIZE,TYPE,FSTYPE,LABEL 2>/dev/null | sed 's/^/  /' || echo "  (none)"
echo ""
echo "[TOUCH / DISPLAY DMESG]"
dmesg | grep -iE 's6sy761|hsi2c|usi|input:|simplefb|mmc|gpio-keys' | tail -n 10 | sed 's/^/  /'
echo ""
echo "Tip: Tap the keyboard below to type in real Debian bash! Bixby/CLR redraws OSK."
echo ""

# Keep PS1 short & clean for phone terminal
export PS1='root@debian-s8:\w# '

while true; do
    stty rows 59 cols 90 2>/dev/null || true
    printf '\033[1;59r'
    /bin/bash -i
    sleep 1
done
EOF
chmod 755 "$ROOTFS/init"

echo "=== STEP 5: Repack ramdisk.cpio.xz & uniLoader (keeping AOD OLED fix!) ==="
(cd "$ROOTFS" && find . -print0 | cpio --null -o --format=newc 2>/dev/null | xz --check=crc32 -9 -T0 > /root/build/ramdisk.cpio.xz)

UNILOADER=/root/build/src/uniLoader
cd "$UNILOADER"
cp /root/build/linux-7.3.8/arch/arm64/boot/Image blob/Image
cp /root/build/linux-7.3.8/arch/arm64/boot/dts/exynos/exynos8895-dreamlte.dtb blob/dtb
cp /root/build/ramdisk.cpio.xz blob/ramdisk
make ARCH=aarch64 CROSS_COMPILE=aarch64-linux-gnu- -j8
ls -lh "$UNILOADER/uniLoader"

echo "=== STEP 6: Pack boot.img & s8-debian-pass2-osk.tar ==="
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
tar --format=ustar -cf /root/build/s8-debian-pass2-osk.tar boot.img
mkfs.vfat -F 32 /dev/vdb >/dev/null
mount /dev/vdb /mnt/out
cp /root/build/s8-debian-pass2-osk.tar /mnt/out/
sha256sum /root/build/boot.img /root/build/s8-debian-pass2-osk.tar > /mnt/out/build_info_pass2.txt
cat /mnt/out/build_info_pass2.txt
sync
umount /mnt/out
echo "=== PASS2_OSK_COMPLETE ==="
