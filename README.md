# SMB History

![The window on a folder, showing it as it was an hour ago](docs/images/window.png)

## Install

1. Unzip and open **SMB History**. macOS refuses the first time, because the app is not signed with an Apple developer certificate: open System Settings > Privacy & Security, click **Open Anyway**, and open it again.
2. Let it move itself to the Applications folder when it offers.
3. When it says to turn on SMB History in Finder, choose **Open System Settings** and switch it on.

Then right-click a file or folder on a mounted share and choose **Show Earlier Versions…**, or open the app and choose one. The first time, macOS asks to use the share's saved password: choose **Always Allow**.

From a clone of this repository, `make install` builds the app into `~/Applications` and turns its Finder extension on; `make build` only builds it, into `build/`.

## Server configuration

Samba, with snapshots of the share's filesystem taken on a schedule. The examples are for ZFS snapshots named like `autosnap_2026-01-31_14:00:00_hourly`; change the `shadow:` lines to match yours.

### Required

```ini
[share]
    vfs objects = shadow_copy2
    shadow:snapdir = .zfs/snapshot
    shadow:snapprefix = ^autosnap$
    shadow:delimiter = _
    shadow:format = _%Y-%m-%d_%H:%M:%S
    shadow:localtime = no
    shadow:sort = desc
```

- `vfs objects = shadow_copy2`: offers the snapshots to the Mac as earlier dates.
- `shadow:snapdir`: where the snapshots are, relative to the share's path.
- `shadow:snapprefix`, `shadow:delimiter`, `shadow:format`: how a snapshot's name is read as a date. A snapshot that does not match is not shown.
- `shadow:localtime`: whether the names are in the server's local time (`yes`) or UTC (`no`). Wrong, and every date is shifted.
- `shadow:sort`: newest first.

`smbutil snapshot -m /Volumes/<share>` on the Mac lists the dates when this is right.

### Nice to have

```ini
[global]
    server min protocol = SMB3
    server smb encrypt = desired

[share]
    vfs objects = shadow_copy2 fruit streams_xattr recycle
    fruit:metadata = stream

    recycle:repository = .recycle
    recycle:keeptree = yes
    recycle:versions = yes
    recycle:touch = yes
    recycle:touch_mtime = no
    recycle:directory_mode = 0770
    recycle:exclude = *.tmp
    recycle:exclude_dir = .smb-history-*.tmp
```

- `server min protocol`, `server smb encrypt`: SMB 3 with encryption (`required` works too). With it, and a password saved in the Mac's keychain, the app reads history without hidden mounts and Restore is copied on the server, not through the Mac.
- `fruit`, `streams_xattr`, `fruit:metadata = stream`: the server keeps what a Mac stores beside a file, so Restore brings tags and extended attributes too.
- `recycle`: deleted items are kept, and the app shows them.
- `recycle:repository`: where the app looks for them.
- `recycle:keeptree`: a deleted item stays under its folder's path, so it shows in that folder.
- `recycle:versions`: every deletion of a name is kept, not only the last.
- `recycle:touch`, `recycle:touch_mtime`: the time of deletion is recorded, and the item keeps its own date.
- `recycle:directory_mode`: everyone who uses the share can see what was deleted, not only who deleted it.
- `recycle:exclude`, `recycle:exclude_dir`: a cancelled restore leaves nothing in the recycle folder. `*.tmp` keeps every temporary file out; to keep only the app's own out, use `.smb-history-*.tmp` there too.

A share that contains nested filesystems, each with its own snapshots (child ZFS datasets, for example), also needs `shadow:snapdirseverywhere = yes`; without it, folders inside a nested one show no history. Add `shadow:crossmountpoints = yes` only where the snapshots sit above a mount point.

On a filesystem that can clone data (ZFS with block cloning, Btrfs), restoring a large file takes as long as a small one.
