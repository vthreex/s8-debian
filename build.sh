#!/bin/bash
# build.sh: build Debian 12 (arm64) + mainline Linux for the Galaxy S8 (dreamlte)
# on any x86_64/arm64 Linux box and produce Odin-flashable AP tarballs.
#
#   ./build.sh            # everything: fetch -> kernel -> rootfs -> initramfs -> uniloader -> images
#   ./build.sh kernel     # just one stage (fetch kernel uniloader rootfs initramfs images clean distclean)
#
# Env overrides: BUILD_DIR, OUT_DIR, JOBS, CROSS_COMPILE, plus anything in versions.env.
# Device secrets (never committed): S8_ROOT_PASSWORD (default "root"), S8_SSH_AUTHORIZED_KEYS (file),
# S8_WIFI_SAVED (SSID<TAB>PSK file, default secrets/saved.tsv) for auto Wi-Fi + SSH at boot.
set -euo pipefail

TOP=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=versions.env
. "$TOP/versions.env"

BUILD_DIR=${BUILD_DIR:-$TOP/build}
OUT_DIR=${OUT_DIR:-$TOP/out}
DL_DIR=${DL_DIR:-$BUILD_DIR/downloads}
JOBS=${JOBS:-$(nproc)}
CROSS_COMPILE=${CROSS_COMPILE:-aarch64-linux-gnu-}

KSRC=$BUILD_DIR/linux-$KERNEL_VERSION
ULSRC=$BUILD_DIR/uniLoader
ROOTFS=$BUILD_DIR/rootfs
RAMDISK=$BUILD_DIR/ramdisk.cpio.xz
KIMAGE=$KSRC/arch/arm64/boot/Image
KDTB=$KSRC/arch/arm64/boot/dts/exynos/exynos8895-dreamlte.dtb

log() { printf '\033[1;36m==>\033[0m %s\n' "$*"; }
die() { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }

need_root() {
    [ "$(id -u)" -eq 0 ] || die "the '$1' stage needs root (mmdebstrap + device nodes in the rootfs). Re-run with sudo."
}

check_tools() {
    local missing=()
    for t in "${CROSS_COMPILE}gcc" make bc bison flex python3 git curl sha256sum cpio xz tar patch; do
        command -v "$t" >/dev/null 2>&1 || missing+=("$t")
    done
    if [ "${#missing[@]}" -ne 0 ]; then
        die "missing tools: ${missing[*]}
On Debian/Ubuntu: sudo apt install gcc-aarch64-linux-gnu build-essential bc bison flex libssl-dev \\
    python3 git curl cpio xz-utils patch mmdebstrap qemu-user-static binfmt-support debian-archive-keyring"
    fi
}

check_rootfs_tools() {
    command -v mmdebstrap >/dev/null 2>&1 || die "mmdebstrap not found (apt install mmdebstrap)"
    case "$(uname -m)" in
        aarch64|arm64) ;;
        *)
            if [ ! -e /proc/sys/fs/binfmt_misc/qemu-aarch64 ]; then
                die "no qemu-aarch64 binfmt handler registered.
Install qemu-user-static + binfmt-support, or register it manually:
  sudo mount -t binfmt_misc binfmt_misc /proc/sys/fs/binfmt_misc
  sudo update-binfmts --enable qemu-aarch64   # or: cat /usr/lib/binfmt.d/qemu-aarch64.conf > /proc/sys/fs/binfmt_misc/register"
            fi
            ;;
    esac
}

# ---------------------------------------------------------------- fetch
stage_fetch() {
    mkdir -p "$DL_DIR"
    local tarball=$DL_DIR/linux-$KERNEL_VERSION.tar.xz
    if [ ! -f "$tarball" ]; then
        log "Downloading Linux $KERNEL_VERSION"
        curl -fL --retry 3 -o "$tarball.part" "$KERNEL_URL"
        mv "$tarball.part" "$tarball"
    fi
    log "Verifying Linux tarball checksum"
    echo "$KERNEL_SHA256  $tarball" | sha256sum -c --quiet - || die "kernel tarball checksum mismatch"

    local ulcache=$DL_DIR/uniLoader.git
    if [ ! -d "$ulcache" ]; then
        log "Cloning uniLoader"
        git clone --bare --quiet "$UNILOADER_REPO" "$ulcache"
    fi
    if ! git -C "$ulcache" cat-file -e "$UNILOADER_REF^{commit}" 2>/dev/null; then
        log "Fetching uniLoader $UNILOADER_REF"
        git -C "$ulcache" fetch --quiet origin '+refs/heads/*:refs/heads/*'
    fi
}

