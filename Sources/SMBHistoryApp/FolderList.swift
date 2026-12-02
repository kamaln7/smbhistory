import AppKit
import QuickLook
import SMBHistoryCore
import SwiftUI

/// One row of the list: an item of the folder, or one earlier version of a file, listed under it.
struct FolderListRow: Identifiable {
    enum Content {
        case item(FolderItem)
        case version(VersionItem)
    }

    let content: Content
    /// The versions of a file, newest first; empty for every other row.
    let children: [FolderListRow]

    var id: String {
        switch content {
        case .item(let item): item.id
        case .version(let version): version.id
        }
    }

    var entry: Entry {
        switch content {
        case .item(let item): item.entry
        case .version(let version): version.entry
        }
    }

    // Column values for the table's sort descriptors. The table sorts nothing itself: `FolderList.rows` orders
    // the items by them, and the versions of a file stay newest first whatever the order.
    var sortName: String { entry.name }
    var sortModified: Date { entry.modified }
    var sortSize: Int64 { entry.size }
    @MainActor var sortKind: String {
        if case .item(let item) = content { FolderItemLook.kind(of: item) } else { "" }
    }
}

/// A folder's contents as of the picked date, as Finder's list view: name, date modified, size and kind. Folders
/// do not expand in place; they open the way they do in the icon view. A file that has earlier versions expands
/// to them, newest first, with the one the picked date shows marked.
struct FolderList: View {
    let model: ItemModel
    @State private var sortOrder = [KeyPathComparator(\FolderListRow.sortName)]
    @State private var previewURL: URL?

    var body: some View {
        // Drawn again each minute, so "Deleted 9 min. ago" keeps time.
        TimelineView(.everyMinute) { _ in content(now: Date()) }
    }

    private func content(now: Date) -> some View {
        let screen = model.shown
        return Table(of: FolderListRow.self, selection: Binding(get: { screen.selection }, set: { model.select($0) }), sortOrder: $sortOrder) {
            TableColumn("Name", value: \.sortName) { row in
                switch row.content {
                case .item(let item): itemName(item, now: now)
                case .version(let version): versionName(version, now: now)
                }
            }
            .width(min: 160, ideal: 230)
            TableColumn("Date Modified", value: \.sortModified) { row in
                Text(FriendlyDate.modified(row.entry.modified, now: now, calendar: model.calendar, locale: .current))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .width(min: 120, ideal: 200, max: 220)
            TableColumn("Size", value: \.sortSize) { row in
                Text(FolderItemLook.size(of: row.entry))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .width(min: 60, ideal: 72, max: 90)
            TableColumn("Kind", value: \.sortKind) { row in
                if case .item(let item) = row.content {
                    Text(FolderItemLook.kind(of: item))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .width(min: 70, ideal: 100)
        } rows: {
            ForEach(rows(of: screen)) { row in
                if row.children.isEmpty {
                    TableRow(row)
                } else {
                    DisclosureTableRow(row, isExpanded: expansion(of: row.id, in: screen)) {
                        ForEach(row.children) { TableRow($0) }
                    }
                }
            }
        }
        .alternatingRowBackgrounds(.enabled)
        .contextMenu(forSelectionType: FolderListRow.ID.self) { ids in
            FolderItemMenu(model: model, ids: ids, preview: $previewURL)
        } primaryAction: { ids in
            // Double-click, or Return.
            if let item = model.shown.items.first(where: { ids.contains($0.id) }) {
                FolderItemLook.activate(item, in: model, preview: $previewURL)
            } else if let version = model.shown.shownVersions.first(where: { ids.contains($0.id) }) {
                model.openVersion(version.id)
            }
        }
        .onKeyPress(.space) {
            FolderItemLook.togglePreview(of: screen.selectedEntries, in: model, preview: $previewURL)
            return .handled
        }
        .quickLookPreview($previewURL, in: quickLookURLs(of: screen))
        // Versions are only drawn here; they cannot stay selected in the icon view.
        .onDisappear { model.clearVersionSelection() }
        .accessibilityLabel("Contents")
        .help("Contents of the folder")
    }

    private func itemName(_ item: FolderItem, now: Date) -> some View {
        HStack(spacing: 6) {
            Image(nsImage: FolderItemLook.icon(for: item.entry))
                .resizable()
                .frame(width: 16, height: 16)
                .opacity(item.isDimmed ? 0.5 : 1)
            Text(item.name)
                .foregroundStyle(item.isDimmed ? .secondary : .primary)
                .lineLimit(1)
                .truncationMode(.middle)
            // "Deleted" is said in words, since it carries a time; "Changed" is a dot at the end of the column.
            if item.differsFromNow {
                Spacer(minLength: 4)
                Circle()
                    .fill(.tint)
                    .frame(width: 7, height: 7)
            } else if let caption = item.caption(now: now, locale: .current) {
                Text(caption)
                    .foregroundStyle(item.isDimmed ? .tertiary : .secondary)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(item.label(now: now, locale: .current))
        .help(item.tooltip(now: now, calendar: model.calendar, locale: .current))
    }

    /// A version: the date it is known by beside a clock; the one the picked date shows is semibold and ticked.
    private func versionName(_ version: VersionItem, now: Date) -> some View {
        let shown = version.version.isShown
        let title = version.title(now: now, calendar: model.calendar, locale: .current)
        return HStack(spacing: 6) {
            Image(systemName: "clock")
                .imageScale(.small)
                .foregroundStyle(.secondary)
                .frame(width: 16, height: 16)
            Text(title)
                .fontWeight(shown ? .semibold : .regular)
                .lineLimit(1)
                .truncationMode(.middle)
            if shown {
                Image(systemName: "checkmark")
                    .imageScale(.small)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Shown")
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(version.label(now: now, calendar: model.calendar, locale: .current))
        .accessibilityValue(shown ? "Shown" : "")
        .help(version.label(now: now, calendar: model.calendar, locale: .current))
    }

    /// Whether a file's versions show, kept by the screen so it lasts while the date changes.
    private func expansion(of id: String, in screen: Screen) -> Binding<Bool> {
        Binding(get: { screen.expanded.contains(id) }, set: { model.setExpanded(id, $0) })
    }

    /// The urls Quick Look pages through: the selected rows' files, each once.
    private func quickLookURLs(of screen: Screen) -> [URL] {
        var seen = Set<URL>()
        return screen.selectedEntries.map(\.url).filter { seen.insert($0).inserted }
    }

    /// The items in the order of the column last sorted by, each file followed by its versions.
    private func rows(of screen: Screen) -> [FolderListRow] {
        let order = sortOrder.first
        let key: FolderSortKey
        switch order?.keyPath {
        case \FolderListRow.sortModified: key = .dateModified
        case \FolderListRow.sortSize: key = .size
        case \FolderListRow.sortKind: key = .kind
        default: key = .name
        }
        let items = FolderItem.ordered(screen.items, by: key, ascending: order?.order != .reverse) { FolderItemLook.kind(of: $0) }
        return items.map { item in
            FolderListRow(
                content: .item(item), children: screen.versionRows(of: item).map { FolderListRow(content: .version($0), children: []) })
        }
    }
}
