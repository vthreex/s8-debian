#!/bin/bash
set -euo pipefail

mkdir -p /root/build /mnt/out /tmp/p6_payload
e2fsck -fy /dev/vdc || true
mountpoint -q /root/build || mount /dev/vdc /root/build
mkdir -p /root/build/tmp /root/build/apt-cache /root/build/apt-lists /root/build/deb-ufs
chmod 1777 /root/build/tmp
mountpoint -q /tmp || mount --bind /root/build/tmp /tmp
mountpoint -q /var/cache/apt || mount --bind /root/build/apt-cache /var/cache/apt
mountpoint -q /var/lib/apt/lists || mount --bind /root/build/apt-lists /var/lib/apt/lists
export TMPDIR=/tmp
export DEBIAN_FRONTEND=noninteractive

K=/root/build/linux-7.3.8
ROOTFS=/root/build/debian-arm64-rootfs

echo "=== STEP 1: Unpack Pass 6 payload from /dev/vdd ==="
mkdir -p /tmp/p6_payload
tar -xf /dev/vdd -C /tmp/p6_payload
ls -la /tmp/p6_payload

echo "=== STEP 2: Patch Exynos 8895 UFS PHY + Host Driver + DTS ==="
cp /tmp/p6_payload/phy-exynos8895-ufs.c "$K/drivers/phy/samsung/phy-exynos8895-ufs.c"

python3 - <<'PYEOF'
from pathlib import Path

K = Path("/root/build/linux-7.3.8")

# 2a. drivers/phy/samsung/phy-samsung-ufs.h
p = K / "drivers/phy/samsung/phy-samsung-ufs.h"
txt = p.read_text()
if "exynos8895_ufs_phy" not in txt:
    target = "extern const struct samsung_ufs_phy_drvdata exynos7_ufs_phy;"
    assert target in txt, "exynos7_ufs_phy decl not found"
    txt = txt.replace(target, target + "\nextern const struct samsung_ufs_phy_drvdata exynos8895_ufs_phy;", 1)
    p.write_text(txt)
    print("  [PATCH] phy-samsung-ufs.h")

# 2b. drivers/phy/samsung/phy-samsung-ufs.c
p = K / "drivers/phy/samsung/phy-samsung-ufs.c"
txt = p.read_text()
if "samsung,exynos8895-ufs-phy" not in txt:
    target = '\t\t.compatible = "samsung,exynos7-ufs-phy",\n\t\t.data = &exynos7_ufs_phy,\n\t}, {'
    assert target in txt, "exynos7-ufs-phy match not found"
    ins = (
        '\t\t.compatible = "samsung,exynos7-ufs-phy",\n'
        '\t\t.data = &exynos7_ufs_phy,\n'
        '\t}, {\n'
        '\t\t.compatible = "samsung,exynos8895-ufs-phy",\n'
        '\t\t.data = &exynos8895_ufs_phy,\n'
        '\t}, {'
    )
    txt = txt.replace(target, ins, 1)
    p.write_text(txt)
    print("  [PATCH] phy-samsung-ufs.c")

# 2c. drivers/phy/samsung/Makefile
p = K / "drivers/phy/samsung/Makefile"
txt = p.read_text()
if "phy-exynos8895-ufs.o" not in txt:
    target = "phy-exynos7-ufs.o"
    assert target in txt, "phy-exynos7-ufs.o not found in Makefile"
    txt = txt.replace(target, target + " phy-exynos8895-ufs.o", 1)
    p.write_text(txt)
    print("  [PATCH] drivers/phy/samsung/Makefile")

