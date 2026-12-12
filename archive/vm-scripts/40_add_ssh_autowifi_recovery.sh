#!/bin/bash
set -euo pipefail

mkdir -p /root/build /mnt/out /tmp/wifi_in
mountpoint -q /root/build || mount /dev/vdc /root/build
mkdir -p /root/build/tmp /root/build/apt-cache /root/build/apt-lists /root/build/deb-ssh
chmod 1777 /root/build/tmp
mountpoint -q /tmp || mount --bind /root/build/tmp /tmp
mountpoint -q /var/cache/apt || mount --bind /root/build/apt-cache /var/cache/apt
mountpoint -q /var/lib/apt/lists || mount --bind /root/build/apt-lists /var/lib/apt/lists
export TMPDIR=/tmp
export DEBIAN_FRONTEND=noninteractive

ROOTFS=/root/build/debian-arm64-rootfs

echo "=== STEP 1: Install dropbear-bin:arm64 (tiny SSH server) ==="
if [ ! -x "$ROOTFS/usr/sbin/dropbear" ]; then
dpkg --add-architecture arm64
apt-get update -qq

cd /root/build/deb-ssh
rm -f *.deb

TOP_PKGS="dropbear-bin:arm64"
DEPS=$(apt-cache depends --recurse --no-recommends --no-suggests --no-conflicts --no-breaks --no-replaces --no-enhances $TOP_PKGS \
    | grep "^\w" \
    | grep -vE '^(debconf|systemd|init-system-helpers|adduser|passwd|sensible-utils|ucf|perl|python|bash|dash|coreutils|dpkg|libc-bin|tzdata)' \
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

rm -f /root/build/deb-ssh/*_amd64.deb
for deb in /root/build/deb-ssh/*.deb; do
    [ -f "$deb" ] || continue
    echo "  + $(basename "$deb")"
    dpkg-deb -x "$deb" "$ROOTFS"
done
else
    echo "  [OK] dropbear already installed in rootfs, skipping apt download"
fi

echo "=== STEP 2: Restore Debian 12 usrmerge symlinks & strip docs ==="
for d in bin sbin lib; do
    if [ -d "$ROOTFS/$d" ] && [ ! -L "$ROOTFS/$d" ]; then
        mkdir -p "$ROOTFS/usr/$d"
        cp -a "$ROOTFS/$d/." "$ROOTFS/usr/$d/"
        rm -rf "$ROOTFS/$d"
        ln -s "usr/$d" "$ROOTFS/$d"
    elif [ ! -e "$ROOTFS/$d" ]; then
        ln -s "usr/$d" "$ROOTFS/$d"
    fi
done
rm -rf "$ROOTFS/usr/lib/x86_64-linux-gnu" "$ROOTFS/lib64" 2>/dev/null || true
rm -rf "$ROOTFS/usr/share/doc" "$ROOTFS/usr/share/man" "$ROOTFS/usr/share/info" "$ROOTFS/usr/share/locale" 2>/dev/null || true

echo "=== STEP 3: Configure root password ('root'), /etc/shells, /etc/dropbear, and saved Wi-Fi ==="
mkdir -p "$ROOTFS/etc/dropbear" "$ROOTFS/etc/pcinc" "$ROOTFS/dev/pts"

# Set root password to 'root' in /etc/shadow & ensure /etc/shells lists /bin/bash
python3 - <<'PYEOF'
import crypt
from pathlib import Path

rootfs = Path("/root/build/debian-arm64-rootfs")
pw_hash = crypt.crypt("root", crypt.mksalt(crypt.METHOD_SHA512))

shadow = rootfs / "etc/shadow"
if shadow.exists():
    lines = shadow.read_text().splitlines()
    out = []
    found = False
    for ln in lines:
        if ln.startswith("root:"):
            parts = ln.split(":")
            parts[1] = pw_hash
            out.append(":".join(parts))
            found = True
        else:
            out.append(ln)
    if not found:
        out.insert(0, f"root:{pw_hash}:19800:0:99999:7:::")
    shadow.write_text("\n".join(out) + "\n")
else:
    shadow.write_text(f"root:{pw_hash}:19800:0:99999:7:::\n")

passwd = rootfs / "etc/passwd"
if passwd.exists():
    ptxt = passwd.read_text()
    if "root:x:0:0:" not in ptxt:
        ptxt = "root:x:0:0:root:/root:/bin/bash\n" + ptxt
        passwd.write_text(ptxt)
else:
    passwd.write_text("root:x:0:0:root:/root:/bin/bash\n")

shells = rootfs / "etc/shells"
shells.write_text("/bin/sh\n/bin/bash\n/usr/bin/sh\n/usr/bin/bash\n")
print("[OK] Configured root:root + /etc/shells for dropbear SSH login")
PYEOF
chmod 640 "$ROOTFS/etc/shadow"

# Install local Wi-Fi credentials from /dev/vdd (never stored in git!)
if [ -b /dev/vdd ]; then
    mkdir -p /tmp/wifi_in
    tar -xf /dev/vdd -C /tmp/wifi_in
    if [ -f /tmp/wifi_in/saved.tsv ]; then
        cp /tmp/wifi_in/saved.tsv "$ROOTFS/etc/pcinc/saved.tsv"
        chmod 600 "$ROOTFS/etc/pcinc/saved.tsv"
        echo "[OK] Installed local saved Wi-Fi credentials into initramfs /etc/pcinc/saved.tsv"
    fi
fi

echo "=== STEP 4: Verify ALL AArch64 ELFs including dropbear ==="
python3 - <<'PYEOF'
import os, subprocess

rootfs = "/root/build/debian-arm64-rootfs"

def resolve(p):
    seen = 0
    while os.path.islink(p) and seen < 20:
        seen += 1
        t = os.readlink(p)
        p = rootfs + t if t.startswith("/") else os.path.normpath(os.path.join(os.path.dirname(p), t))
    return p if os.path.exists(p) else None

must = [
    "/bin/bash",
    "/usr/sbin/dropbear",
    "/usr/bin/dropbearkey",
    "/usr/bin/apt-get",
    "/usr/bin/gpgv",
    "/usr/local/bin/s8-osk",
    "/usr/local/bin/s8-gpu-info",
    "/usr/local/sbin/s8-early-mount",
    "/usr/local/sbin/s8-vol-down",
    "/sbin/mkfs.ext4",
    "/sbin/e2fsck",
    "/sbin/blockdev",
    "/sbin/switch_root",
    "/usr/sbin/wpa_supplicant",
    "/usr/sbin/iw",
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

echo "=== STEP 5: Update /init with auto-Wi-Fi + auto-SSH (dropbear) + auto-UFS dmesg ==="
cat > "$ROOTFS/init" << 'EOF'
#!/bin/bash
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export HOME=/root
export TERM=linux
export USER=root

/usr/local/sbin/s8-early-mount
mkdir -p /dev/pts /run /tmp /etc/dropbear
mount -t devpts devpts /dev/pts 2>/dev/null || true
chmod 1777 /tmp 2>/dev/null || true
/sbin/ldconfig 2>/dev/null || true
hostname -F /etc/hostname 2>/dev/null || true
ip link set lo up 2>/dev/null || true

# Silence noisy kernel printks
dmesg -n 1 2>/dev/null || true

if [ -c /dev/tty1 ]; then
    exec </dev/tty1 >/dev/tty1 2>&1
elif [ -c /dev/tty0 ]; then
    exec </dev/tty0 >/dev/tty0 2>&1
fi

# Wait up to 3s for UFS USERDATA partition
USERDATA_DEV=""
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
    for uev in /sys/block/sd*/sd*/uevent /sys/block/mmcblk*/mmcblk*p*/uevent; do
        [ -f "$uev" ] || continue
        if grep -qiE '^PARTNAME=(USERDATA|userdata)$' "$uev"; then
            devname=$(awk -F= '/^DEVNAME=/{print $2}' "$uev")
            if [ -b "/dev/$devname" ]; then
                USERDATA_DEV="/dev/$devname"
                break 2
            fi
        fi
    done
    sleep 0.2
done

RESCUE=0
if /usr/local/sbin/s8-vol-down 2>/dev/null; then
    RESCUE=1
fi

# Auto-boot persistent 56GB Debian 12 + KDE Plasma from USERDATA when installed (unless Vol-Down held)
if [ -n "$USERDATA_DEV" ] && [ "$RESCUE" -eq 0 ]; then
    mkdir -p /mnt/userdata
    if mount -t ext4 -o noatime "$USERDATA_DEV" /mnt/userdata 2>/dev/null; then
        if [ -f /mnt/userdata/etc/s8-userdata-ready ] && [ -x /mnt/userdata/sbin/init ]; then
            echo "[s8-init] Booting persistent Debian 12 + KDE Plasma from $USERDATA_DEV..."
            umount /dev/pts 2>/dev/null || true
            mount --move /dev /mnt/userdata/dev 2>/dev/null || true
            mount --move /proc /mnt/userdata/proc 2>/dev/null || true
            mount --move /sys /mnt/userdata/sys 2>/dev/null || true
            exec /sbin/switch_root /mnt/userdata /sbin/init
        fi
        umount /mnt/userdata 2>/dev/null || true
    fi
fi

# Interactive Initramfs / Rescue Shell (with s8-osk + Auto Wi-Fi + Dropbear SSH!)
printf '\033[9;0]\033[14;0]\033[2J\033[3;43r\033[3;1H'
stty rows 41 cols 90 2>/dev/null || true

/usr/local/bin/s8-osk >/tmp/osk.log 2>&1 &
sleep 1

# Auto-connect saved Wi-Fi and start dropbear SSH in background so console is instant
(
    for _ in 1 2 3 4 5 6 7 8 9 10 11 12; do
        [ -d /sys/class/net/wlan0 ] && break
        sleep 0.5
    done
    if [ -d /sys/class/net/wlan0 ] && [ -s /etc/pcinc/saved.tsv ]; then
        IFS=$'\t' read -r SSID PSK < /etc/pcinc/saved.tsv || true
        if [ -n "${SSID:-}" ]; then
            ip link set wlan0 up 2>/dev/null || true
            sleep 1
            # Match exact SSID or fallback to any SSID sharing the prefix (e.g. MyWiFi_*)
            FOUND_SSID=""
            SCAN_OUT=$(iw dev wlan0 scan 2>/dev/null | awk -F'SSID: ' '/SSID: /{print $2}')
            if printf '%s\n' "$SCAN_OUT" | grep -Fxq "$SSID"; then
                FOUND_SSID="$SSID"
            else
                PREFIX="${SSID%%_*}"
                FOUND_SSID=$(printf '%s\n' "$SCAN_OUT" | grep -i "^${PREFIX}" | head -n1 || true)
            fi
            USE_SSID="${FOUND_SSID:-$SSID}"
            mkdir -p /run/wpa_supplicant
            cat > /run/pcinc-wpa.conf <<WPAEOF
ctrl_interface=/run/wpa_supplicant
network={
    ssid="$USE_SSID"
    psk="$PSK"
}
WPAEOF
            killall wpa_supplicant 2>/dev/null || true
            wpa_supplicant -B -i wlan0 -c /run/pcinc-wpa.conf >/tmp/wpa.log 2>&1 || true
            for _ in 1 2 3 4 5 6 7 8 9 10 11 12; do
                if iw dev wlan0 link 2>/dev/null | grep -q "Connected to"; then
                    break
                fi
                sleep 1
            done
            udhcpc -i wlan0 -n -q -t 8 -s /usr/local/share/pcinc-udhcpc.sh >/tmp/udhcpc.log 2>&1 || true
            /usr/sbin/dropbear -R -E -p 22 >/tmp/dropbear.log 2>&1 || true
            MYIP=$(ip -4 -o addr show dev wlan0 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -n1)
            if [ -n "$MYIP" ]; then
                printf '\n\033[1;32m[+] Wi-Fi (%s) + SSH READY:  ssh root@%s  (pass: root)\033[0m\n' "$USE_SSID" "$MYIP" > /dev/tty1
            else
                printf '\n\033[1;33m[!] Auto Wi-Fi (%s) did not get IP (check /tmp/wpa.log or run pcinc)\033[0m\n' "$USE_SSID" > /dev/tty1
            fi
        fi
    fi
) &

/usr/bin/neofetch 2>/dev/null || true
if [ "$RESCUE" -eq 1 ]; then
    echo "[RESCUE] Volume Down held - booted into initramfs rescue shell."
fi
if [ -n "$USERDATA_DEV" ]; then
    U_SZ=$(blockdev --getsize64 "$USERDATA_DEV" 2>/dev/null || echo 0)
    U_GB=$(( U_SZ / 1024 / 1024 / 1024 ))
    echo "[+] UFS USERDATA ready: $USERDATA_DEV (${U_GB} GiB)"
else
    echo "[!] UFS USERDATA not detected yet. Last UFS dmesg:"
    dmesg | grep -iE 'ufs|scsi' | tail -n 8 || true
fi
echo "Wi-Fi auto-connecting + SSH starting... (IP will appear above in ~5s, pass: root)"
echo "Commands: pcinc  |  s8-gpu-info  |  s8-install-userdata"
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
bash -n "$ROOTFS/init"

echo "=== STEP 6: Repack ramdisk.cpio.xz, uniLoader, recovery.img, s8-debian-pass6g-ssh-recovery.tar ==="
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
out_rec_img    = "/root/build/recovery.img"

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

rec_img = pad(hdr) + pad(kernel) + pad(ramdisk) + pad(dt) + b"SEANDROIDENFORCE"
with open(out_rec_img, "wb") as f:
    f.write(rec_img)

print(f"Packed {out_rec_img}: {len(rec_img)} bytes ({len(rec_img)/1048576:.2f} MiB)")
if len(rec_img) > 48000000:
    raise SystemExit("ERROR: exceeds 46MB RECOVERY limit!")
PYEOF

cd /root/build
tar --format=ustar -cf /root/build/s8-debian-pass6g-ssh-recovery.tar recovery.img
mkfs.vfat -F 32 /dev/vdb >/dev/null
mount /dev/vdb /mnt/out
cp /root/build/s8-debian-pass6g-ssh-recovery.tar /mnt/out/
sha256sum /root/build/recovery.img /root/build/s8-debian-pass6g-ssh-recovery.tar > /mnt/out/build_info_pass6g.txt
cat /mnt/out/build_info_pass6g.txt

cd /
umount /mnt/out
umount /var/lib/apt/lists
umount /var/cache/apt
umount /tmp
umount /root/build
echo "=== PASS 6G SSH+AUTOWIFI RECOVERY COMPLETE ==="
