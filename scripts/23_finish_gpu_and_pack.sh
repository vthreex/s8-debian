#!/bin/bash
set -euo pipefail

mkdir -p /root/build /mnt/out
e2fsck -fy /dev/vdc || true
mountpoint -q /root/build || mount /dev/vdc /root/build
mkdir -p /root/build/tmp /root/build/apt-cache /root/build/apt-lists /root/build/deb-gpu
chmod 1777 /root/build/tmp
mountpoint -q /tmp || mount --bind /root/build/tmp /tmp
mountpoint -q /var/cache/apt || mount --bind /root/build/apt-cache /var/cache/apt
mountpoint -q /var/lib/apt/lists || mount --bind /root/build/apt-lists /var/lib/apt/lists
export TMPDIR=/tmp
export DEBIAN_FRONTEND=noninteractive

K=/root/build/linux-7.3.8
ROOTFS=/root/build/debian-arm64-rootfs

echo "=== STEP 1: Clean any truncated .o files from restart & link Image + DTB ==="
cd "$K"
python3 - <<'PYEOF'
import os
bad = []
for root, _, files in os.walk("."):
    for fn in files:
        if fn.endswith(".o"):
            p = os.path.join(root, fn)
            try:
                with open(p, "rb") as f:
                    hdr = f.read(4)
                if hdr != b"\x7fELF":
                    bad.append(p)
            except Exception:
                bad.append(p)
print(f"Found {len(bad)} truncated .o files:", bad)
for p in bad:
    os.remove(p)
    # Also remove its parent dir's built-in.a so kbuild rebuilds it cleanly
    bi = os.path.join(os.path.dirname(p), "built-in.a")
    if os.path.exists(bi):
        os.remove(bi)
if bad:
    for top in ("built-in.a", "vmlinux.a", "vmlinux.o"):
        if os.path.exists(top):
            os.remove(top)
PYEOF
make -j8 ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- Image exynos/exynos8895-dreamlte.dtb
ls -lh arch/arm64/boot/Image arch/arm64/boot/dts/exynos/exynos8895-dreamlte.dtb

echo "=== STEP 2: Compile static s8-gpu-info ==="
mkdir -p /tmp/gpu_payload
tar -xf /dev/vdd -C /tmp/gpu_payload
aarch64-linux-gnu-gcc -O2 -static -Wall -Wextra -o "$ROOTFS/usr/local/bin/s8-gpu-info" /tmp/gpu_payload/s8_gpu_info.c
chmod 755 "$ROOTFS/usr/local/bin/s8-gpu-info"

echo "=== STEP 3: Install arm64 apt + gpgv + debian-archive-keyring + wireless-regdb ==="
dpkg --add-architecture arm64
apt-get update -qq

cd /root/build/deb-gpu
rm -f *.deb

TOP_PKGS="apt:arm64 gpgv:arm64 debian-archive-keyring wireless-regdb"
DEPS=$(apt-cache depends --recurse --no-recommends --no-suggests --no-conflicts --no-breaks --no-replaces --no-enhances $TOP_PKGS \
    | grep "^\w" \
    | grep -vE '^(debconf|systemd|init-system-helpers|adduser|passwd|sensible-utils|ucf|perl|python|bash|dash|coreutils|dpkg|libc-bin|tzdata|openssl$|cdebconf|gnupg|gpg$)' \
    | sort -u)

for pkg in $TOP_PKGS $DEPS; do
    base_pkg="${pkg%%:*}"
    case " $TOP_PKGS " in
        *" $pkg "*) ;;
        *)
            if grep -q "^Package: ${base_pkg}$" "$ROOTFS/var/lib/dpkg/status" 2>/dev/null; then
                continue
            fi
            ;;
    esac
    apt-get download "${base_pkg}:arm64" 2>/dev/null || apt-get download "${base_pkg}" 2>/dev/null || echo "[WARN] skipped $pkg"
done