# 2d. drivers/ufs/host/ufs-exynos.c
p = K / "drivers/ufs/host/ufs-exynos.c"
txt = p.read_text()
if "samsung,exynos8895-ufs" not in txt:
    target = "static const struct of_device_id exynos_ufs_of_match[] = {"
    assert target in txt, "exynos_ufs_of_match not found"
    add_drvs = """
#define UFS_EXYNOS8895_SHARABLE		(BIT(8) | BIT(9))

static struct exynos_ufs_uic_attr exynos8895_uic_attr = {
	.tx_trailingclks		= 0x10,
	.tx_dif_p_nsec			= 3000000,	/* unit: ns */
	.tx_dif_n_nsec			= 1000000,	/* unit: ns */
	.tx_high_z_cnt_nsec		= 20000,	/* unit: ns */
	.tx_base_unit_nsec		= 100000,	/* unit: ns */
	.tx_gran_unit_nsec		= 4000,		/* unit: ns */
	.tx_sleep_cnt			= 1000,		/* unit: ns */
	.tx_min_activatetime		= 0xa,
	.rx_filler_enable		= 0x2,
	.rx_dif_p_nsec			= 1000000,	/* unit: ns */
	.rx_hibern8_wait_nsec		= 4000000,	/* unit: ns */
	.rx_base_unit_nsec		= 100000,	/* unit: ns */
	.rx_gran_unit_nsec		= 4000,		/* unit: ns */
	.rx_sleep_cnt			= 1280,		/* unit: ns */
	.rx_stall_cnt			= 320,		/* unit: ns */
	.rx_hs_g1_sync_len_cap		= SYNC_LEN_COARSE(0xf),
	.rx_hs_g2_sync_len_cap		= SYNC_LEN_COARSE(0xf),
	.rx_hs_g3_sync_len_cap		= SYNC_LEN_COARSE(0xf),
	.rx_hs_g1_prep_sync_len_cap	= PREP_LEN(0xf),
	.rx_hs_g2_prep_sync_len_cap	= PREP_LEN(0xf),
	.rx_hs_g3_prep_sync_len_cap	= PREP_LEN(0xf),
	.pa_dbg_clk_period_off		= PA_DBG_CLK_PERIOD,
	.pa_dbg_opt_suite1_val		= 0x2e820183,
	.pa_dbg_opt_suite1_off		= PA_DBG_OPTION_SUITE,
};

static const struct exynos_ufs_drv_data exynos8895_ufs_drvs = {
	.uic_attr		= &exynos8895_uic_attr,
	.quirks			= UFSHCD_QUIRK_PRDT_BYTE_GRAN |
				  UFSHCI_QUIRK_BROKEN_REQ_LIST_CLR |
				  UFSHCI_QUIRK_BROKEN_HCE |
				  UFSHCI_QUIRK_SKIP_RESET_INTR_AGGR |
				  UFSHCD_QUIRK_BROKEN_OCS_FATAL_ERROR |
				  UFSHCI_QUIRK_SKIP_MANUAL_WB_FLUSH_CTRL |
				  UFSHCD_QUIRK_SKIP_DEF_UNIPRO_TIMEOUT_SETTING,
	.opts			= EXYNOS_UFS_OPT_HAS_APB_CLK_CTRL |
				  EXYNOS_UFS_OPT_BROKEN_AUTO_CLK_CTRL |
				  EXYNOS_UFS_OPT_BROKEN_RX_SEL_IDX |
				  EXYNOS_UFS_OPT_SKIP_CONNECTION_ESTAB |
				  EXYNOS_UFS_OPT_USE_SW_HIBERN8_TIMER,
	.iocc_mask		= UFS_EXYNOS8895_SHARABLE,
	.pre_link		= exynos7_ufs_pre_link,
	.post_link		= exynos7_ufs_post_link,
	.pre_pwr_change		= exynos7_ufs_pre_pwr_change,
	.post_pwr_change	= exynos7_ufs_post_pwr_change,
};

"""
    txt = txt.replace(target, add_drvs + target + '\n\t{ .compatible = "samsung,exynos8895-ufs",\n\t  .data\t      = &exynos8895_ufs_drvs },', 1)
    p.write_text(txt)
    print("  [PATCH] drivers/ufs/host/ufs-exynos.c")

