import AppKit
import SMBHistoryCore
import SwiftUI

/// What the window says when the app was opened without an item: the network drives that are connected, to
/// open one at its top, and a way to choose any file or folder on one.
struct ChooserView: View {
    let open: (URL) -> Void
    let choose: () -> Void

    @State private var drives = MountedShares.list()

    var body: some View {
        VStack(spacing: 12) {
            if drives.isEmpty {
                Image(systemName: "externaldrive.connected.to.line.below")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text("Choose a file or folder on a network drive")
                    .foregroundStyle(.secondary)
                Button("Choose…", action: choose)
                    .accessibilityLabel("Choose")
                    .help("Choose a file or folder")
            } else {
                VStack(spacing: 0) {
                    ForEach(drives) { drive in
                        if drive.id != drives.first?.id { Divider().padding(.leading, 42) }
                        DriveRow(drive: drive) { open(drive.url) }
                    }
                }
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .frame(maxWidth: 320)
                // The other way in, for an item deeper down: kept quiet, since a drive is the usual start.
                Button("Choose a file or folder instead…", action: choose)
                    .buttonStyle(.link)
                    .font(.callout)
                    .accessibilityLabel("Choose")
                    .help("Choose a file or folder")
            }
        }
        .padding()
        .frame(minWidth: 480, maxWidth: .infinity, minHeight: 300, maxHeight: .infinity)
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            open(url)
            return true
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in drives = MountedShares.list() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in drives = MountedShares.list() }
    }
}

/// One connected drive: the whole row is the button, with the arrow of a row that leads on, as in System Settings.
private struct DriveRow: View {
    let drive: MountedShares.Drive
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: drive.url.path))
                    .resizable()
                    .frame(width: 24, height: 24)
                Text(drive.name)
                Spacer()
                Text(drive.server)
                    .foregroundStyle(.secondary)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .accessibilityLabel(drive.name)
        .help("Open \(drive.name)")
    }
}
