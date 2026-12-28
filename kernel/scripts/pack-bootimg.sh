#!/usr/bin/env bash
# Pack Android v2 boot.img (kernel + initramfs + dt_table DTB) and empty.dtbo for MediaTek LK.
# Uses pure-Python pack-bootimg.py by default (no stock boot.img or magiskboot needed).
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
WORK_DIR="${WORK_DIR:-$ROOT_DIR/.build}"
BUSYBOX="${1:?Usage: $0 <busybox-aarch64-static>}"
ENABLE_RESCUE_TELNET="${ENABLE_RESCUE_TELNET:-0}"

IMAGE="$WORK_DIR/out/arch/arm64/boot/Image"
DTB="$WORK_DIR/mt6785-iiif150-r2022.dtb"
OUT_BOOT="$WORK_DIR/boot_nixos_mainline71.img"
OUT_DTBO="$WORK_DIR/empty.dtbo"
PACKER="$ROOT_DIR/kernel/scripts/pack-bootimg.py"

[ -f "$IMAGE" ]   || { echo "Missing $IMAGE (run build-kernel.sh first)"; exit 1; }
[ -f "$DTB" ]     || { echo "Missing $DTB (run build-kernel.sh first)"; exit 1; }
[ -f "$BUSYBOX" ] || { echo "Missing static aarch64 busybox: $BUSYBOX"; exit 1; }

# 1. Generate valid empty.dtbo so LK does not apply Android 4.14 overlays onto Linux 7.1 DTB
python3 "$PACKER" empty-dtbo --output "$OUT_DTBO"

# 2. Build minimal busybox initramfs
RD_DIR="$WORK_DIR/initramfs-root"
rm -rf "$RD_DIR"
mkdir -p "$RD_DIR"/{bin,sbin,dev,proc,sys,run,tmp,newroot}
cp "$BUSYBOX" "$RD_DIR/bin/busybox"
chmod 0755 "$RD_DIR/bin/busybox"
for app in sh ash mount umount mkdir mknod mdev ip sleep cut ls cat cp grep seq ln echo chmod dd sync reboot poweroff setsid telnetd head tail tr wc sort stat test readlink basename dirname switch_root sha256sum dmesg uname date ps kill pkill; do
  ln -sf /bin/busybox "$RD_DIR/bin/$app"
done
for app in mdev ip switch_root reboot poweroff halt init; do
  ln -sf /bin/busybox "$RD_DIR/sbin/$app"
done

sed "s/^ENABLE_RESCUE_TELNET=.*/ENABLE_RESCUE_TELNET=\"${ENABLE_RESCUE_TELNET}\"/" \
  "$ROOT_DIR/kernel/initramfs/init" > "$RD_DIR/init"
chmod 0755 "$RD_DIR/init"
(cd "$RD_DIR" && find . | LC_ALL=C sort | cpio -H newc -o --reproducible 2>/dev/null > "$WORK_DIR/ramdisk.cpio")

# 3. Pack Android v2 boot.img purely from kernel + ramdisk + DTB
python3 "$PACKER" bootimg \
  --kernel "$IMAGE" \
  --ramdisk "$WORK_DIR/ramdisk.cpio" \
  --dtb "$DTB" \
  --output "$OUT_BOOT"

ls -lh "$OUT_BOOT" "$OUT_DTBO"
sha256sum "$OUT_BOOT" "$OUT_DTBO"
