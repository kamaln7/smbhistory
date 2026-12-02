import SMBHistoryCore
import SwiftUI

/// The whole window: the dates in a sidebar, what they hold beside it, and the actions along the bottom.
struct ItemView: View {
    let model: ItemModel
    @AppStorage(FolderViewStyle.storageKey) private var style = FolderViewStyle.icons

    var body: some View {
        NavigationSplitView(columnVisibility: .constant(.all)) {
            DateList(model: model)
                .navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 240)
        } detail: {
            VStack(spacing: 0) {
                Detail(model: model)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                ActionBar(model: model)
            }
        }
        .frame(minWidth: 560, minHeight: 340)
        // The window keeps its title for the Window menu and Mission Control; the title bar shows the path instead.
        .navigationTitle(model.title)
        .toolbar(removing: .sidebarToggle)
        .toolbar(removing: .title)
        .toolbar {
            // The path is the title: it sits bare in the title bar, without a control's backing.
            ToolbarItem(placement: .navigation) {
                PathBar(segments: model.pathSegments, shareIcon: PathBar.icon(of: model.share)) { model.openAncestor($0) }
                    .padding(.trailing, 10)
            }
            .sharedBackgroundVisibility(.hidden)
            // Only a folder has anything to switch.
            if model.shown.kind == .folder {
              ToolbarItem(placement: .primaryAction) {
                Picker("View", selection: $style) {
                    Image(systemName: "square.grid.2x2")
                        .accessibilityLabel("as Icons")
                        .help("as Icons")
                        .tag(FolderViewStyle.icons)
                    Image(systemName: "list.bullet")
                        .accessibilityLabel("as List")
                        .help("as List")
                        .tag(FolderViewStyle.list)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityLabel("View")
                .help("How to show the items")
              }
            }
        }
    }
}

/// The sidebar: Now, then the earlier states grouped by day, newest first.
private struct DateList: View {
    let model: ItemModel

    var body: some View {
        // Drawn again each minute, so "1 hour ago" keeps time.
        TimelineView(.everyMinute) { _ in content(now: Date()) }
    }

    private func content(now: Date) -> some View {
        let screen = model.shown
        return List(selection: Binding(
            get: { screen.picked },
            set: { if let moment = $0 { model.pick(moment) } }
        )) {
            if screen.hasNowRow {
                Label("Now", systemImage: "circle.fill")
                    .tag(Moment.now)
                    .accessibilityLabel("Now")
            }
            ForEach(screen.days) { day in
                Section(day.title(now: now, calendar: model.calendar, locale: .current)) {
                    ForEach(day.rows) { row in
                        let time = row.time(calendar: model.calendar, locale: .current)
                        Label {
                            // Today's dates read as how long ago, with the time of day under it.
                            if let date = row.moment.date, model.calendar.isDate(date, inSameDayAs: now) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(RelativeDates.text(for: date, relativeTo: now, calendar: model.calendar, locale: .current).relative)
                                    Text(time)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            } else {
                                Text(time)
                            }
                        } icon: {
                            Image(systemName: "clock")
                        }
                            .tag(row.moment)
                            .accessibilityLabel(row.full(now: now, calendar: model.calendar, locale: .current))
                    }
                }
            }
            if screen.isLoading && screen.failure == nil {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity)
                    .selectionDisabled()
                    .accessibilityLabel("Looking for earlier dates")
                    .help("Looking for earlier dates")
            }
        }
        .listStyle(.sidebar)
        .accessibilityLabel("Dates")
        .help("Pick a date")
    }
}

/// The content for the picked date, or why there is none.
private struct Detail: View {
    let model: ItemModel

    var body: some View {
        switch model.pane {
        case .loading:
            ProgressView()
                .accessibilityLabel("Loading")
                .help("Loading")
        case .failed(let message, let canRetry):
            VStack(spacing: 10) {
                Label(message, systemImage: "exclamationmark.triangle")
                if canRetry {
                    Button("Retry") { model.retry() }
                        .accessibilityLabel("Retry")
                        .help("Try again")
                }
            }
            .foregroundStyle(.secondary)
            .padding()
        case .empty(let message):
            // A quiet line, not a headline: there is simply nothing older to show.
            Text(message)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding()
        case .content:
            VStack(spacing: 0) {
                if model.shown.isDeletedNow { DeletedBanner(model: model) }
                if model.shown.kind == .file {
                    // Always in the tree while a file is shown: another date changes its item, it is not rebuilt.
                    ReadableFilePreview(model: model, entry: model.shown.fileEntry)
                } else {
                    FolderContents(model: model)
                }
            }
        }
    }
}

/// Above the content of a folder or file that is gone from the share: it says so once, instead of every item.
private struct DeletedBanner: View {
    let model: ItemModel

    var body: some View {
        let isFolder = model.shown.kind == .folder
        HStack {
            Label(isFolder ? "This folder has been deleted" : "This file has been deleted", systemImage: "trash")
                .accessibilityAddTraits(.isStaticText)
            Spacer()
            if isFolder {
                Button("Restore Folder") { Task { await model.restoreFolderToShare() } }
                    .buttonStyle(.bordered)
                    .disabled(!model.canRestoreFolder)
                    .accessibilityLabel("Restore Folder")
                    .help("Put this folder back where it was")
                Button("Save Folder to Downloads") { Task { await model.restoreFolder() } }
                    .buttonStyle(.bordered)
                    .disabled(!model.canRestoreFolder)
                    .accessibilityLabel("Save Folder to Downloads")
                    .help("Save a copy of this folder in Downloads")
            }
        }
        .padding(10)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
        .padding([.horizontal, .top], 12)
    }
}

/// The file as of the picked date, shown once that date can be read; until then the last one stays.
private struct ReadableFilePreview: View {
    let model: ItemModel
    let entry: Entry?
    @State private var url: URL?

    var body: some View {
        FilePreview(url: url)
            .task(id: entry?.url) {
                guard let entry, await model.makeReadable([entry]), !Task.isCancelled else { return }
                url = entry.url
            }
    }
}

/// A folder's items in the style the user chose: icons or list.
private struct FolderContents: View {
    let model: ItemModel
    @AppStorage(FolderViewStyle.storageKey) private var style = FolderViewStyle.icons

    var body: some View {
        switch style {
        case .icons: FolderGrid(model: model)
        case .list: FolderList(model: model)
        }
    }
}
