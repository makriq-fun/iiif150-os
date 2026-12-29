#!/usr/bin/env python3
"""
Pure-Python Android v2 boot.img, dt_table (.dtimg), and empty.dtbo packer
for IIIF150 R2022 (MediaTek MT6785 / Little Kernel).

Requires no proprietary blobs, no stock boot.img, and no magiskboot.
"""
import argparse
import gzip
import hashlib
import os
import struct
import subprocess
import sys

GZIP_MAGIC = b"\x1f\x8b"
DT_TABLE_MAGIC = 0xD7B7AB1E
BOOT_MAGIC = b"ANDROID!"

# IIIF150 R2022 (MT6785 k85v1_64) verified stock Little Kernel v2 header geometry
DEFAULT_KERNEL_ADDR = 0x40080000
DEFAULT_RAMDISK_ADDR = 0x47C80000
DEFAULT_SECOND_ADDR = 0x00000000
DEFAULT_TAGS_ADDR = 0x4BC80000
DEFAULT_DTB_ADDR = 0x4BC80000
DEFAULT_PAGE_SIZE = 2048
DEFAULT_OS_VERSION = 0x16000164
DEFAULT_CMDLINE = "bootopt=64S3,32N2,64N2 buildvariant=user"
DEFAULT_PAD_SIZE = 32 * 1024 * 1024  # 32 MiB (exact `boot` partition size)


