#!/bin/bash
# Builds "build/SMB History.app" (app + Finder extension) from SMBHistory.xcodeproj.
#   scripts/build-app.sh            build only                                           (make build)
#   scripts/build-app.sh --install  also copy to ~/Applications and enable the extension  (make install)
# Day to day, open SMBHistory.xcodeproj and run the "SMB History" scheme instead.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"

install=0
[ "${1:-}" = "--install" ] && install=1

# libsmb2 is a submodule; a plain clone leaves it empty.
[ -f Sources/CSMB2/libsmb2/lib/libsmb2.c ] || git submodule update --init

# An archive is the release build: stripped, and without the debugging entitlement. It is signed as
# Config/Signing.xcconfig says: to run locally, or with the team in Config/Local.xcconfig when that exists.
archive="$root/build/SMBHistory.xcarchive"
rm -rf "$archive"
xcodebuild -project SMBHistory.xcodeproj -scheme "SMB History" -configuration Release \
  -derivedDataPath build/DerivedData -archivePath "$archive" archive -quiet

app="$root/build/SMB History.app"
rm -rf "$app"
ditto "$archive/Products/Applications/SMB History.app" "$app"

if [ "$install" = 1 ]; then
  mkdir -p "$HOME/Applications"
  dest="$HOME/Applications/SMB History.app"
  extension="$dest/Contents/PlugIns/SMBHistoryFinder.appex"
  # The previous build's extension would keep running from the replaced bundle.
  pkill -f "$extension" || true
  rm -rf "$dest"
  cp -R "$app" "$dest"
  # The extension is rejected unless Launch Services already knows its containing app.
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$dest"
  pluginkit -a "$extension"
  pluginkit -e use -i io.kamal.smbhistory.FinderSync
  # Registering and enabling each start an instance, and every running instance adds its own entry to
  # Finder's menu: stop them all and enable once more, which starts exactly one.
  sleep 3
  pkill -f "$extension" || true
  sleep 1
  pluginkit -e use -i io.kamal.smbhistory.FinderSync
  app="$dest"
fi

echo "$app"
