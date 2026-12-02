import AppKit
import SMBHistoryCore
import SwiftUI

/// The bottom bar. Idle, or after a copy: what the last copy came to at the left (it stays until the next copy
/// starts) and the two buttons at the right. While copying: the progress at the left and Cancel at the right.
struct ActionBar: View {
    let model: ItemModel

    var body: some View {
        HStack(spacing: 12) {
            switch model.copy {
            case .copying(let progress, let name):
                copying(progress: progress, name: name)
            default:
                outcome
                    .frame(maxWidth: .infinity, alignment: .leading)
                buttons
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 44)
    }

    // MARK: Buttons

    @ViewBuilder private var buttons: some View {
        Button("Copy") { Self.copyToClipboard(model) }
            .disabled(!model.canCopy)
            .accessibilityLabel("Copy")
            .help("Copy this version so it can be pasted in Finder")
        Button("Restore") { Self.restoreToShare(model) }
            .disabled(!model.canCopy)
            .accessibilityLabel("Restore")
            .help("Put this version back in its folder, beside what is there now")
        Button("Save to Downloads") { Self.restoreAsCopy(model) }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(!model.canCopy)
            .accessibilityLabel("Save to Downloads")
            .help("Save a copy of this version in Downloads")
    }

    /// Stages what is selected at the picked date and puts it on the pasteboard, ready to paste in Finder.
    static func copyToClipboard(_ model: ItemModel) {
        Task {
            let urls = await model.copyToClipboard()
            guard !urls.isEmpty else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects(urls as [NSURL])
        }
    }

    static func restoreAsCopy(_ model: ItemModel) {
        Task { await model.restoreAsCopy() }
    }

    static func restoreToShare(_ model: ItemModel) {
        Task { await model.restoreToShare() }
    }

    // MARK: Copying

    @ViewBuilder private func copying(progress: CopyProgress, name: String) -> some View {
        // The name and the bar on one row, the figures under them.
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 10) {
                Text(name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 200, alignment: .leading)
                    .fixedSize(horizontal: true, vertical: false)
                ProgressView(value: progress.fraction)
                    .accessibilityLabel("Copying \(name)")
                    .accessibilityValue(progress.line)
                    .help("Copying \(name)")
            }
            Text(progress.line)
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        Button("Cancel") { model.cancelCopy() }
            .accessibilityLabel("Cancel")
            .help("Stop copying")
    }

    // MARK: Outcome of the last copy

    @ViewBuilder private var outcome: some View {
        switch model.copy {
        case .saved(let urls, _):
            HStack(spacing: 6) {
                Image(systemName: "checkmark").foregroundStyle(.green).accessibilityHidden(true)
                Text("Saved \(urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) items")")
                    .lineLimit(1)
                    .truncationMode(.middle)
                Button("Show") { NSWorkspace.shared.activateFileViewerSelecting(urls) }
                    .buttonStyle(.link)
                    .fixedSize()
                    .accessibilityLabel("Show in Finder")
                    .help("Show the saved copy in Downloads")
            }
        case .restored(let urls):
            HStack(spacing: 6) {
                Image(systemName: "checkmark").foregroundStyle(.green).accessibilityHidden(true)
                Text("Restored \(urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) items")")
                    .lineLimit(1)
                    .truncationMode(.middle)
                Button("Show") { NSWorkspace.shared.activateFileViewerSelecting(urls) }
                    .buttonStyle(.link)
                    .fixedSize()
                    .accessibilityLabel("Show in Finder")
                    .help("Show the restored copy in Finder")
            }
        case .copied(let urls):
            HStack(spacing: 6) {
                Image(systemName: "checkmark").foregroundStyle(.green).accessibilityHidden(true)
                Text("Copied \(urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) items")")
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help("Paste it in Finder")
            }
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle")
                .foregroundStyle(.red)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(message)
        case .idle, .copying:
            Color.clear.frame(height: 1)
        }
    }
}