# NEVER extract amd64 packages!
rm -f /root/build/deb-gpu/*_amd64.deb

for deb in /root/build/deb-gpu/*.deb; do
    [ -f "$deb" ] || continue
    echo "  + $(basename "$deb")"
    dpkg-deb -x "$deb" "$ROOTFS"
done

echo "=== STEP 4: Restore Debian 12 usrmerge symlinks & apt directories ==="
for d in bin sbin lib; do
    if [ -d "$ROOTFS/$d" ] && [ ! -L "$ROOTFS/$d" ]; then
        echo "  Merging /$d -> /usr/$d..."
        mkdir -p "$ROOTFS/usr/$d"
        cp -a "$ROOTFS/$d/." "$ROOTFS/usr/$d/"
        rm -rf "$ROOTFS/$d"
        ln -s "usr/$d" "$ROOTFS/$d"
    elif [ ! -e "$ROOTFS/$d" ]; then
        ln -s "usr/$d" "$ROOTFS/$d"
    fi
done
rm -rf "$ROOTFS/usr/lib/x86_64-linux-gnu" "$ROOTFS/lib64" 2>/dev/null || true

if [ -f "$ROOTFS/usr/lib/firmware/regulatory.db-upstream" ] && [ ! -e "$ROOTFS/usr/lib/firmware/regulatory.db" ]; then
    ln -sf regulatory.db-upstream "$ROOTFS/usr/lib/firmware/regulatory.db"
fi
if [ -f "$ROOTFS/usr/lib/firmware/regulatory.db.p7s-upstream" ] && [ ! -e "$ROOTFS/usr/lib/firmware/regulatory.db.p7s" ]; then
    ln -sf regulatory.db.p7s-upstream "$ROOTFS/usr/lib/firmware/regulatory.db.p7s"
fi

mkdir -p "$ROOTFS/var/lib/apt/lists/partial" "$ROOTFS/var/cache/apt/archives/partial" \
         "$ROOTFS/var/log/apt" "$ROOTFS/etc/apt/apt.conf.d"
cat > "$ROOTFS/etc/apt/sources.list" << 'EOF'
deb http://deb.debian.org/debian bookworm main contrib non-free-firmware
EOF
cat > "$ROOTFS/etc/apt/apt.conf.d/99s8-initramfs" << 'EOF'
APT::Sandbox::User "root";
Acquire::Check-Valid-Until "false";
EOF

rm -rf "$ROOTFS/usr/share/doc" "$ROOTFS/usr/share/man" "$ROOTFS/usr/share/locale" \
       "$ROOTFS/usr/share/info"

echo "=== STEP 5: Verify all AArch64 ELFs + shared libraries ==="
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

must = [
    "/bin/bash",
    "/lib/ld-linux-aarch64.so.1",
    "/usr/local/sbin/s8-early-mount",
    "/usr/local/bin/s8-osk",
    "/usr/local/bin/s8-gpu-info",
    "/usr/bin/apt",
    "/usr/bin/apt-get",
    "/usr/bin/gpgv",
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

echo "=== STEP 6: Update /init banner ==="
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

/usr/bin/neofetch 2>/dev/null || true
echo "Controls: VOL+/VOL- or BL+/BL- = OLED BL | BIXBY = AOD reset | POS = TOP/FULL"
echo "Wi-Fi: pcinc  |  GPU: s8-gpu-info  |  3D Demo: apt update && apt install kmscube libgl1-mesa-dri"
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

echo "=== STEP 7: Repack ramdisk.cpio.xz, uniLoader, boot.img, s8-debian-pass5-gpu.tar ==="
(cd "$ROOTFS" && find . -print0 | cpio --null -o --format=newc 2>/dev/null | xz --check=crc32 -9 -T0 > /root/build/ramdisk.cpio.xz)
ls -lh /root/build/ramdisk.cpio.xz

UNILOADER=/root/build/src/uniLoader
cd "$UNILOADER"
cp /root/build/linux-7.3.8/arch/arm64/boot/Image blob/Image
cp /root/build/linux-7.3.8/arch/arm64/boot/dts/exynos/exynos8895-dreamlte.dtb blob/dtb
cp /root/build/ramdisk.cpio.xz blob/ramdisk
make ARCH=aarch64 CROSS_COMPILE=aarch64-linux-gnu- -j8
ls -lh "$UNILOADER/uniLoader"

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
tar --format=ustar -cf /root/build/s8-debian-pass5-gpu.tar boot.img
mkfs.vfat -F 32 /dev/vdb >/dev/null
mount /dev/vdb /mnt/out
cp /root/build/s8-debian-pass5-gpu.tar /mnt/out/
sha256sum /root/build/boot.img /root/build/s8-debian-pass5-gpu.tar > /mnt/out/build_info_pass5.txt
cat /mnt/out/build_info_pass5.txt
sync
cd /
umount /mnt/out
umount /var/lib/apt/lists
umount /var/cache/apt
umount /tmp
umount /root/build
echo "=== PASS5_GPU_COMPLETE ==="
