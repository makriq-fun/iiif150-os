#!/usr/bin/env bash
# Install built Linux 7.1 kernel modules onto the IIIF150 R2022 with root:root ownership.
set -euo pipefail

MODULES_SRC="${1:?Usage: $0 <modules-dir-containing-lib/modules> [target=root@10.150.0.2]}"
TARGET="${2:-root@10.150.0.2}"

if [ ! -d "$MODULES_SRC/lib/modules" ]; then
  echo "ERROR: expected $MODULES_SRC/lib/modules to exist (e.g. ./result from 'nix build .#kernel-modules')"
  exit 1
fi

echo "Installing kernel modules from $MODULES_SRC/lib/modules -> $TARGET:/lib/modules (owner root:root)..."
rsync -rlptD --delete --chown=0:0 "$MODULES_SRC/lib/modules/" "$TARGET:/lib/modules/"
ssh -o BatchMode=yes "$TARGET" "ls -la /lib/modules/"
echo "Done."
