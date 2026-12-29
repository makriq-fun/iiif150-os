#!/usr/bin/env bash
# Verify install-modules.sh syncs per-release directories and never deletes older kernel releases.
set -euo pipefail

MOCK_ROOT="$PWD/mock"
SRC_ROOT="$PWD/src"
REMOTE_ROOT="$PWD/remote"
mkdir -p "$MOCK_ROOT/bin" "$SRC_ROOT/lib/modules/7.3.11-iiif150-r1" "$REMOTE_ROOT/lib/modules/7.1.0-iiif150-mainline"
touch "$SRC_ROOT/lib/modules/7.3.11-iiif150-r1/modules.dep"
touch "$REMOTE_ROOT/lib/modules/7.1.0-iiif150-mainline/keep-me.ko"
export PATH="$MOCK_ROOT/bin:$PATH"
export MOCK_ROOT REMOTE_ROOT

printf '#!%s\n' "$BASH" > "$MOCK_ROOT/bin/ssh"
cat >> "$MOCK_ROOT/bin/ssh" <<'EOF'
set -eu
echo "ssh $*" >> "$MOCK_ROOT/calls"
EOF

printf '#!%s\n' "$BASH" > "$MOCK_ROOT/bin/rsync"
cat >> "$MOCK_ROOT/bin/rsync" <<'EOF'
set -eu
echo "rsync $*" >> "$MOCK_ROOT/calls"
src="${@: -2:1}"
dst="${@: -1:1}"
# Ensure rsync never targets /lib/modules/ directly with --delete
case "$dst" in
  *:/lib/modules/|*:/lib/modules)
    echo "FAIL: rsync targeted top-level /lib/modules directly: $dst" >&2
    exit 1
    ;;
  *:/lib/modules/7.3.11-iiif150-r1/)
    mkdir -p "$REMOTE_ROOT/lib/modules/7.3.11-iiif150-r1"
    cp -a "$src/." "$REMOTE_ROOT/lib/modules/7.3.11-iiif150-r1/"
    ;;
  *)
    echo "FAIL: unexpected rsync destination: $dst" >&2
    exit 1
    ;;
esac
EOF

chmod +x "$MOCK_ROOT/bin/ssh" "$MOCK_ROOT/bin/rsync"

bash "$1" "$SRC_ROOT" root@mock

test -f "$REMOTE_ROOT/lib/modules/7.1.0-iiif150-mainline/keep-me.ko"
test -f "$REMOTE_ROOT/lib/modules/7.3.11-iiif150-r1/modules.dep"
grep -Fq -- "--chown=0:0" "$MOCK_ROOT/calls"
grep -Fq -- "root@mock:/lib/modules/7.3.11-iiif150-r1/" "$MOCK_ROOT/calls"
