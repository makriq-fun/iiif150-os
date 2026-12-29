#!/usr/bin/env bash
# Install built kernel modules onto the IIIF150 R2022 with root:root ownership,
# syncing each kernel release directory individually so older kernel releases
# remain intact for rollback.
set -euo pipefail

MODULES_SRC="${1:?Usage: $0 <modules-dir-containing-lib/modules> [target=root@10.150.0.2]}"
TARGET="${2:-root@10.150.0.2}"

if [ ! -d "$MODULES_SRC/lib/modules" ]; then
  echo "ERROR: expected $MODULES_SRC/lib/modules to exist (e.g. ./result from 'nix build .#kernel-modules')" >&2
  exit 1
fi

shopt -s nullglob
KVER_DIRS=("$MODULES_SRC"/lib/modules/*)
shopt -u nullglob

if [ "${#KVER_DIRS[@]}" -eq 0 ]; then
  echo "ERROR: no kernel release directories found under $MODULES_SRC/lib/modules" >&2
  exit 1
fi

ssh -o BatchMode=yes "$TARGET" "mkdir -p /lib/modules && chmod 0755 /lib/modules"

for kdir in "${KVER_DIRS[@]}"; do
  [ -d "$kdir" ] || continue
  kver="$(basename "$kdir")"
  echo "Installing kernel modules for $kver -> $TARGET:/lib/modules/$kver (owner root:root, preserving other releases)..."
  ssh -o BatchMode=yes "$TARGET" "mkdir -p '/lib/modules/$kver' && chmod 0755 '/lib/modules/$kver'"
  rsync -rlptD --delete --chown=0:0 "$kdir/" "$TARGET:/lib/modules/$kver/"
done

ssh -o BatchMode=yes "$TARGET" "ls -la /lib/modules/"
echo "Done."
