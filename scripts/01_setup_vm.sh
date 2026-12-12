#!/bin/bash
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

echo "=== STEP 1: Mount /dev/vdc -> /root/build & offload /tmp and apt caches ==="
mkdir -p /root/build /mnt/out
mountpoint -q /root/build || mount /dev/vdc /root/build

mkdir -p /root/build/apt-cache/archives/partial /root/build/apt-lists/partial /root/build/tmp
chmod 1777 /root/build/tmp
mountpoint -q /tmp || mount --bind /root/build/tmp /tmp
mountpoint -q /var/cache/apt || mount --bind /root/build/apt-cache /var/cache/apt
mountpoint -q /var/lib/apt/lists || mount --bind /root/build/apt-lists /var/lib/apt/lists
export TMPDIR=/tmp

# Free space on root overlay (backing qcow2 is untouched!)
echo "=== Freeing space on root overlay ==="
rm -rf /var/log/journal/* /var/cache/apt/archives/*.deb 2>/dev/null || true
apt-get purge -y 'gcc-*mipsel*' 'cpp-*mipsel*' 'binutils-mipsel*' 'lib*mipsel*' 'linux-image-6.1.0-56-amd64' 2>/dev/null || true
apt-get autoremove -y 2>/dev/null || true
df -h / /tmp /root/build

echo "=== STEP 2: Install aarch64 cross-toolchain & mmdebstrap ==="
apt-get update -qq
apt-get install -y --no-install-recommends \
    gcc-aarch64-linux-gnu \
    binutils-aarch64-linux-gnu \
    mmdebstrap binfmt-support bzip2
apt-get clean
rm -rf /root/build/apt-cache/archives/*.deb /root/build/apt-lists/*

echo "=== STEP 3: Unpack uniLoader, stock_dt.img, and linux-7.3.8.tar.xz from /dev/vdd ==="
if [ -b /dev/vdd ]; then
    mkdir -p /root/build/src
    tar -xf /dev/vdd -C /root/build/src
    ls -lh /root/build/src
    if [ ! -d /root/build/linux-7.3.8 ]; then
        echo "=== Extracting linux-7.3.8.tar.xz ==="
        tar -xJf /root/build/src/linux-7.3.8.tar.xz -C /root/build
        rm -f /root/build/src/linux-7.3.8.tar.xz
    fi
fi

aarch64-linux-gnu-gcc --version | head -n 1
dtc --version
mmdebstrap --version
df -h / /root/build
echo "=== SETUP_VM_COMPLETE ==="
