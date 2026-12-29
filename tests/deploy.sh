#!/usr/bin/env bash
# Run both halves of the deploy script locally, with no store/profile changes.
set -euo pipefail
export MOCK_ROOT="$PWD/mock"
mkdir -p "$MOCK_ROOT/bin"
export PATH="$MOCK_ROOT/bin:$PATH"

printf '#!%s\n' "$BASH" > "$MOCK_ROOT/bin/mock-command"
cat >> "$MOCK_ROOT/bin/mock-command" <<'MOCK'
set -eu
case "${0##*/}" in
  nix)
    echo "$*" >> "$MOCK_ROOT/host"
    echo "$MOCK_ROOT/system.drv"
    ;;
  nix-store)
    case "$*" in
      *--dry-run*) ;;
      -qR*) printf '%s\n' "$MOCK_ROOT/system.drv" "$MOCK_ROOT/missing" ;;
      *) echo "$MOCK_ROOT" ;;
    esac
    ;;
  ssh)
    shift 3
    exec "$@"
    ;;
  nix-env|switch-to-configuration) echo "${0##*/} $*" >> "$MOCK_ROOT/remote" ;;
  systemctl) ;;
esac
MOCK
chmod +x "$MOCK_ROOT/bin/mock-command"
for cmd in nix nix-store ssh nix-env switch-to-configuration systemctl; do
  ln -s mock-command "$MOCK_ROOT/bin/$cmd"
done
touch "$MOCK_ROOT/system.drv"
unset FLAKE_ATTR
for action in test dry-activate switch boot; do
  : > "$MOCK_ROOT/remote"
  : > "$MOCK_ROOT/host"
  bash "$1" root@mock "$action"
  grep -Fxq 'eval --raw .#nixosConfigurations.example.config.system.build.toplevel.drvPath' "$MOCK_ROOT/host"
  {
    case "$action" in
      switch|boot) echo "nix-env -p /nix/var/nix/profiles/system --set $MOCK_ROOT" ;;
    esac
    echo "switch-to-configuration $action"
  } | diff -u - "$MOCK_ROOT/remote"
done
: > "$MOCK_ROOT/host"
if bash "$1" root@mock invalid; then exit 1; fi
test ! -s "$MOCK_ROOT/host"
