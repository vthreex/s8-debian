#!/bin/bash
set -euo pipefail

mkdir -p /root/build /mnt/out
mountpoint -q /root/build || mount /dev/vdc /root/build
mkdir -p /root/build/tmp /root/build/apt-cache /root/build/apt-lists /root/build/deb-wifi
chmod 1777 /root/build/tmp
mountpoint -q /tmp || mount --bind /root/build/tmp /tmp
mountpoint -q /var/cache/apt || mount --bind /root/build/apt-cache /var/cache/apt
mountpoint -q /var/lib/apt/lists || mount --bind /root/build/apt-lists /var/lib/apt/lists
export TMPDIR=/tmp
export DEBIAN_FRONTEND=noninteractive

ROOTFS=/root/build/debian-arm64-rootfs

echo "=== STEP 1: Install BCM4361 firmware & NVRAM + peniscommunicationsinc (pcinc) ==="
mkdir -p /tmp/wifi_payload
tar -xf /dev/vdd -C /tmp/wifi_payload

mkdir -p "$ROOTFS/lib/firmware/brcm"
cp /tmp/wifi_payload/wifi_fw/bcmdhd_sta.bin_b0 "$ROOTFS/lib/firmware/brcm/brcmfmac4361b0-pcie.bin"
cp /tmp/wifi_payload/wifi_fw/bcmdhd_sta.bin_b2 "$ROOTFS/lib/firmware/brcm/brcmfmac4361b2-pcie.bin"
cp /tmp/wifi_payload/wifi_fw/bcmdhd_clm.blob   "$ROOTFS/lib/firmware/brcm/brcmfmac4361b0-pcie.clm_blob"
cp /tmp/wifi_payload/wifi_fw/bcmdhd_clm.blob   "$ROOTFS/lib/firmware/brcm/brcmfmac4361b2-pcie.clm_blob"
sed 's/\r$//' /tmp/wifi_payload/wifi_fw/nvram.txt_r02j_b0 > "$ROOTFS/lib/firmware/brcm/brcmfmac4361b0-pcie.txt"
sed 's/\r$//' /tmp/wifi_payload/wifi_fw/nvram.txt_r02j_b0 > "$ROOTFS/lib/firmware/brcm/brcmfmac4361b2-pcie.txt"
# Also keep Murata fallback NVRAM handy
sed 's/\r$//' /tmp/wifi_payload/wifi_fw/nvram.txt_murata_r033_b0 > "$ROOTFS/lib/firmware/brcm/brcmfmac4361-murata.txt"
ls -lh "$ROOTFS/lib/firmware/brcm/"

mkdir -p "$ROOTFS/usr/local/bin" "$ROOTFS/usr/local/share"
sed 's/\r$//' /tmp/wifi_payload/peniscommunicationsinc > "$ROOTFS/usr/local/bin/peniscommunicationsinc"
chmod 755 "$ROOTFS/usr/local/bin/peniscommunicationsinc"
ln -sf /usr/local/bin/peniscommunicationsinc "$ROOTFS/usr/local/bin/pcinc"

sed 's/\r$//' /tmp/wifi_payload/pcinc-udhcpc.sh > "$ROOTFS/usr/local/share/pcinc-udhcpc.sh"
chmod 755 "$ROOTFS/usr/local/share/pcinc-udhcpc.sh"

echo "=== STEP 2: Download & extract arm64 Wi-Fi packages (iw, wpasupplicant, pciutils, busybox-static, iproute2, ca-certificates) ==="
dpkg --add-architecture arm64
apt-get update -qq

cd /root/build/deb-wifi
rm -f *.deb

# Resolve direct + transitive arm64 library dependencies cleanly
TOP_PKGS="iw:arm64 wpasupplicant:arm64 pciutils:arm64 busybox-static:arm64 iputils-ping:arm64 iproute2:arm64 ca-certificates:arm64"
DEPS=$(apt-cache depends --recurse --no-recommends --no-suggests --no-conflicts --no-breaks --no-replaces --no-enhances $TOP_PKGS \
    | grep "^\w" \
    | grep -vE '^(debconf|systemd|init-system-helpers|adduser|passwd|sensible-utils|ucf|perl|python|bash|dash|coreutils|dpkg|libc-bin|tzdata|openssl$|cdebconf)' \
    | sort -u)

echo "Resolved package list:"
echo "$DEPS" | tr '\n' ' '
echo ""

for pkg in $TOP_PKGS $DEPS; do
    # Skip if already installed in target rootfs dpkg status (except our top packages)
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

