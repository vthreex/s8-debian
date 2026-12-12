#!/bin/bash
set -euo pipefail

mkdir -p /root/build /mnt/out
mountpoint -q /root/build || mount /dev/vdc /root/build
mkdir -p /root/build/tmp && chmod 1777 /root/build/tmp
mountpoint -q /tmp || mount --bind /root/build/tmp /tmp
export TMPDIR=/tmp

echo "=== STEP 1: Enable CONFIG_DEVMEM=y & disable STRICT_DEVMEM (for live DSIM0 OLED tuner) ==="
cd /root/build/linux-7.3.8
./scripts/config --enable DEVMEM --disable STRICT_DEVMEM
make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- olddefconfig
grep -E 'CONFIG_(DEVMEM|STRICT_DEVMEM)' .config
if ! grep -q '^CONFIG_DEVMEM=y' .config; then
    echo "FATAL: CONFIG_DEVMEM is NOT =y!"
    exit 1
fi

echo "=== STEP 2: Incremental kernel build (only drivers/char/mem.o + link!) ==="
make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- -j8 Image
ls -lh arch/arm64/boot/Image

echo "=== STEP 3: Compile static s8-osk (TOP-COMPACT OSK + Live DSIM0 OLED Tuner) ==="
tar -xf /dev/vdd -C /tmp
ROOTFS=/root/build/debian-arm64-rootfs
aarch64-linux-gnu-gcc -O2 -static -Wall -Wextra -o "$ROOTFS/usr/local/bin/s8-osk" /tmp/s8_osk.c
chmod 755 "$ROOTFS/usr/local/bin/s8-osk"
ls -lh "$ROOTFS/usr/local/bin/s8-osk"

echo "=== STEP 4: Update /init for TOP-COMPACT layout (top 34 rows terminal, OSK y=1120..1920, bottom pure black) ==="
cat > "$ROOTFS/init" << 'EOF'
#!/bin/bash
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export HOME=/root
export TERM=linux

/usr/local/sbin/s8-early-mount
/sbin/ldconfig 2>/dev/null || true
hostname -F /etc/hostname 2>/dev/null || true
ip link set lo up 2>/dev/null || true

if [ -c /dev/tty1 ]; then
    exec </dev/tty1 >/dev/tty1 2>&1
elif [ -c /dev/tty0 ]; then
    exec </dev/tty0 >/dev/tty0 2>&1
fi

# Confine terminal to clean top 34 rows (above TOP-COMPACT OSK at y=1120)
printf '\033[9;0]\033[14;0]\033[1;34r\033[H\033[2J'
stty rows 34 cols 90 2>/dev/null || true

/usr/local/bin/s8-osk >/tmp/osk.log 2>&1 &
sleep 1

echo "=========================================================================="
echo "  DEBIAN 12 (bookworm) - GALAXY S8 (dreamlte) | TOP OSK + LIVE OLED TUNER"
echo "=========================================================================="
echo "OS:  $(grep PRETTY_NAME /etc/os-release | cut -d= -f2 | tr -d '\"') | $(uname -sr) $(uname -m)"
echo "CPU: $(nproc) cores | RAM: $(free -h 2>/dev/null | awk '/Mem:/ {print $2 " total, " $7 " free"}')"
echo "Controls: VOL+/VOL- or BL+/BL- = live OLED brightness (0=HLPM60 .. 12=HBM)"
echo "          BIXBY or AOD = live AOD reset | POS = toggle TOP / FULL layout"
cat /tmp/osk.log 2>/dev/null | sed 's/^/  /'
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
chmod 755 "$ROOTFS/init"

echo "=== STEP 5: Repack ramdisk.cpio.xz & uniLoader ==="
(cd "$ROOTFS" && find . -print0 | cpio --null -o --format=newc 2>/dev/null | xz --check=crc32 -9 -T0 > /root/build/ramdisk.cpio.xz)

UNILOADER=/root/build/src/uniLoader
cd "$UNILOADER"
cp /root/build/linux-7.3.8/arch/arm64/boot/Image blob/Image
cp /root/build/linux-7.3.8/arch/arm64/boot/dts/exynos/exynos8895-dreamlte.dtb blob/dtb
cp /root/build/ramdisk.cpio.xz blob/ramdisk
make ARCH=aarch64 CROSS_COMPILE=aarch64-linux-gnu- -j8
ls -lh "$UNILOADER/uniLoader"

echo "=== STEP 6: Pack boot.img & s8-debian-pass2c-oled-tuner.tar ==="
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
tar --format=ustar -cf /root/build/s8-debian-pass2c-oled-tuner.tar boot.img
mkfs.vfat -F 32 /dev/vdb >/dev/null
mount /dev/vdb /mnt/out
cp /root/build/s8-debian-pass2c-oled-tuner.tar /mnt/out/
sha256sum /root/build/boot.img /root/build/s8-debian-pass2c-oled-tuner.tar > /mnt/out/build_info_pass2c.txt
cat /mnt/out/build_info_pass2c.txt
sync
umount /mnt/out
echo "=== PASS2C_COMPLETE ==="
