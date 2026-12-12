#!/bin/bash
set -euo pipefail

mkdir -p /root/build /mnt/out
mountpoint -q /root/build || mount /dev/vdc /root/build
mkdir -p /root/build/tmp && chmod 1777 /root/build/tmp
mountpoint -q /tmp || mount --bind /root/build/tmp /tmp
export TMPDIR=/tmp

ROOTFS=/root/build/debian-arm64-rootfs

echo "=== STEP 1: Diagnose why /proc /sys /dev failed in Pass 2 ==="
grep -E 'CONFIG_(PROC_FS|SYSFS|DEVTMPFS|FB_DEVICE|INPUT_EVDEV|INPUT_UINPUT|TMPFS|UNIX98_PTYS|PSTORE)=' /root/build/linux-7.3.8/.config || true
ls -la "$ROOTFS/bin/mount" "$ROOTFS/usr/bin/mount" "$ROOTFS/sbin/ldconfig" "$ROOTFS/usr/sbin/ldconfig" 2>&1 || true
ls -la "$ROOTFS/lib" "$ROOTFS/lib64" "$ROOTFS/usr/lib/aarch64-linux-gnu/libc.so.6" 2>&1 || true

echo "=== STEP 2: Build static /sbin/s8-early-mount (raw mount syscalls, zero deps) ==="
cat > /tmp/s8_early_mount.c << 'CEOF'
#include <errno.h>
#include <stdio.h>
#include <string.h>
#include <sys/mount.h>
#include <sys/stat.h>

static void do_mnt(const char *src, const char *tgt, const char *fstype, unsigned long flags) {
    mkdir(tgt, 0755);
    if (mount(src, tgt, fstype, flags, NULL) != 0 && errno != EBUSY) {
        fprintf(stderr, "early-mount: %s -> %s (%s) failed: %s\n", src, tgt, fstype, strerror(errno));
    }
}

int main(void) {
    do_mnt("proc", "/proc", "proc", 0);
    do_mnt("sysfs", "/sys", "sysfs", 0);
    do_mnt("devtmpfs", "/dev", "devtmpfs", 0);
    do_mnt("devpts", "/dev/pts", "devpts", 0);
    do_mnt("tmpfs", "/run", "tmpfs", 0);
    do_mnt("tmpfs", "/tmp", "tmpfs", 0);
    do_mnt("pstore", "/sys/fs/pstore", "pstore", 0);
    return 0;
}
CEOF
mkdir -p "$ROOTFS/usr/local/sbin" "$ROOTFS/usr/local/bin"
aarch64-linux-gnu-gcc -O2 -static -Wall -o "$ROOTFS/usr/local/sbin/s8-early-mount" /tmp/s8_early_mount.c
chmod 755 "$ROOTFS/usr/local/sbin/s8-early-mount"

echo "=== STEP 3: Build static /usr/local/bin/s8-osk (zero shared-lib risk!) ==="
tar -xf /dev/vdd -C /tmp
aarch64-linux-gnu-gcc -O2 -static -Wall -Wextra -o "$ROOTFS/usr/local/bin/s8-osk" /tmp/s8_osk.c
chmod 755 "$ROOTFS/usr/local/bin/s8-osk"
ls -lh "$ROOTFS/usr/local/sbin/s8-early-mount" "$ROOTFS/usr/local/bin/s8-osk"

echo "=== STEP 4: Install fixed /init (static early-mount, proper tty1, no cursor-home bug) ==="
cat > "$ROOTFS/init" << 'EOF'
#!/bin/bash
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export HOME=/root
export TERM=linux

# Mount /proc, /sys, /dev (devtmpfs), /dev/pts, /run, /tmp, /sys/fs/pstore via raw syscalls
/usr/local/sbin/s8-early-mount

/sbin/ldconfig 2>/dev/null || true
hostname -F /etc/hostname 2>/dev/null || true
ip link set lo up 2>/dev/null || true

if [ -c /dev/tty1 ]; then
    exec </dev/tty1 >/dev/tty1 2>&1
elif [ -c /dev/tty0 ]; then
    exec </dev/tty0 >/dev/tty0 2>&1
fi

# Disable screen blanking, set scroll region to rows 1..59 ONCE before printing banner
printf '\033[9;0]\033[14;0]\033[1;59r\033[H\033[2J'
stty rows 59 cols 90 2>/dev/null || true

# Launch static ARM64 framebuffer Touch OSK daemon
/usr/local/bin/s8-osk >/tmp/osk.log 2>&1 &
sleep 1

echo "=========================================================================="
echo "  DEBIAN GNU/LINUX 12 (bookworm) - SAMSUNG GALAXY S8 (dreamlte / 8895)"
echo "  Mainline Linux 7.3.8 | 16x32 Terminus | DSIM0 AOD Fix | Touch OSK"
echo "=========================================================================="
echo "OS:     $(grep PRETTY_NAME /etc/os-release | cut -d= -f2 | tr -d '\"')"
echo "Kernel: $(uname -srmo)"
echo "CPUs:   $(nproc) cores | RAM: $(free -h 2>/dev/null | awk '/Mem:/ {print $2 " total, " $7 " avail"}')"
if [ -d /sys/class/graphics/fb0 ]; then
    echo "FB0:    $(cat /sys/class/graphics/fb0/virtual_size 2>/dev/null) @ $(cat /sys/class/graphics/fb0/bits_per_pixel 2>/dev/null)bpp | dev=$(ls /dev/fb0 /dev/uinput 2>/dev/null | tr '\n' ' ')"
else
    echo "FB0:    /sys/class/graphics/fb0 missing (dev=$(ls /dev/fb* /dev/uinput 2>/dev/null | tr '\n' ' '))"
fi
echo ""
echo "[INPUT DEVICES]"
grep -E '^(N: Name=|H: Handlers=)' /proc/bus/input/devices 2>/dev/null | sed 's/^N: Name=/  /; s/^H: Handlers=/    -> /'
echo ""
echo "[OSK STATUS]"
cat /tmp/osk.log 2>/dev/null | sed 's/^/  /'
echo ""
echo "[STORAGE / MICROSD]"
lsblk -o NAME,SIZE,TYPE,FSTYPE,LABEL 2>/dev/null | sed 's/^/  /' || echo "  (none)"
echo ""
echo "Ready! Tap the keyboard below to type in real Debian bash (Bixby/CLR redraws)."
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

echo "=== STEP 6: Pack boot.img & s8-debian-pass2b-touch.tar ==="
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
tar --format=ustar -cf /root/build/s8-debian-pass2b-touch.tar boot.img
mkfs.vfat -F 32 /dev/vdb >/dev/null
mount /dev/vdb /mnt/out
cp /root/build/s8-debian-pass2b-touch.tar /mnt/out/
sha256sum /root/build/boot.img /root/build/s8-debian-pass2b-touch.tar > /mnt/out/build_info_pass2b.txt
cat /mnt/out/build_info_pass2b.txt
sync
umount /mnt/out
echo "=== PASS2B_COMPLETE ==="