def align_up(n: int, page_size: int) -> int:
    return ((n + page_size - 1) // page_size) * page_size


def pad_to(data: bytes, size: int) -> bytes:
    if len(data) > size:
        raise ValueError(f"Payload ({len(data)} bytes) exceeds target size ({size} bytes)")
    return data + b"\x00" * (size - len(data))


def ensure_gzip(data: bytes) -> bytes:
    if data.startswith(GZIP_MAGIC):
        return data
    # Deterministic gzip (mtime=0) for reproducible Nix builds
    return gzip.compress(data, compresslevel=9, mtime=0)


def wrap_dt_table(fdt: bytes, page_size: int = 2048) -> bytes:
    hdr_sz = 32
    ent_sz = 32
    off = hdr_sz + ent_sz
    total = off + len(fdt)
    hdr = struct.pack(">8I", DT_TABLE_MAGIC, total, hdr_sz, ent_sz, 1, hdr_sz, page_size, 0)
    ent = struct.pack(">8I", len(fdt), off, 0, 0, 0, 0, 0, 0)
    return hdr + ent + fdt


def cmd_dtimg(args: argparse.Namespace) -> None:
    with open(args.dtb, "rb") as f:
        fdt = f.read()
    with open(args.output, "wb") as f:
        f.write(wrap_dt_table(fdt, args.page_size))


def cmd_empty_dtbo(args: argparse.Namespace) -> None:
    res = subprocess.run(
        [args.dtc, "-I", "dts", "-O", "dtb", "-"],
        input=b"/dts-v1/;\n/ {};\n",
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        check=True,
    )
    with open(args.output, "wb") as f:
        f.write(wrap_dt_table(res.stdout, args.page_size))


def cmd_bootimg(args: argparse.Namespace) -> None:
    with open(args.kernel, "rb") as f:
        kernel_raw = f.read()
    with open(args.ramdisk, "rb") as f:
        ramdisk_raw = f.read()
    with open(args.dtb, "rb") as f:
        dtb_raw = f.read()

    kernel = ensure_gzip(kernel_raw) if args.compress_kernel else kernel_raw
    ramdisk = ensure_gzip(ramdisk_raw) if args.compress_ramdisk else ramdisk_raw
    # Auto-wrap raw FDT (magic 0xd00dfeed) into Android dt_table (0xd7b7ab1e)
    if dtb_raw.startswith(b"\xd0\x0d\xfe\xed"):
        dtb = wrap_dt_table(dtb_raw, args.page_size)
    elif dtb_raw.startswith(b"\xd7\xb7\xab\x1e"):
        dtb = dtb_raw
    else:
        raise ValueError("DTB input is neither raw FDT (0xd00dfeed) nor dt_table (0xd7b7ab1e)")

    page_size = args.page_size
    header_version = 2
    header_size = 1660

    cmdline_bytes = args.cmdline.encode("ascii")
    if len(cmdline_bytes) > 512:
        raise ValueError("cmdline exceeds 512 bytes")
    cmdline_padded = pad_to(cmdline_bytes, 512)
    extra_cmdline_padded = b"\x00" * 1024
    board_padded = pad_to(args.board.encode("ascii"), 16)

    # AOSP mkbootimg v2 SHA-1 id calculation
    sha = hashlib.sha1()
    for blob in (kernel, ramdisk, b"", b"", dtb):
        sha.update(blob)
        sha.update(struct.pack("<I", len(blob)))
    img_id = pad_to(sha.digest(), 32)

    header = bytearray()
    header += BOOT_MAGIC
    header += struct.pack(
        "<10I",
        len(kernel),
        args.kernel_addr,
        len(ramdisk),
        args.ramdisk_addr,
        0,
        DEFAULT_SECOND_ADDR,
        args.tags_addr,
        page_size,
        header_version,
        args.os_version,
    )
    header += board_padded
    header += cmdline_padded
    header += img_id
    header += extra_cmdline_padded
    header += struct.pack("<IQIIQ", 0, 0, header_size, len(dtb), args.dtb_addr)
    assert len(header) == header_size, f"Unexpected header size: {len(header)}"

    out = bytearray()
    out += pad_to(bytes(header), page_size)
    out += pad_to(kernel, align_up(len(kernel), page_size))
    out += pad_to(ramdisk, align_up(len(ramdisk), page_size))
    out += pad_to(dtb, align_up(len(dtb), page_size))

    if args.pad_size:
        out = bytearray(pad_to(bytes(out), args.pad_size))

    with open(args.output, "wb") as f:
        f.write(out)

    print(
        f"Packed {args.output}: total={len(out)} bytes "
        f"(kernel={len(kernel)}, ramdisk={len(ramdisk)}, dtb={len(dtb)})"
    )


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_dt = sub.add_parser("dtimg", help="Wrap a compiled .dtb in Android dt_table_header")
    p_dt.add_argument("--dtb", required=True)
    p_dt.add_argument("--output", required=True)
    p_dt.add_argument("--page-size", type=int, default=DEFAULT_PAGE_SIZE)
    p_dt.set_defaults(func=cmd_dtimg)

    p_em = sub.add_parser("empty-dtbo", help="Generate valid empty.dtbo for MediaTek LK")
    p_em.add_argument("--output", required=True)
    p_em.add_argument("--dtc", default="dtc")
    p_em.add_argument("--page-size", type=int, default=DEFAULT_PAGE_SIZE)
    p_em.set_defaults(func=cmd_empty_dtbo)

    p_bi = sub.add_parser("bootimg", help="Pack Android v2 boot.img")
    p_bi.add_argument("--kernel", required=True)
    p_bi.add_argument("--ramdisk", required=True)
    p_bi.add_argument("--dtb", required=True)
    p_bi.add_argument("--output", required=True)
    p_bi.add_argument("--kernel-addr", type=lambda x: int(x, 0), default=DEFAULT_KERNEL_ADDR)
    p_bi.add_argument("--ramdisk-addr", type=lambda x: int(x, 0), default=DEFAULT_RAMDISK_ADDR)
    p_bi.add_argument("--tags-addr", type=lambda x: int(x, 0), default=DEFAULT_TAGS_ADDR)
    p_bi.add_argument("--dtb-addr", type=lambda x: int(x, 0), default=DEFAULT_DTB_ADDR)
    p_bi.add_argument("--page-size", type=int, default=DEFAULT_PAGE_SIZE)
    p_bi.add_argument("--os-version", type=lambda x: int(x, 0), default=DEFAULT_OS_VERSION)
    p_bi.add_argument("--cmdline", default=DEFAULT_CMDLINE)
    p_bi.add_argument("--board", default="")
    p_bi.add_argument("--pad-size", type=int, default=DEFAULT_PAD_SIZE)
    p_bi.add_argument("--no-compress-kernel", dest="compress_kernel", action="store_false", default=True)
    p_bi.add_argument("--no-compress-ramdisk", dest="compress_ramdisk", action="store_false", default=True)
    p_bi.set_defaults(func=cmd_bootimg)

    args = parser.parse_args()
    args.func(args)


if __name__ == "__main__":
    main()
