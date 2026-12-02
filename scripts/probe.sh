#!/bin/bash
# Builds the probe and signs it with the app's identifier, so its keychain access counts as the app's:
# one "Always Allow" covers both. Run from the repo root:
#   scripts/probe.sh history /Volumes/share/folder
#   scripts/probe.sh restore /Volumes/share/folder/file /Volumes/share/scratch
# Signing identity: $CODESIGN_IDENTITY, else the first codesigning identity.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"
swift build --product SMBHistoryProbe >/dev/null
# A copy, so that a later build cannot replace the signed tool under a run.
mkdir -p "$root/build"
probe="$root/build/SMBHistoryProbe"
cp "$(swift build --show-bin-path)/SMBHistoryProbe" "$probe"
identity="${CODESIGN_IDENTITY:-}"
if [ -z "$identity" ]; then
  identity="$(security find-identity -v -p codesigning | sed -n 's/^ *[0-9]*) \([0-9A-F]\{40\}\) .*/\1/p' | head -n 1)"
fi
codesign --force --sign "${identity:--}" --identifier io.kamal.smbhistory "$probe" 2>/dev/null
exec "$probe" "$@"
