import AppKit
import SMBHistoryCore
import SwiftUI
import UniformTypeIdentifiers

/// How a folder's items are shown: Finder's icon view or its list view. One setting for the whole app.
enum FolderViewStyle: String {
    case icons
    case list

    static let storageKey = "folderViewStyle"
}

/// What the icon grid and the list both draw and do for an item, so the two cannot drift apart.
enum FolderItemLook {
    /// The system icon for the kind of item, chosen from its name so no file on the share is read for it.
    static func icon(for entry: Entry) -> NSImage {
        NSWorkspace.shared.icon(for: type(of: entry))
    }

    /// "Folder", "Plain Text Document"; "Document" when the system has no name for the type.
    @MainActor static func kind(of item: FolderItem) -> String {
        let key = item.entry.isDirectory ? "" : (item.entry.name as NSString).pathExtension.lowercased()
        if let cached = kinds[key] { return cached }
        let text = type(of: item.entry).localizedDescription ?? "Document"
        kinds[key] = text
        return text
    }

    @MainActor private static var kinds: [String: String] = [:]

    private static func type(of entry: Entry) -> UTType {
        entry.isDirectory ? .folder : UTType(filenameExtension: (entry.name as NSString).pathExtension) ?? .data
    }

    /// Size as Finder's list shows it; "--" for a folder.
    static func size(of entry: Entry) -> String {
        entry.isDirectory ? "--" : ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file)
    }

    /// Opens the item; a deleted one has no history to open, so it toggles the preview instead.
    @MainActor static func activate(_ item: FolderItem, in model: ItemModel, preview: Binding<URL?>) {
        guard item.isDeleted else { return model.open(item.id) }
        model.select([item.id])
        togglePreview(of: [item.entry], in: model, preview: preview)
    }

    /// Space: shows the first of the entries in Quick Look, or closes it. An earlier date is made readable first.
    @MainActor static func togglePreview(of entries: [Entry], in model: ItemModel, preview: Binding<URL?>) {
        guard preview.wrappedValue == nil, let first = entries.first else { return preview.wrappedValue = nil }
        Task {
            if await model.makeReadable(entries) { preview.wrappedValue = first.url }
        }
    }
}

/// One line of the context menu, or a divider when it has no title.
struct FolderMenuEntry: Identifiable {
    let id: Int
    var title: String?
    var isEnabled = true
    var action: @MainActor () -> Void = {}
}

/// The context menu of one row or of a selection: items, and in the list versions of files. A right-click on a
/// row outside the selection acts on that row alone, as in Finder; the caller passes which rows the click is about.
/// The list shows it as a SwiftUI menu and the icon view as an `NSMenu`, from the same entries.
struct FolderItemMenu: View {
    let model: ItemModel
    let ids: Set<String>
    let preview: Binding<URL?>

    var body: some View {
        ForEach(Self.entries(model: model, ids: ids, preview: preview)) { entry in
            if let title = entry.title {
                Button(title, action: entry.action).disabled(!entry.isEnabled)
            } else {
                Divider()
            }
        }
    }

    @MainActor static func entries(model: ItemModel, ids: Set<String>, preview: Binding<URL?>) -> [FolderMenuEntry] {
        let items = model.shown.items.filter { ids.contains($0.id) }
        let versions = model.shown.shownVersions.filter { ids.contains($0.id) }
        guard !items.isEmpty || !versions.isEmpty else { return [] }
        var entries: [FolderMenuEntry] = []
        func add(_ title: String?, enabled: Bool = true, _ action: @escaping @MainActor () -> Void = {}) {
            entries.append(FolderMenuEntry(id: entries.count, title: title, isEnabled: enabled, action: action))
        }
        let only = items.count == 1 && versions.isEmpty ? items.first : nil
        let target = { if model.shown.selection != ids { model.select(ids) } }
        if let only, !only.isDeleted {
            add(only.entry.isDirectory ? "Open" : "Show Earlier Versions") { model.open(only.id) }
        }
        add("Quick Look") {
            target()
            preview.wrappedValue = nil
            FolderItemLook.togglePreview(of: items.map(\.entry) + versions.map(\.entry), in: model, preview: preview)
        }
        add(nil)
        // Copies are of an earlier date, of a deleted item or of a version; Now's own items have nothing to bring back.
        let canCopy = !versions.isEmpty || items.contains(where: \.isDeleted) || model.shown.picked != .now
        add("Restore", enabled: canCopy) {
            target()
            ActionBar.restoreToShare(model)
        }
        add("Save to Downloads", enabled: canCopy) {
            target()
            ActionBar.restoreAsCopy(model)
        }
        add("Copy", enabled: canCopy) {
            target()
            ActionBar.copyToClipboard(model)
        }
        if let only, !only.isDeleted, !only.noLongerHere, !model.shown.isDeletedNow {
            add(nil)
            add("Show in Finder") {
                let folder = model.share.mountURL.appendingPathComponent(model.shown.path, isDirectory: true)
                NSWorkspace.shared.activateFileViewerSelecting([folder.appendingPathComponent(only.name)])
            }
        }
        return entries
    }
}
