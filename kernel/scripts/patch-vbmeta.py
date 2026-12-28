#!/usr/bin/env python3
"""
Patch stock Android vbmeta*.bin images to disable AVB verification (flags = 0x3:
AVB_VBMETA_IMAGE_FLAGS_HASHTREE_DISABLED | AVB_VBMETA_IMAGE_FLAGS_VERIFICATION_DISABLED),
or generate a minimal standalone disabled vbmeta image.
"""
import argparse
import struct
import sys

AVB_MAGIC = b"AVB0"
AVB_FLAGS_OFFSET = 120
AVB_FLAGS_DISABLED = 0x00000003  # HASHTREE_DISABLED (1) | VERIFICATION_DISABLED (2)


def patch_vbmeta(src: str, dst: str) -> None:
    with open(src, "rb") as f:
        data = bytearray(f.read())
    if len(data) < 256 or data[:4] != AVB_MAGIC:
        raise ValueError(f"{src}: not a valid AVB vbmeta image (missing AVB0 magic)")
    old_flags = struct.unpack(">I", data[AVB_FLAGS_OFFSET:AVB_FLAGS_OFFSET + 4])[0]
    struct.pack_into(">I", data, AVB_FLAGS_OFFSET, AVB_FLAGS_DISABLED)
    with open(dst, "wb") as f:
        f.write(data)
    print(f"Patched {src} -> {dst} (flags {old_flags:#x} -> {AVB_FLAGS_DISABLED:#x}, {len(data)} bytes)")


def create_empty_vbmeta(dst: str, size: int = 4096) -> None:
    # Minimal valid AVB 1.0 vbmeta header (256 bytes) with flags=0x3, padded to `size`
    hdr = bytearray(size)
    hdr[0:4] = AVB_MAGIC
    struct.pack_into(">II", hdr, 4, 1, 0)  # required_libavb_version_major=1, minor=0
    struct.pack_into(">I", hdr, AVB_FLAGS_OFFSET, AVB_FLAGS_DISABLED)
    release = b"iiif150-r2022-nixos"
    hdr[128:128 + len(release)] = release
    with open(dst, "wb") as f:
        f.write(hdr)
    print(f"Created minimal disabled vbmeta: {dst} ({size} bytes, flags={AVB_FLAGS_DISABLED:#x})")


def main() -> None:
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--create-empty", metavar="OUT", help="Create minimal disabled vbmeta image instead of patching stock")
    p.add_argument("src", nargs="?", help="Input stock vbmeta*.bin")
    p.add_argument("dst", nargs="?", help="Output patched vbmeta*.img")
    args = p.parse_args()

    if args.create_empty:
        create_empty_vbmeta(args.create_empty)
    elif args.src and args.dst:
        patch_vbmeta(args.src, args.dst)
    else:
        p.error("Provide <src> <dst> or --create-empty <out>")


if __name__ == "__main__":
    main()
