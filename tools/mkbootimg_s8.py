#!/usr/bin/env python3
"""Pack a Samsung Galaxy S8 (dreamlte) Android v0 boot/recovery image.

The "kernel" is the uniLoader binary (which embeds Linux Image + DTB + the
Debian initramfs). S-Boot still wants a non-empty ramdisk and the stock
Samsung DTBH blob, and the image ends with the SEANDROIDENFORCE trailer.

Usage: mkbootimg_s8.py --kernel uniLoader --dt stock_dt.img --out boot.img
"""
import argparse
import gzip
import hashlib
import struct
import sys

PAGESIZE = 2048
BASE = 0x10000000
KERNEL_ADDR = BASE + 0x00008000
RAMDISK_ADDR = BASE + 0x01000000
SECOND_ADDR = BASE + 0x00F00000
TAGS_ADDR = BASE + 0x00000100
BOARD_NAME = b"SRPPH16A001KU"  # stock dreamlte board string
# dreamlte BOOT/RECOVERY partitions are 40 MiB; keep a conservative margin.
MAX_SIZE = 40_960_000


def empty_ramdisk() -> bytes:
    """Minimal gzipped newc cpio so S-Boot sees ramdisk_size > 0."""
    cpio = b"070701" + b"0" * 104 + b"TRAILER!!!\x00"
    cpio += b"\x00" * ((4 - (len(cpio) % 4)) % 4)
    return gzip.compress(cpio, mtime=0)


def pad(data: bytes) -> bytes:
    rem = len(data) % PAGESIZE
    return data if rem == 0 else data + b"\x00" * (PAGESIZE - rem)


def build(kernel: bytes, dt: bytes) -> bytes:
    ramdisk = empty_ramdisk()

    sha = hashlib.sha1()
    for blob in (kernel, ramdisk, b"", dt):
        sha.update(blob)
        sha.update(struct.pack("<I", len(blob)))
    boot_id = sha.digest() + b"\x00" * 12

    hdr = struct.pack(
        "<8sIIIIIIIIII16s512s32s1024s",
        b"ANDROID!",
        len(kernel), KERNEL_ADDR,
        len(ramdisk), RAMDISK_ADDR,
        0, SECOND_ADDR,
        TAGS_ADDR,
        PAGESIZE,
        len(dt),  # Samsung DTBH size lives in the "header_version" slot
        0,        # os_version
        BOARD_NAME.ljust(16, b"\x00")[:16],
        b"".ljust(512, b"\x00"),
        boot_id,
        b"\x00" * 1024,
    )
    return pad(hdr) + pad(kernel) + pad(ramdisk) + pad(dt) + b"SEANDROIDENFORCE"


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--kernel", required=True, help="uniLoader binary")
    ap.add_argument("--dt", required=True, help="stock Samsung DTBH (stock_dt.img)")
    ap.add_argument("--out", required=True, help="output boot.img / recovery.img")
    args = ap.parse_args()

    with open(args.kernel, "rb") as f:
        kernel = f.read()
    with open(args.dt, "rb") as f:
        dt = f.read()

    img = build(kernel, dt)
    if len(img) > MAX_SIZE:
        print(f"ERROR: {args.out} is {len(img)} bytes, over the {MAX_SIZE}-byte partition limit",
              file=sys.stderr)
        return 1
    with open(args.out, "wb") as f:
        f.write(img)
    print(f"Packed {args.out}: {len(img)} bytes ({len(img) / 1048576:.2f} MiB), "
          f"uniLoader {len(kernel)} B, DTBH {len(dt)} B")
    return 0


if __name__ == "__main__":
    sys.exit(main())
