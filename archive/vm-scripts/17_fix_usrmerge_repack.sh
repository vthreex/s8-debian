#!/bin/bash
set -euo pipefail

mkdir -p /root/build /mnt/out
mountpoint -q /root/build || mount /dev/vdc /root/build
mkdir -p /root/build/tmp && chmod 1777 /root/build/tmp
mountpoint -q /tmp || mount --bind /root/build/tmp /tmp
export TMPDIR=/tmp

ROOTFS=/root/build/debian-arm64-rootfs

echo "=== 1. Diagnose /bin, /sbin, /lib before fix ==="
ls -ld "$ROOTFS/bin" "$ROOTFS/sbin" "$ROOTFS/lib" "$ROOTFS/usr/bin/bash" "$ROOTFS/bin/bash" 2>&1 || true

echo "=== 2. Restore Debian 12 usrmerge symlinks (/bin, /sbin, /lib -> usr/*) ==="
for d in bin sbin lib; do
    if [ -d "$ROOTFS/$d" ] && [ ! -L "$ROOTFS/$d" ]; then
        echo "  Merging real dir /$d into /usr/$d..."
        mkdir -p "$ROOTFS/usr/$d"
        cp -a "$ROOTFS/$d/." "$ROOTFS/usr/$d/"
        rm -rf "$ROOTFS/$d"
        ln -s "usr/$d" "$ROOTFS/$d"
    elif [ ! -e "$ROOTFS/$d" ]; then
        ln -s "usr/$d" "$ROOTFS/$d"
    fi
done

# Remove any accidental x86_64 libs if any snuck in
rm -rf "$ROOTFS/usr/lib/x86_64-linux-gnu" "$ROOTFS/lib64" 2>/dev/null || true

# Ensure /lib/ld-linux-aarch64.so.1 exists cleanly
if [ ! -e "$ROOTFS/usr/lib/ld-linux-aarch64.so.1" ] && [ -e "$ROOTFS/usr/lib/aarch64-linux-gnu/ld-linux-aarch64.so.1" ]; then
    ln -sf aarch64-linux-gnu/ld-linux-aarch64.so.1 "$ROOTFS/usr/lib/ld-linux-aarch64.so.1"
fi

# Ensure busybox tool symlinks live in /usr/bin
if [ -x "$ROOTFS/usr/bin/busybox" ]; then
    for tool in udhcpc pkill wget less vi nc top; do
        if [ ! -e "$ROOTFS/usr/bin/$tool" ] && [ ! -e "$ROOTFS/usr/sbin/$tool" ]; then
            ln -sf /usr/bin/busybox "$ROOTFS/usr/bin/$tool"
        fi
    done
fi

echo "=== 3. Verify /init, /bin/bash, /lib/ld-linux-aarch64.so.1, firmware, and ARM64 ELFs ==="
ls -ld "$ROOTFS/bin" "$ROOTFS/sbin" "$ROOTFS/lib" "$ROOTFS/init"
ls -la "$ROOTFS/bin/bash" "$ROOTFS/lib/ld-linux-aarch64.so.1" "$ROOTFS/usr/local/bin/pcinc"
ls -lh "$ROOTFS/lib/firmware/brcm/"
head -n 2 "$ROOTFS/init"

python3 - <<'PYEOF'
import os, subprocess

rootfs = "/root/build/debian-arm64-rootfs"

def resolve(p):
    for _ in range(10):
        if not os.path.islink(p):
            return p if os.path.exists(p) else None
        t = os.readlink(p)
        p = (rootfs + t) if t.startswith("/") else os.path.normpath(os.path.join(os.path.dirname(p), t))
    return p if os.path.exists(p) else None

# Must exist & be ARM64!
must = [
    "/bin/bash",
    "/lib/ld-linux-aarch64.so.1",
    "/usr/local/sbin/s8-early-mount",
    "/usr/local/bin/s8-osk",
    "/sbin/iw",
    "/sbin/wpa_supplicant",
    "/usr/bin/lspci",
    "/bin/ip",
    "/bin/ping",
    "/bin/busybox",
]
for m in must:
    r = resolve(rootfs + m)
    if not r:
        raise SystemExit(f"MISSING CRITICAL FILE: {m}")
    hdr = subprocess.check_output(["aarch64-linux-gnu-readelf", "-h", r], text=True)
    if "AArch64" not in hdr:
        raise SystemExit(f"NOT AARCH64: {m} -> {r}")
    print(f"  [OK] {m} -> AArch64")

# Check all NEEDED shared libs
libdirs = [f"{rootfs}/usr/lib/aarch64-linux-gnu", f"{rootfs}/usr/lib"]
def find_lib(name):
    for d in libdirs:
        r = resolve(os.path.join(d, name))
        if r:
            return r
    return None

checked = set()
queue = [resolve(rootfs + m) for m in must]
missing = set()
while queue:
    path = queue.pop(0)
    if path in checked:
        continue
    checked.add(path)
    out = subprocess.check_output(["aarch64-linux-gnu-readelf", "-d", path], text=True, stderr=subprocess.DEVNULL)
    for line in out.splitlines():
        if "(NEEDED)" in line:
            lib = line.split("[")[1].split("]")[0]
            if lib.startswith("ld-linux"):
                continue
            f = find_lib(lib)
            if not f:
                missing.add((os.path.basename(path), lib))
            else:
                queue.append(f)

if missing:
    raise SystemExit(f"MISSING LIBS: {missing}")
print(f"[OK] Verified {len(checked)} AArch64 ELFs + all shared libraries!")
PYEOF

echo "=== 4. Repack ramdisk.cpio.xz, uniLoader, boot.img, s8-debian-pass4-wifi.tar ==="
(cd "$ROOTFS" && find . -print0 | cpio --null -o --format=newc 2>/dev/null | xz --check=crc32 -9 -T0 > /root/build/ramdisk.cpio.xz)
ls -lh /root/build/ramdisk.cpio.xz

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
tar --format=ustar -cf /root/build/s8-debian-pass4-wifi.tar boot.img
mkfs.vfat -F 32 /dev/vdb >/dev/null
mount /dev/vdb /mnt/out
cp /root/build/s8-debian-pass4-wifi.tar /mnt/out/
sha256sum /root/build/boot.img /root/build/s8-debian-pass4-wifi.tar > /mnt/out/build_info_pass4.txt
cat /mnt/out/build_info_pass4.txt
sync
cd /
umount /mnt/out
umount /tmp
umount /root/build
echo "=== USRMERGE_FIX_COMPLETE ==="