# 2e. arch/arm64/boot/dts/exynos/exynos8895.dtsi
p = K / "arch/arm64/boot/dts/exynos/exynos8895.dtsi"
txt = p.read_text()
if "ufs_phy: phy@11124000" not in txt:
    anchor = "\t\tpinctrl_fsys0: pinctrl@11050000 {"
    assert anchor in txt, "pinctrl_fsys0 anchor not found in exynos8895.dtsi"
    ufs_nodes = """\t\tufs_phy: phy@11124000 {
\t\t\tcompatible = "samsung,exynos8895-ufs-phy";
\t\t\treg = <0x11124000 0x800>;
\t\t\treg-names = "phy-pma";
\t\t\tsamsung,pmu-syscon = <&pmu_system_controller 0x724>;
\t\t\t#phy-cells = <0>;
\t\t\tclocks = <&oscclk>;
\t\t\tclock-names = "ref_clk";
\t\t\tstatus = "disabled";
\t\t};

\t\tufs: ufs@11120000 {
\t\t\tcompatible = "samsung,exynos8895-ufs";
\t\t\treg = <0x11120000 0x200>,
\t\t\t      <0x11121100 0x200>,
\t\t\t      <0x11110000 0x8000>,
\t\t\t      <0x11130000 0x100>;
\t\t\treg-names = "hci", "vs_hci", "unipro", "ufsp";
\t\t\tinterrupts = <GIC_SPI 334 IRQ_TYPE_LEVEL_HIGH>;
\t\t\tclocks = <&cmu_fsys0 CLK_GOUT_FSYS0_UFS_EMBD_I_ACLK>,
\t\t\t\t <&cmu_fsys0 CLK_GOUT_FSYS0_UFS_EMBD_I_CLK_UNIPRO>;
\t\t\tclock-names = "core_clk", "sclk_unipro_main";
\t\t\tfreq-table-hz = <0 0>, <0 0>;
\t\t\tpinctrl-names = "default";
\t\t\tpinctrl-0 = <&ufs_rst_n &ufs_refclk_out>;
\t\t\tphys = <&ufs_phy>;
\t\t\tphy-names = "ufs-phy";
\t\t\tsamsung,sysreg = <&syscon_fsys0 0x700>;
\t\t\tdma-coherent;
\t\t\tstatus = "disabled";
\t\t};

"""
    txt = txt.replace(anchor, ufs_nodes + anchor, 1)
    p.write_text(txt)
    print("  [PATCH] exynos8895.dtsi")

# 2f. arch/arm64/boot/dts/exynos/exynos8895-dreamlte.dts
p = K / "arch/arm64/boot/dts/exynos/exynos8895-dreamlte.dts"
txt = p.read_text()
if "&ufs_phy" not in txt:
    txt = txt.rstrip() + """

&ufs_phy {
\tstatus = "okay";
};

&ufs {
\tvcc-supply = <&reg_placeholder>;
\tstatus = "okay";
};
"""
    p.write_text(txt)
    print("  [PATCH] exynos8895-dreamlte.dts")
PYEOF

echo "=== STEP 3: Minimal incremental Kconfig update (UFS + SCSI SD + AUTOFS only) ==="
cd "$K"
./scripts/config \
    --enable SCSI \
    --enable BLK_DEV_SD \
    --enable SCSI_UFSHCD \
    --enable SCSI_UFSHCD_PLATFORM \
    --enable SCSI_UFS_EXYNOS \
    --enable PHY_SAMSUNG_UFS \
    --enable AUTOFS_FS

make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- olddefconfig

echo "=== Verifying UFS/AUTOFS symbols ==="
grep -E "^CONFIG_(SCSI|BLK_DEV_SD|SCSI_UFSHCD|SCSI_UFSHCD_PLATFORM|SCSI_UFS_EXYNOS|PHY_SAMSUNG_UFS|AUTOFS_FS)=" .config

echo "=== STEP 4: Fast incremental kernel build ==="
date
make -j8 ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- Image exynos/exynos8895-dreamlte.dtb
date
ls -lh arch/arm64/boot/Image arch/arm64/boot/dts/exynos/exynos8895-dreamlte.dtb

echo "=== STEP 5: Compile static s8-vol-down & install s8-install-userdata ==="
aarch64-linux-gnu-gcc -O2 -static -Wall -Wextra -o "$ROOTFS/usr/local/sbin/s8-vol-down" /tmp/p6_payload/s8_vol_down.c
chmod 755 "$ROOTFS/usr/local/sbin/s8-vol-down"
cp /tmp/p6_payload/s8-install-userdata "$ROOTFS/usr/local/sbin/s8-install-userdata"
chmod 755 "$ROOTFS/usr/local/sbin/s8-install-userdata"
bash -n "$ROOTFS/usr/local/sbin/s8-install-userdata"

echo "=== STEP 6: Install e2fsprogs:arm64 (mkfs.ext4, e2fsck) ==="
dpkg --add-architecture arm64
apt-get update -qq