# ---------------------------------------------------------------- kernel
stage_kernel() {
    stage_fetch
    if [ ! -f "$KSRC/.s8-patched" ]; then
        log "Extracting Linux $KERNEL_VERSION and applying patches/linux"
        rm -rf "$KSRC"
        tar -xJf "$DL_DIR/linux-$KERNEL_VERSION.tar.xz" -C "$BUILD_DIR"
        for p in "$TOP"/patches/linux/*.patch; do
            echo "  applying $(basename "$p")"
            patch -d "$KSRC" -p1 --quiet --forward < "$p"
        done
        touch "$KSRC/.s8-patched"
    fi
    cp "$TOP/kernel/dreamlte_defconfig" "$KSRC/arch/arm64/configs/dreamlte_defconfig"

    log "Configuring kernel (dreamlte_defconfig)"
    make -C "$KSRC" -s ARCH=arm64 CROSS_COMPILE="$CROSS_COMPILE" dreamlte_defconfig

    log "Building Image + exynos8895-dreamlte.dtb (-j$JOBS)"
    make -C "$KSRC" ARCH=arm64 CROSS_COMPILE="$CROSS_COMPILE" -j"$JOBS" \
        Image exynos/exynos8895-dreamlte.dtb
    ls -l "$KIMAGE" "$KDTB"
}

# ---------------------------------------------------------------- rootfs
pkg_list() { sed -e 's/#.*//' -e 's/[[:space:]]//g' -e '/^$/d' "$TOP/rootfs/packages.txt" | paste -sd, -; }

stage_rootfs() {
    need_root rootfs
    check_rootfs_tools
    log "Bootstrapping Debian $DEBIAN_SUITE arm64 rootfs"
    rm -rf "$ROOTFS"
    local keyring=()
    # Non-Debian hosts (Ubuntu, Fedora, ...) don't trust Debian's archive keys by default.
    if [ -f /usr/share/keyrings/debian-archive-keyring.gpg ]; then
        keyring=(--keyring=/usr/share/keyrings/debian-archive-keyring.gpg)
    fi
    mmdebstrap \
        "${keyring[@]}" \
        --arch=arm64 \
        --variant=minbase \
        --aptopt='APT::Install-Recommends "false"' \
        --hook-dir=/usr/share/mmdebstrap/hooks/merged-usr \
        --include="$(pkg_list)" \
        --dpkgopt='path-exclude=/usr/share/doc/*' \
        --dpkgopt='path-exclude=/usr/share/man/*' \
        --dpkgopt='path-exclude=/usr/share/info/*' \
        --dpkgopt='path-exclude=/usr/share/locale/*' \
        "$DEBIAN_SUITE" "$ROOTFS" "$DEBIAN_MIRROR"

    log "Installing overlay (init, hostname, apt config, neofetch config)"
    cp -a "$TOP/rootfs/overlay/." "$ROOTFS/"
    chmod 755 "$ROOTFS/init"
    mkdir -p "$ROOTFS"/{proc,sys,dev,run,tmp,mnt/sd,root} \
             "$ROOTFS/var/lib/apt/lists/partial" "$ROOTFS/var/cache/apt/archives/partial" "$ROOTFS/var/log/apt"
    chmod 1777 "$ROOTFS/tmp"

    log "Cross-compiling static S8 tools"
    local cc="${CROSS_COMPILE}gcc"
    mkdir -p "$ROOTFS/usr/local/bin" "$ROOTFS/usr/local/sbin" "$ROOTFS/usr/local/share"
    $cc -O2 -static -Wall            -o "$ROOTFS/usr/local/sbin/s8-early-mount" "$TOP/src/s8_early_mount.c"
    $cc -O2 -static -Wall -Wextra    -o "$ROOTFS/usr/local/bin/s8-osk"          "$TOP/src/s8_osk.c"
    $cc -O2 -static -Wall -Wextra    -o "$ROOTFS/usr/local/bin/s8-gpu-info"     "$TOP/src/s8_gpu_info.c"
    $cc -O2 -static -Wall -Wextra    -o "$ROOTFS/usr/local/sbin/s8-vol-down"    "$TOP/src/s8_vol_down.c"

    log "Installing scripts (pcinc, neofetch, s8-install-userdata)"
    sed 's/\r$//' "$TOP/src/peniscommunicationsinc" > "$ROOTFS/usr/local/bin/peniscommunicationsinc"
    ln -sf /usr/local/bin/peniscommunicationsinc "$ROOTFS/usr/local/bin/pcinc"
    sed 's/\r$//' "$TOP/src/pcinc-udhcpc.sh"        > "$ROOTFS/usr/local/share/pcinc-udhcpc.sh"
    sed 's/\r$//' "$TOP/src/neofetch"               > "$ROOTFS/usr/bin/neofetch"
    sed 's/\r$//' "$TOP/src/s8-install-userdata"    > "$ROOTFS/usr/local/sbin/s8-install-userdata"
    sed 's/\r$//' "$TOP/src/s8-forbrokendisplayphones" > "$ROOTFS/usr/local/bin/s8-forbrokendisplayphones"
    chmod 755 "$ROOTFS/usr/local/bin/peniscommunicationsinc" "$ROOTFS/usr/local/share/pcinc-udhcpc.sh" \
              "$ROOTFS/usr/bin/neofetch" "$ROOTFS/usr/local/sbin/s8-install-userdata" \
              "$ROOTFS/usr/local/bin/s8-forbrokendisplayphones"

    log "Installing BCM4361 Wi-Fi firmware"
    local fw=$ROOTFS/usr/lib/firmware/brcm src=$TOP/src/wifi_fw
    mkdir -p "$fw"
    cp "$src/bcmdhd_sta.bin_b0" "$fw/brcmfmac4361b0-pcie.bin"
    cp "$src/bcmdhd_sta.bin_b2" "$fw/brcmfmac4361b2-pcie.bin"
    cp "$src/bcmdhd_clm.blob"   "$fw/brcmfmac4361b0-pcie.clm_blob"
    cp "$src/bcmdhd_clm.blob"   "$fw/brcmfmac4361b2-pcie.clm_blob"
    sed 's/\r$//' "$src/nvram.txt_r02j_b0"         > "$fw/brcmfmac4361b0-pcie.txt"
    sed 's/\r$//' "$src/nvram.txt_r02j_b0"         > "$fw/brcmfmac4361b2-pcie.txt"
    sed 's/\r$//' "$src/nvram.txt_murata_r033_b0"  > "$fw/brcmfmac4361-murata.txt"

    log "Configuring root login + dropbear SSH"
    mkdir -p "$ROOTFS/etc/dropbear" "$ROOTFS/etc/pcinc" "$ROOTFS/root/.ssh"
    chmod 700 "$ROOTFS/root/.ssh"
    if [ "${S8_ROOT_PASSWORD:-root}" = root ]; then
        printf '\033[1;33mWARNING:\033[0m root password is "root" and dropbear starts on Wi-Fi. Set S8_ROOT_PASSWORD (and/or S8_SSH_AUTHORIZED_KEYS) for anything but your home network.\n' >&2
    fi
    echo "root:${S8_ROOT_PASSWORD:-root}" | chroot "$ROOTFS" /usr/sbin/chpasswd
    if [ -n "${S8_SSH_AUTHORIZED_KEYS:-}" ]; then
        install -m 600 "$S8_SSH_AUTHORIZED_KEYS" "$ROOTFS/root/.ssh/authorized_keys"
    fi
    # Saved Wi-Fi for auto-connect (SSID<TAB>PSK). Never committed: secrets/ is gitignored.
    local wifi=${S8_WIFI_SAVED:-$TOP/secrets/saved.tsv}
    if [ -f "$wifi" ]; then
        install -m 600 "$wifi" "$ROOTFS/etc/pcinc/saved.tsv"
        log "Baked saved Wi-Fi from $wifi into the initramfs"
    fi

    # busybox applets the scripts expect that Debian minbase doesn't ship
    for tool in udhcpc pkill killall wget less vi nc top; do
        if [ ! -e "$ROOTFS/usr/bin/$tool" ] && [ ! -e "$ROOTFS/usr/sbin/$tool" ]; then
            ln -sf /usr/bin/busybox "$ROOTFS/usr/bin/$tool"
        fi
    done

    log "Trimming rootfs for the 40 MiB boot partition"
    rm -rf "$ROOTFS/usr/lib/aarch64-linux-gnu/gconv" \
           "$ROOTFS"/usr/share/{i18n,locale,doc,man,info,zoneinfo} \
           "$ROOTFS"/var/cache/apt/*.bin "$ROOTFS"/var/cache/apt/archives/*.deb \
           "$ROOTFS"/var/lib/apt/lists/*_* "$ROOTFS"/var/log/*.log \
           "$ROOTFS/usr/include"
    du -sh "$ROOTFS"
}

# ---------------------------------------------------------------- initramfs
stage_initramfs() {
    need_root initramfs
    [ -x "$ROOTFS/init" ] || die "no rootfs at $ROOTFS, run './build.sh rootfs' first"
    log "Packing initramfs (cpio newc, xz -9 crc32)"
    (cd "$ROOTFS" && find . -print0 | LC_ALL=C sort -z | cpio --null -o --format=newc --quiet) \
        | xz --check=crc32 -9 -T0 > "$RAMDISK.part"
    mv "$RAMDISK.part" "$RAMDISK"
    ls -l "$RAMDISK"
}

# ---------------------------------------------------------------- uniloader
stage_uniloader() {
    stage_fetch
    [ -f "$KIMAGE" ] && [ -f "$KDTB" ] || die "kernel not built, run './build.sh kernel' first"
    [ -f "$RAMDISK" ] || die "initramfs not built, run './build.sh initramfs' first"
    if [ ! -f "$ULSRC/.s8-patched" ]; then
        log "Checking out uniLoader $UNILOADER_REF and applying patches/uniloader"
        rm -rf "$ULSRC"
        git clone --quiet "$DL_DIR/uniLoader.git" "$ULSRC"
        git -C "$ULSRC" -c advice.detachedHead=false checkout --quiet "$UNILOADER_REF"
        for p in "$TOP"/patches/uniloader/*.patch; do
            echo "  applying $(basename "$p")"
            git -C "$ULSRC" apply "$p"
        done
        touch "$ULSRC/.s8-patched"
    fi
    mkdir -p "$ULSRC/blob"
    cp "$KIMAGE" "$ULSRC/blob/Image"
    cp "$KDTB" "$ULSRC/blob/dtb"
    cp "$RAMDISK" "$ULSRC/blob/ramdisk"
    log "Building uniLoader (dreamlte_defconfig)"
    make -C "$ULSRC" -s ARCH=aarch64 CROSS_COMPILE="$CROSS_COMPILE" dreamlte_defconfig
    make -C "$ULSRC" ARCH=aarch64 CROSS_COMPILE="$CROSS_COMPILE" -j"$JOBS"
    ls -l "$ULSRC/uniLoader"
}

# ---------------------------------------------------------------- images
stage_images() {
    [ -f "$ULSRC/uniLoader" ] || die "uniLoader not built, run './build.sh uniloader' first"
    mkdir -p "$OUT_DIR"
    local stage=$BUILD_DIR/images
    rm -rf "$stage" && mkdir -p "$stage"
    for part in boot recovery; do
        python3 "$TOP/tools/mkbootimg_s8.py" --kernel "$ULSRC/uniLoader" \
            --dt "$TOP/src/stock_dt.img" --out "$stage/$part.img"
        tar --format=ustar --owner=0 --group=0 --numeric-owner -C "$stage" \
            -cf "$OUT_DIR/s8-debian-$part.tar" "$part.img"
    done
    {
        echo "=== s8-debian build $(date -u +%Y-%m-%dT%H:%M:%SZ) ==="
        echo "linux $KERNEL_VERSION, uniLoader $UNILOADER_REF, debian $DEBIAN_SUITE"
        echo "git $(git -C "$TOP" describe --always --dirty 2>/dev/null || echo unknown)"
        ls -l "$KIMAGE" "$KDTB" "$RAMDISK" "$ULSRC/uniLoader" | awk '{print $5, $NF}'
        (cd "$stage" && sha256sum boot.img recovery.img)
        (cd "$OUT_DIR" && sha256sum s8-debian-boot.tar s8-debian-recovery.tar)
    } > "$OUT_DIR/build_info.txt"
    cat "$OUT_DIR/build_info.txt"
    log "Done. Flash out/s8-debian-recovery.tar (or -boot.tar) in Odin's AP slot."
}

stage_clean() { log "Removing $BUILD_DIR (keeping downloads) and $OUT_DIR"; find "$BUILD_DIR" -mindepth 1 -maxdepth 1 ! -name downloads -exec rm -rf {} + 2>/dev/null || true; rm -rf "$OUT_DIR"; }
stage_distclean() { log "Removing $BUILD_DIR and $OUT_DIR"; rm -rf "$BUILD_DIR" "$OUT_DIR"; }

main() {
    local target=${1:-all}
    mkdir -p "$BUILD_DIR"
    case "$target" in
        clean|distclean) "stage_$target"; return ;;
        -h|--help|help) sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; return ;;
    esac
    check_tools
    case "$target" in
        all)
            need_root all
            stage_kernel
            stage_rootfs
            stage_initramfs
            stage_uniloader
            stage_images
            ;;
        fetch|kernel|rootfs|initramfs|uniloader|images) "stage_$target" ;;
        *) die "unknown target '$target' (try: all fetch kernel rootfs initramfs uniloader images clean distclean)" ;;
    esac
}

main "$@"
