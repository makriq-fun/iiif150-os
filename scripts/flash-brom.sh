#!/usr/bin/env bash
# Flash boot + dtbo (and optionally disabled vbmeta partitions) via MediaTek BROM mode (mtkclient)
set -euo pipefail

usage() {
  cat <<EOF
Usage:
  $0 boot <boot.img> <empty.dtbo> <preloader.bin>
  $0 full <boot.img> <empty.dtbo> <vbmeta.img> <vbmeta_system.img> <vbmeta_vendor.img> <preloader.bin>
EOF
  exit 1
}

MODE="${1:-}"
MTK="${MTK:-mtk}"

case "$MODE" in
  boot)
    [ $# -eq 4 ] || usage
    BOOT_IMG="$2"; DTBO_IMG="$3"; PRELOADER="$4"
    echo "Waiting for MT6785 in BROM mode (hold Vol+ + Vol- and plug USB)..."
    "$MTK" w boot,dtbo "$BOOT_IMG,$DTBO_IMG" --preloader "$PRELOADER"
    ;;
  full)
    [ $# -eq 7 ] || usage
    BOOT_IMG="$2"; DTBO_IMG="$3"
    VB="$4"; VBS="$5"; VBV="$6"; PRELOADER="$7"
    echo "Waiting for MT6785 in BROM mode (hold Vol+ + Vol- and plug USB)..."
    "$MTK" w boot,dtbo,vbmeta,vbmeta_system,vbmeta_vendor \
      "$BOOT_IMG,$DTBO_IMG,$VB,$VBS,$VBV" --preloader "$PRELOADER"
    ;;
  *)
    # Backwards-compatible 3-argument form: <boot.img> <dtbo.img> <preloader.bin>
    if [ $# -eq 3 ]; then
      BOOT_IMG="$1"; DTBO_IMG="$2"; PRELOADER="$3"
      echo "Waiting for MT6785 in BROM mode (hold Vol+ + Vol- and plug USB)..."
      "$MTK" w boot,dtbo "$BOOT_IMG,$DTBO_IMG" --preloader "$PRELOADER"
    else
      usage
    fi
    ;;
esac

echo "Done. Unplug cable for 3s, then hold Power 3-5s to boot."