cd /root/build/deb-ufs
rm -f *.deb

TOP_PKGS="e2fsprogs:arm64"
DEPS=$(apt-cache depends --recurse --no-recommends --no-suggests --no-conflicts --no-breaks --no-replaces --no-enhances $TOP_PKGS \
    | grep "^\w" \
    | grep -vE '^(debconf|systemd|init-system-helpers|adduser|passwd|sensible-utils|ucf|perl|python|bash|dash|coreutils|dpkg|libc-bin|tzdata|cron|logsave)' \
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
rm -f /root/build/deb-ufs/*_amd64.deb

for deb in /root/build/deb-ufs/*.deb; do
    [ -f "$deb" ] || continue
    echo "  + $(basename "$deb")"
    dpkg-deb -x "$deb" "$ROOTFS"
done

echo "=== STEP 7: Restore Debian 12 usrmerge symlinks & strip docs ==="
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
rm -rf "$ROOTFS/usr/share/doc" "$ROOTFS/usr/share/man" "$ROOTFS/usr/share/info" "$ROOTFS/usr/share/locale" 2>/dev/null || true

echo "=== STEP 8: Verify ALL AArch64 ELFs + transitive NEEDED libs ==="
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

echo "=== STEP 9: Install smart auto-switch_root /init ==="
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

# Silence noisy kernel printks
dmesg -n 1 2>/dev/null || true

if [ -c /dev/tty1 ]; then
    exec </dev/tty1 >/dev/tty1 2>&1
elif [ -c /dev/tty0 ]; then
    exec </dev/tty0 >/dev/tty0 2>&1
fi

# Wait up to 3s for UFS USERDATA partition to register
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
            mount --move /dev /mnt/userdata/dev 2>/dev/null || true
            mount --move /proc /mnt/userdata/proc 2>/dev/null || true
            mount --move /sys /mnt/userdata/sys 2>/dev/null || true
            exec /sbin/switch_root /mnt/userdata /sbin/init
        fi
        umount /mnt/userdata 2>/dev/null || true
    fi
fi

# Interactive Initramfs / Rescue Shell (with s8-osk)
printf '\033[9;0]\033[14;0]\033[2J\033[3;43r\033[3;1H'
stty rows 41 cols 90 2>/dev/null || true

/usr/local/bin/s8-osk >/tmp/osk.log 2>&1 &
sleep 1

/usr/bin/neofetch 2>/dev/null || true
if [ "$RESCUE" -eq 1 ]; then
    echo "[RESCUE] Volume Down held - booted into initramfs rescue shell."
fi
if [ -n "$USERDATA_DEV" ]; then
    U_SZ=$(blockdev --getsize64 "$USERDATA_DEV" 2>/dev/null || echo 0)
    U_GB=$(( U_SZ / 1024 / 1024 / 1024 ))
    echo "[+] UFS USERDATA ready: $USERDATA_DEV (${U_GB} GiB)"
else
    echo "[!] UFS USERDATA not detected yet (check: dmesg | grep -iE 'ufs|scsi')"
fi
echo "Controls: VOL+/VOL- or BL+/BL- = OLED BL | BIXBY = AOD reset | POS = TOP/FULL"
echo "Wi-Fi: pcinc  |  GPU: s8-gpu-info  |  Install 56GB KDE Plasma: s8-install-userdata"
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

echo "=== STEP 10: Repack ramdisk.cpio.xz, uniLoader, boot.img, s8-debian-pass6-userdata-kde.tar ==="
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
tar --format=ustar -cf /root/build/s8-debian-pass6-userdata-kde.tar boot.img
mkfs.vfat -F 32 /dev/vdb >/dev/null
mount /dev/vdb /mnt/out
cp /root/build/s8-debian-pass6-userdata-kde.tar /mnt/out/
sha256sum /root/build/boot.img /root/build/s8-debian-pass6-userdata-kde.tar > /mnt/out/build_info_pass6.txt
cat /mnt/out/build_info_pass6.txt

cd /
umount /mnt/out
umount /var/lib/apt/lists
umount /var/cache/apt
umount /tmp
umount /root/build
echo "=== PASS 6 BUILD COMPLETE ==="
