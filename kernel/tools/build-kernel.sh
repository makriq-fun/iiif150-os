#!/usr/bin/env bash
# Standalone shell fallback for building Linux 7.1 + modules + DTB for IIIF150 R2022 (MT6785).
# Prefer `nix build .#kernel` or `nix build .#boot-image` for fully reproducible Nix builds.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
WORK_DIR="${WORK_DIR:-$ROOT_DIR/.build}"
KERNEL_REPO="${KERNEL_REPO:-https://gitlab.nura.eco/mt6785-mainline/linux.git}"
KERNEL_REF="${KERNEL_REF:-7.1-r0}"
SRC_DIR="$WORK_DIR/linux-7.1"
OUT_DIR="$WORK_DIR/out"
MOD_DIR="$WORK_DIR/modules-out"

mkdir -p "$WORK_DIR" "$OUT_DIR"

if [ ! -d "$SRC_DIR/.git" ]; then
  echo "Cloning $KERNEL_REPO ($KERNEL_REF)..."
  git clone --depth 1 --branch "$KERNEL_REF" "$KERNEL_REPO" "$SRC_DIR"
fi

# Install IIIF150 R2022 Device Tree
cp "$ROOT_DIR/kernel/dts/mt6785-iiif150-r2022.dts" \
   "$SRC_DIR/arch/arm64/boot/dts/mediatek/mt6785-iiif150-r2022.dts"
if ! grep -q "mt6785-iiif150-r2022.dtb" "$SRC_DIR/arch/arm64/boot/dts/mediatek/Makefile"; then
  echo 'dtb-$(CONFIG_ARCH_MEDIATEK) += mt6785-iiif150-r2022.dtb' >> \
    "$SRC_DIR/arch/arm64/boot/dts/mediatek/Makefile"
fi

# Prepare .config from defconfig if not already present
if [ ! -f "$OUT_DIR/.config" ]; then
  cp "$ROOT_DIR/kernel/config/iiif150-r2022_defconfig" "$OUT_DIR/.config"
fi

# Resolve libelf and unwrapped clang inside Nix shell if applicable
ELF_LIB="$(echo "${NIX_LDFLAGS:-}" | tr ' ' '\n' | grep -E '^-L.*elfutils' | sed 's/^-L//' | head -n1 || true)"
if [ -n "$ELF_LIB" ]; then
  export LD_LIBRARY_PATH="${ELF_LIB}${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
fi
CC_BIN="${CC_BIN:-$(which clang)}"
MAKE_ARGS=(
  -C "$SRC_DIR"
  "O=$OUT_DIR"
  ARCH=arm64
  LLVM=1
  "CC=$CC_BIN"
  HOSTCC=gcc
  "KCFLAGS=-Wno-unused-command-line-argument"
)

make "${MAKE_ARGS[@]}" olddefconfig
make "${MAKE_ARGS[@]}" -j"$(nproc)" Image modules

rm -rf "$MOD_DIR" && mkdir -p "$MOD_DIR"
make "${MAKE_ARGS[@]}" "INSTALL_MOD_PATH=$MOD_DIR" INSTALL_MOD_STRIP=1 modules_install

# Compile DTB with -@ (/__symbols__ is REQUIRED by MediaTek LK ufdt_apply_overlay)
CPP_INC="-I$SRC_DIR/include -I$SRC_DIR/arch/arm64/boot/dts -I$SRC_DIR/arch/arm64/boot/dts/mediatek -I$SRC_DIR/scripts/dtc/include-prefixes"
cpp -nostdinc $CPP_INC -undef -D__DTS__ -x assembler-with-cpp \
  "$SRC_DIR/arch/arm64/boot/dts/mediatek/mt6785-iiif150-r2022.dts" \
  "$WORK_DIR/mt6785-iiif150-r2022.dts.tmp"
dtc -@ -I dts -O dtb \
  -o "$WORK_DIR/mt6785-iiif150-r2022.dtb" \
  "$WORK_DIR/mt6785-iiif150-r2022.dts.tmp"

echo "Build complete:"
ls -lh "$OUT_DIR/arch/arm64/boot/Image" "$WORK_DIR/mt6785-iiif150-r2022.dtb"
du -sh "$MOD_DIR/lib/modules/"*
