#!/bin/bash
# Starts the test server on localhost:1445, seeds it, mounts the share and prints the environment for
# the live tests. `start.sh stop` unmounts and removes it.
#   eval "$(scripts/test-server/start.sh)" && swift test
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
name=smb-history-test-server
# The real path: the tests compare it with what the system reports for the mount.
mount="$(cd "${TMPDIR%/}" && pwd -P)/smb-history-test-share"
if [ "${1:-}" = "stop" ]; then
  umount "$mount" 2>/dev/null || true
  rmdir "$mount" 2>/dev/null || true
  docker rm -f "$name" >/dev/null 2>&1 || true
  exit 0
fi
"$0" stop
docker build -q -t "$name" "$here" >/dev/null
docker run -d --name "$name" -p 127.0.0.1:1445:445 "$name" >/dev/null
# Three dates of docs/: a.txt changes twice, gone.txt is deleted after the second, big.bin never changes.
docker exec -u tester "$name" sh -c '
  set -e
  seed() { mkdir -p "$1/docs/sub"; printf "%s" "$2" > "$1/docs/a.txt"; touch -d "$3" "$1/docs/a.txt"
           head -c 20000000 /dev/zero | tr "\0" "x" > "$1/docs/big.bin"; touch -d "2025-12-01 00:00:00" "$1/docs/big.bin"
           printf "inner" > "$1/docs/sub/x.txt"; touch -d "2025-12-01 00:00:00" "$1/docs/sub/x.txt"; }
  seed /snaps/@GMT-2026.01.01-12.00.00 "one" "2025-12-30 10:00:00"
  printf "gone" > /snaps/@GMT-2026.01.01-12.00.00/docs/gone.txt
  seed /snaps/@GMT-2026.01.02-12.00.00 "two, longer" "2026-01-02 09:00:00"
  printf "gone" > /snaps/@GMT-2026.01.02-12.00.00/docs/gone.txt
  seed /snaps/@GMT-2026.01.03-12.00.00 "two, longer" "2026-01-02 09:00:00"
  seed /share "three, the longest" "2026-01-04 08:00:00"
'
mkdir -p "$mount"
mounted=0
for attempt in 1 2 3 4 5 6 7 8 9 10; do
  if mount_smbfs "//tester:smb-history@127.0.0.1:1445/history" "$mount" 2>/dev/null; then mounted=1; break; fi
  sleep 1
done
[ "$mounted" = 1 ] || { echo "could not mount the test share" >&2; exit 1; }
# meta/: a file and a folder with what a Mac keeps beside the contents, set through the mount as a Mac sets
# them, captured into the last date, then changed, so that a restore shows which date's it brought.
mkdir -p "$mount/meta/dir"
printf "tagged" > "$mount/meta/tagged.txt"
for item in tagged.txt dir; do
  xattr -w com.example.note "then" "$mount/meta/$item"
  xattr -w com.apple.metadata:_kMDItemUserTags "tags then" "$mount/meta/$item"
done
xattr -w com.apple.ResourceFork "fork then" "$mount/meta/tagged.txt"
docker exec "$name" cp -a --preserve=all /share/meta /snaps/@GMT-2026.01.03-12.00.00/meta
for item in tagged.txt dir; do xattr -w com.example.note "now" "$mount/meta/$item"; done
xattr -d com.apple.metadata:_kMDItemUserTags "$mount/meta/tagged.txt"
echo "export SMB_HISTORY_TEST_MOUNT='$mount' SMB_HISTORY_TEST_PASSWORD='smb-history'"
