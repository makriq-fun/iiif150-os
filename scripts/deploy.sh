#!/usr/bin/env bash
# Deploy a NixOS flake configuration from an x86_64/aarch64 host to the IIIF150 R2022 phone:
# 1. Evaluates the target NixOS configuration & fetches prebuilt aarch64 paths on the host
# 2. Copies store paths & derivations over USB RNDIS to the phone
# 3. Realizes remaining small NixOS derivations natively on the phone and switches
set -euo pipefail

FLAKE_ATTR="${FLAKE_ATTR:-.#nixosConfigurations.example}"
TARGET="${1:-root@10.150.0.2}"
ACTION="${2:-switch}"
if [ "${3:-}" != "" ]; then
  FLAKE_ATTR="$3"
fi

case "$ACTION" in
  switch|boot|test|dry-activate) ;;
  *) echo "Unsupported action: $ACTION (expected switch, boot, test or dry-activate)" >&2; exit 2 ;;
esac

echo "Evaluating ${FLAKE_ATTR}..."
NIX_EVAL_ARGS=()
if [ -n "${NIX_FLAGS:-}" ]; then
  # Optional extra flags for `nix eval` (e.g. NIX_FLAGS="--override-input iiif150 path:../iiif150-r2022-nixos")
  read -r -a NIX_EVAL_ARGS <<< "$NIX_FLAGS"
fi
DRV="$(nix eval "${NIX_EVAL_ARGS[@]}" --raw "${FLAKE_ATTR}.config.system.build.toplevel.drvPath")"
echo "Toplevel DRV: $DRV"

DRY="$(nix-store --realise "$DRV" --dry-run 2>&1 || true)"
FETCH_PATHS="$(printf '%s\n' "$DRY" | awk '/will be fetched/{flag=1;next} /^[^ ]/{flag=0} flag && /^  \/nix\/store\//{print $1}')"
if [ -n "$FETCH_PATHS" ]; then
  echo "Fetching $(printf '%s\n' "$FETCH_PATHS" | wc -l) cached aarch64 paths on host..."
  printf '%s\n' "$FETCH_PATHS" | xargs -r nix-store --realise --max-jobs 0 --option builders "" >/dev/null
fi

echo "Copying closure to $TARGET..."
ALL_REQ="$(nix-store -qR --include-outputs "$DRV" | while read -r p; do
  if [ -e "$p" ]; then echo "$p"; fi
done)"
printf '%s\n' "$ALL_REQ" | xargs -r nix copy --no-check-sigs --to "ssh://$TARGET"

echo "Building & applying ($ACTION) natively on $TARGET..."
ssh -o BatchMode=yes "$TARGET" sh -s -- "$DRV" "$ACTION" <<'REMOTE'
set -eu
OUT=$(nix-store --realise "$1" --option substituters '' -j 8)
# The Android initramfs boots this profile directly. Only persistent actions may change it.
case "$2" in
  switch|boot) nix-env -p /nix/var/nix/profiles/system --set "$OUT" ;;
esac
"$OUT/bin/switch-to-configuration" "$2"
systemctl is-system-running || true
REMOTE
