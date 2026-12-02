# Showing history inside Finder: what was tried

SMB History is a window of its own, opened from Finder's **Show Earlier Versions…**. This records why it is not a location inside Finder, and what would have to change for that to be worth revisiting. Everything below was measured on macOS 26.6 with throwaway builds signed by a local self-signed certificate (no Apple developer team).

## Decision

Keep the window. Do not ship a File Provider or FSKit extension.

The design that would have justified one is a file that appears as itself (its own name and icon) and expands in Finder to its earlier versions. File Provider cannot show that, and the remaining benefit (a mirror of the share with two extra menu items) duplicates what the window's list view already does with disclosure triangles.

## File Provider (`NSFileProviderReplicatedExtension`)

What works without a paid developer account:

- A domain registers and appears under Locations and in `~/Library/CloudStorage`, once the user turns the provider on in System Settings › General › Login Items & Extensions › File Providers. Until then every access fails with `NSFileProviderErrorDomainDisabled` (-2011) and listing the folder times out. Removing and re-adding the domain keeps the switch on.
- Items are dataless placeholders fetched on open, and can be read-only (no write capabilities); Finder then draws its small lock badge on each icon.
- Custom context-menu items declared under `NSExtensionFileProviderActions` appear in Finder's menu. Whether a click reaches the extension was not confirmed.
- `taskgated-helper` logs "no eligible provisioning profiles" for the app and the extension; it did not stop anything above.

What does not work:

- **A folder cannot carry a file's icon.** A folder item named `Report.txt` expands to its children but is drawn as a plain folder.
  - The classic custom icon (`com.apple.FinderInfo` custom-icon flag plus an `Icon\r` child with a resource fork), supplied through `extendedAttributes`, is discarded: the system writes its own `FinderInfo` and drops the resource fork.
  - `NSWorkspace.setIcon(_:forFile:)` on the folder, which is what Get Info does, is refused.
  - macOS 26's folder symbols (`com.apple.icon.folder#S` holding `{"sym":…}` or `{"emoji":…}`) arrive on the folder intact, and the system sets the custom-icon flag itself, but Finder still draws a plain folder.
  - A package type would get a document icon, but Finder does not expand packages.
- Finder hid the name extensions of every item in the test. The item's file-system flags (path extension hidden) were not supplied; supplying them was not tried.
- After `reimportItems(below:)` on a read-only domain the system treats what is on disk as local additions and tries to create them through the extension. Do not call it; re-adding the domain is the clean reset.

Not tested: whether the sandboxed extension can read the share or the capture mounts, thumbnails, decorations.

## FSKit

Not built. Its entitlements (`com.apple.developer.fskit.fsmodule`) need a provisioning profile, so it is out of reach without a paid developer team (per the build notes of an open-source FSKit app; not verified first-hand). It would give a volume with a chosen name and a tree of our own, but no on-demand visuals, and a folder there has the same icon problem.

## The capture mounts themselves

Each capture is already a read-only smbfs mount. The client names such a volume `<share>@GMT-YYYY.MM.DD-HH.MM.SS` (UTC) whatever the mount point is called, and it is not renamable. Opening one in Finder is the cheapest way to browse a date natively; it shows the server's real tree only.

## A local folder of links

Rejected: Finder copies a link, not the file it points to.