echo "Extracting downloaded .debs into $ROOTFS..."
for deb in /root/build/deb-wifi/*.deb; do
    [ -f "$deb" ] || continue
    echo "  + $(basename "$deb")"
    dpkg-deb -x "$deb" "$ROOTFS"
done

# Provide udhcpc, pkill, wget, less, vi symlinks from busybox-static if not already present
if [ -x "$ROOTFS/bin/busybox" ]; then
    for tool in udhcpc pkill wget less vi nc top; do
        if [ ! -e "$ROOTFS/usr/bin/$tool" ] && [ ! -e "$ROOTFS/bin/$tool" ] && [ ! -e "$ROOTFS/sbin/$tool" ] && [ ! -e "$ROOTFS/usr/sbin/$tool" ]; then
            ln -sf /bin/busybox "$ROOTFS/usr/bin/$tool"
        fi
    done
fi

# Generate CA bundle for HTTPS/TLS tools
if [ -d "$ROOTFS/usr/share/ca-certificates" ]; then
    mkdir -p "$ROOTFS/etc/ssl/certs"
    find "$ROOTFS/usr/share/ca-certificates" -name '*.crt' -exec cat {} + > "$ROOTFS/etc/ssl/certs/ca-certificates.crt" 2>/dev/null || true
fi

# Strip bloated docs/man/locales to keep initramfs super lean (<40MB BOOT limit)
rm -rf "$ROOTFS/usr/share/doc" "$ROOTFS/usr/share/man" "$ROOTFS/usr/share/locale" \
       "$ROOTFS/usr/share/info" "$ROOTFS/var/cache/apt" "$ROOTFS/var/lib/apt/lists"

echo "=== STEP 3: Verify arm64 ELF shared library dependencies ==="
python3 - <<'PYEOF'
import os, subprocess

rootfs = "/root/build/debian-arm64-rootfs"
libdirs = [
    f"{rootfs}/lib/aarch64-linux-gnu",
    f"{rootfs}/usr/lib/aarch64-linux-gnu",
    f"{rootfs}/lib",
    f"{rootfs}/usr/lib",
]

def resolve_in_rootfs(p):
    for _ in range(8):
        if not os.path.islink(p):
            return p if os.path.exists(p) else None
        target = os.readlink(p)
        if target.startswith("/"):
            p = rootfs + target
        else:
            p = os.path.normpath(os.path.join(os.path.dirname(p), target))
    return p if os.path.exists(p) else None

def find_lib(name):
    for d in libdirs:
        p = os.path.join(d, name)
        r = resolve_in_rootfs(p)
        if r:
            return r
    return None

bins = [
    f"{rootfs}/sbin/iw",
    f"{rootfs}/usr/sbin/iw",
    f"{rootfs}/sbin/wpa_supplicant",
    f"{rootfs}/usr/sbin/wpa_supplicant",
    f"{rootfs}/usr/bin/lspci",
    f"{rootfs}/bin/ip",
    f"{rootfs}/usr/bin/ip",
    f"{rootfs}/bin/ping",
    f"{rootfs}/usr/bin/ping",
]

missing = set()
checked = set()
queue = []
for b in bins:
    r = resolve_in_rootfs(b)
    if r:
        queue.append(r)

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
            found = find_lib(lib)
            if not found:
                missing.add((os.path.basename(path), lib))
            else:
                queue.append(found)

if missing:
    print("MISSING SHARED LIBS:", missing)
    raise SystemExit(1)
print(f"[OK] All shared libs verified across {len(checked)} ELFs!")
PYEOF

echo "=== STEP 4: Update /init banner to mention pcinc ==="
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
echo "Wi-Fi UI: run 'pcinc' (or 'peniscommunicationsinc')"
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
ls -lh /root/build/ramdisk.cpio.xz

UNILOADER=/root/build/src/uniLoader
cd "$UNILOADER"
cp /root/build/linux-7.3.8/arch/arm64/boot/Image blob/Image
cp /root/build/linux-7.3.8/arch/arm64/boot/dts/exynos/exynos8895-dreamlte.dtb blob/dtb
cp /root/build/ramdisk.cpio.xz blob/ramdisk
make ARCH=aarch64 CROSS_COMPILE=aarch64-linux-gnu- -j8
ls -lh "$UNILOADER/uniLoader"

echo "=== STEP 6: Pack boot.img & s8-debian-pass4-wifi.tar ==="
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
umount /var/lib/apt/lists
umount /var/cache/apt
umount /tmp
umount /root/build
echo "=== PASS4_WIFI_COMPLETE ==="
