import Foundation

/// One line of the date list: Now, or a state the item was in, dated by the newest capture that holds it.
public struct Row: Hashable, Identifiable, Sendable {
    public let moment: Moment

    public var id: Moment { moment }

    /// The time of day: "2:00 AM"; "Now" for Now.
    public func time(calendar: Calendar, locale: Locale) -> String {
        guard let date = moment.date else { return "Now" }
        return FriendlyDate.time(date, calendar: calendar, locale: locale)
    }

    /// The whole date, for what has to be understood out of context: "Yesterday, 11:00 PM"; "Now" for Now.
    public func full(now: Date, calendar: Calendar, locale: Locale) -> String {
        guard let date = moment.date else { return "Now" }
        return FriendlyDate.full(date, now: now, calendar: calendar, locale: locale)
    }
}

/// The earlier states that fall on one calendar day, newest first.
public struct DaySection: Hashable, Identifiable, Sendable {
    /// The start of the day.
    public let day: Date
    public let rows: [Row]

    public var id: Date { day }

    /// "Today", "Yesterday", "Wednesday", "14 November".
    public func title(now: Date, calendar: Calendar, locale: Locale) -> String {
        FriendlyDate.day(day, now: now, calendar: calendar, locale: locale)
    }

    /// Groups rows, newest first, by calendar day; Now belongs to no day.
    static func group(_ rows: [Row], calendar: Calendar) -> [DaySection] {
        var sections: [DaySection] = []
        for row in rows {
            guard let date = row.moment.date else { continue }
            let day = calendar.startOfDay(for: date)
            if let last = sections.last, last.day == day {
                sections[sections.count - 1] = DaySection(day: day, rows: last.rows + [row])
            } else {
                sections.append(DaySection(day: day, rows: [row]))
            }
        }
        return sections
    }
}

/// One item of a folder's grid: as of the picked date, or at Now deleted from the folder.
public struct FolderItem: Hashable, Identifiable, Sendable {
    /// Where to read it: on the capture's mount, on the live share at Now, or inside the trash.
    public let entry: Entry
    /// It existed then but is not in the folder today.
    public let noLongerHere: Bool
    /// It is in the folder today too, but not as it was then: by the rule that tells two dates apart.
    public var differsFromNow = false

    /// The name, except for a deleted item: several copies of one name are different items, so its own location.
    public var id: String { isDeleted ? entry.url.path : entry.name }
    public var name: String { entry.name }
    /// It is in the share's trash.
    public var isDeleted: Bool {
        if case .deleted = entry.kind { true } else { false }
    }
    /// Drawn dimmed: it is not in the folder today, only recoverable. Whatever says "Deleted" looks the same.
    public var isDimmed: Bool { isDeleted || noLongerHere }
    /// When it was deleted, if the server recorded it (not for folders).
    public var deletedAt: Date? {
        if case .deleted(let at) = entry.kind { at } else { nil }
    }
}

/// One screen of the window: a file or a folder, its dates, and what is picked in them.
///
/// The dates are read newest first, a few at a time. A date is listed only once it and every newer date has
/// been read, so the list only ever grows downward and a row never changes its date.
public struct Screen: Identifiable, Sendable {
    public enum Kind: Sendable { case file, folder }

    public enum ClickMode: Sendable { case replace, toggle, extend }

    public let id = UUID()
    public let kind: Kind
    /// The item's path relative to the share root; "" for the share root itself.
    public let path: String
    /// Now when it exists, then each earlier state, newest first.
    public private(set) var rows: [Row] = []
    /// The row whose content is shown. Nil until there is something to show.
    public private(set) var picked: Moment?
    /// A folder's contents as of the picked date: folders first, then by name.
    public private(set) var items: [FolderItem] = []
    /// Ids of the selected rows: items, and in the list the versions under expanded files.
    public private(set) var selection: Set<String> = []
    /// Ids of the files whose versions the list shows. Kept while the dates change.
    public private(set) var expanded: Set<String> = []
    public private(set) var isLoading = true
    public private(set) var failure: HistoryError?

    /// What one date held: nothing (skipped when it could not be read), or the item with its comparable state.
    enum Reading: Sendable {
        case skipped
        case absent
        /// `entries` is the folder's contents, or the one file; `state` is what must match for "unchanged".
        case present(entries: [Entry], state: [String: Fingerprint])
    }

    /// The consecutive dates that held the same state, folded in as the dates are read.
    private struct Folding: Sendable {
        var resolved = 0
        var starts: [Moment] = []
        var runOf: [Moment: Moment] = [:]
        var current: [String: Fingerprint]?
        /// Each file's distinct states over the dates read so far, newest first.
        var versions: [String: [VersionRun]] = [:]
    }

    /// A stretch of dates, as positions in `moments`, over which one file did not change; it may have been gone for some of them.
    private struct VersionRun: Sendable {
        let entry: Entry
        let newest: Int
        var oldest: Int
    }

    private let calendar: Calendar
    /// The date to pick when it has been read and held the item (carried over from the screen it was opened from).
    private let wanted: Moment?
    private var moments: [Moment] = [.now]
    private var momentsAreKnown = false
    private var reads: [Moment: Reading] = [:]
    private var folding = Folding()
    private var anchor: String?
    private var focus: String?
    private var trash: [Entry] = []
    private var trashItems: [Entry] = []
    /// Where `picked` sits in `moments`.
    private var pickedIndex: Int?

    init(kind: Kind, path: String, wanted: Moment?, calendar: Calendar) {
        self.kind = kind
        self.path = path
        self.wanted = wanted
        self.calendar = calendar
    }

    /// The item's own name; "" for the share root.
    public var name: String { Self.name(of: path) }

    /// The folder whose listings tell the item's history: the item for a folder, its parent for a file.
    var listingFolder: String { kind == .folder ? path : Self.parent(of: path) }

    /// Whether Now has been read.
    public var nowIsRead: Bool { reads[.now] != nil }

    public var existsNow: Bool {
        if case .present? = reads[.now] { return true }
        return false
    }

    /// This folder or file is not on the share now: it was deleted. Known once Now has been read.
    public var isDeletedNow: Bool { nowIsRead && !existsNow }

    public var hasEarlierStates: Bool { rows.contains { $0.moment != .now } }

    /// Enough is known to show this screen: a row is picked, it failed, or it has been read to the end.
    public var hasSomethingToShow: Bool { picked != nil || failure != nil || !isLoading }

    /// Whether the list starts with the Now row.
    public var hasNowRow: Bool { rows.first?.moment == .now }

    /// The earlier states, newest first, one section per calendar day.
    public var days: [DaySection] { DaySection.group(rows, calendar: calendar) }

    /// The file as of the picked date.
    public var fileEntry: Entry? {
        guard kind == .file, let picked, case .present(let entries, _)? = reads[picked] else { return nil }
        return entries.first
    }

    public var selectedItems: [FolderItem] { items.filter { selection.contains($0.id) } }

    /// The versions of the expanded files, as the list shows them under each file, newest first.
    public var shownVersions: [VersionItem] {
        guard !expanded.isEmpty else { return [] }
        return items.filter { expanded.contains($0.id) }.flatMap { versionRows(of: $0) }
    }

    public var selectedVersions: [VersionItem] { shownVersions.filter { selection.contains($0.id) } }

    /// Everything selected that has a file to act on: the items, then the versions.
    public var selectedEntries: [Entry] { selectedItems.map(\.entry) + selectedVersions.map(\.entry) }

    /// The distinct states of a file over the dates read so far, newest first: consecutive dates that held it
    /// unchanged are one state, dated by the newest of them (Now when it is the current one). A date on which
    /// the file was absent ends a state. Empty unless the file has two or more.
    public func versions(of name: String) -> [FileVersion] {
        guard let runs = folding.versions[name], runs.count > 1 else { return [] }
        return runs.map { run in
            FileVersion(
                moment: moments[run.newest], entry: run.entry,
                isShown: pickedIndex.map { run.newest <= $0 && $0 <= run.oldest } ?? false)
        }
    }

    /// The rows under a file of the list: its versions, newest first. None for a folder, and for a deleted
    /// copy unless it is the newest one of a name that is not here now (the versions are those of the name).
    public func versionRows(of item: FolderItem) -> [VersionItem] {
        guard !item.entry.isDirectory else { return [] }
        if item.isDeleted, items.first(where: { $0.name == item.name && !$0.entry.isDirectory })?.id != item.id { return [] }
        return versions(of: item.name).map { VersionItem(parent: item.id, version: $0) }
    }

    /// Whether the share's trash holds something deleted from this folder, and Now shows it.
    public var hasTrashItems: Bool { !trashItems.isEmpty }

    /// What Copy and Save to Downloads act on in a folder: at Now the selected deleted items, and
    /// otherwise everything selected as of the picked date.
    public var itemsToCopy: [FolderItem] {
        picked == .now ? selectedItems.filter(\.isDeleted) : selectedItems
    }

    // MARK: Reading

    mutating func record(_ moment: Moment, _ result: Result<[Entry], HistoryError>) {
        switch result {
        case .success(let entries): reads[moment] = reading(of: entries)
        case .failure(.notPresent): reads[moment] = .absent
        case .failure: reads[moment] = .skipped
        }
        if moment == .now { refreshTrash() }
    }

    /// What the share's trash holds for this folder (an unreadable trash is none). Shown with Now.
    mutating func setTrash(_ entries: [Entry]) {
        guard kind == .folder else { return }
        trash = entries
        refreshTrash()
        if picked == .now { refreshItems() }
    }

    mutating func setCaptures(_ captures: [Capture]) {
        moments = [.now] + captures.map(Moment.capture)
        momentsAreKnown = true
        advance()
    }

    mutating func finish() {
        isLoading = false
        advance()
    }

    mutating func fail(_ error: HistoryError) {
        failure = error
        isLoading = false
    }

    /// Forgets everything read, to start over.
    mutating func reset() {
        rows = []
        picked = nil
        pickedIndex = nil
        items = []
        trash = []
        trashItems = []
        isLoading = true
        failure = nil
        moments = [.now]
        momentsAreKnown = false
        reads = [:]
        folding = Folding()
    }

    /// Lists the dates whose predecessors have all been read, and picks a row when there is a right one.
    mutating func advance() {
        while folding.resolved < moments.count, let read = reads[moments[folding.resolved]] {
            let moment = moments[folding.resolved]
            let position = folding.resolved
            folding.resolved += 1
            switch read {
            case .skipped:
                break
            case .absent:
                // Gone for a while and back as it was is the same state: an absence starts no new row.
                break
            case .present(let entries, let state):
                foldVersions(of: entries, at: position)
                if state == folding.current, let run = folding.starts.last {
                    folding.runOf[moment] = run
                } else {
                    folding.starts.append(moment)
                    folding.runOf[moment] = moment
                }
                folding.current = state
            }
        }
        rows = folding.starts.map { Row(moment: $0) }
        settlePick()
    }

    /// Adds one date, the next newest, to each file's states: a file of the same size and modification date as its
    /// newest state extends it (a copy put back after a deletion is the same version), a changed one starts a new one.
    private mutating func foldVersions(of entries: [Entry], at position: Int) {
        var held = Set<String>()
        for entry in entries where !entry.isDirectory && held.insert(entry.name).inserted {
            let last = folding.versions[entry.name]?.last
            if let last, last.entry.size == entry.size, last.entry.modified == entry.modified {
                folding.versions[entry.name]![folding.versions[entry.name]!.count - 1].oldest = position
            } else {
                folding.versions[entry.name, default: []].append(VersionRun(entry: entry, newest: position, oldest: position))
            }
        }
    }

    // MARK: Picking and selecting

    /// Picks a listed row.
    mutating func pick(_ moment: Moment) {
        guard rows.contains(where: { $0.moment == moment }) else { return }
        picked = moment
        pickedIndex = moments.firstIndex(of: moment)
        refreshItems()
    }

    /// Shows or hides a file's versions in the list. Hiding drops them from the selection.
    mutating func setExpanded(_ id: String, _ isExpanded: Bool) {
        if isExpanded {
            expanded.insert(id)
        } else if expanded.remove(id) != nil {
            selection = selection.filter { !$0.hasPrefix(id + "\0") }
        }
    }

    /// Drops the selected versions; for when the list that shows them goes away.
    mutating func clearVersionSelection() {
        selection = selection.filter { !$0.contains("\0") }
    }

    mutating func clearSelection() {
        selection = []
    }

    /// Replaces the selection, keeping only items that are shown; the keyboard continues from where it ends.
    mutating func select(_ ids: Set<String>) {
        let shown = Set(items.map(\.id)).union(shownVersions.map(\.id))
        selection = ids.intersection(shown)
        anchor = nil
        focus = items.last { selection.contains($0.id) }?.id
    }

    mutating func click(_ id: String, _ mode: ClickMode) {
        guard let index = index(of: id) else { return }
        switch mode {
        case .replace:
            selection = [id]
            anchor = id
        case .toggle:
            if selection.remove(id) == nil { selection.insert(id) }
            anchor = id
        case .extend:
            if let anchor, let from = self.index(of: anchor) {
                selection.formUnion(items[min(from, index)...max(from, index)].map(\.id))
            } else {
                selection = [id]
                anchor = id
            }
        }
        focus = id
    }

    /// Moves the selection by `offset` items, as the arrow keys do; with `extending`, from the anchor to there.
    mutating func move(by offset: Int, extending: Bool) {
        guard !items.isEmpty else { return }
        let target: Int
        if let focus, let current = index(of: focus), !selection.isEmpty {
            target = min(max(current + offset, 0), items.count - 1)
        } else {
            target = offset > 0 ? 0 : items.count - 1
        }
        let id = items[target].id
        if extending, let from = (anchor ?? focus).flatMap({ index(of: $0) }) {
            anchor = anchor ?? focus
            selection = Set(items[min(from, target)...max(from, target)].map(\.id))
        } else {
            selection = [id]
            anchor = id
        }
        focus = id
    }

    // MARK: Internals

    /// Picks the carried-over date once it is read. Otherwise a folder opens on Now, where what is there and
    /// what was deleted from it both show; a file, or a folder that is gone, opens on its newest earlier state.
    private mutating func settlePick() {
        guard picked == nil else { return }
        if let wanted {
            if let index = moments.firstIndex(of: wanted) {
                guard index < folding.resolved else { return }
                if let run = folding.runOf[wanted] { return pick(run) }
            } else if !momentsAreKnown {
                return
            }
        }
        if kind == .folder {
            guard let now = reads[.now] else { return }
            if case .present = now { return pick(.now) }
        }
        if let earlier = rows.first(where: { $0.moment != .now }) {
            pick(earlier.moment)
        } else if !isLoading, existsNow {
            pick(.now)
        }
    }

    /// The grid: the items of the picked date, and at Now, after them, what the share's trash holds.
    private mutating func refreshItems() {
        guard kind == .folder, let picked, case .present(let entries, _)? = reads[picked] else {
            items = []
            return
        }
        var today: [String: Fingerprint]?
        if case .present(_, let state)? = reads[.now] { today = state }
        items = entries
            .map { entry in
                guard picked != .now, let today else { return FolderItem(entry: entry, noLongerHere: false) }
                let now = today[entry.name]
                return FolderItem(entry: entry, noLongerHere: now == nil, differsFromNow: now != nil && now != Self.fingerprint(entry))
            }
            .sorted(by: Self.gridOrder)
        if picked == .now {
            items += trashItems.map { FolderItem(entry: $0, noLongerHere: false) }.sorted(by: Self.trashOrder)
        }
        selection.formIntersection(Set(items.map(\.id)).union(shownVersions.map(\.id)))
    }

    /// Folders first, then by name.
    private static func gridOrder(_ a: FolderItem, _ b: FolderItem) -> Bool {
        if a.entry.isDirectory != b.entry.isDirectory { return a.entry.isDirectory }
        return a.name.localizedStandardCompare(b.name) == .orderedAscending
    }

    /// By name; several deleted copies of one name, newest deletion first.
    private static func trashOrder(_ a: FolderItem, _ b: FolderItem) -> Bool {
        switch a.name.localizedStandardCompare(b.name) {
        case .orderedAscending: return true
        case .orderedDescending: return false
        case .orderedSame: return (a.deletedAt ?? .distantPast) > (b.deletedAt ?? .distantPast)
        }
    }

    /// What the trash holds for this folder, less the trash folders that only contain things deleted deeper
    /// inside a folder that still exists. A folder that is itself gone shows none.
    private mutating func refreshTrash() {
        guard case .present(let entries, _)? = reads[.now] else {
            trashItems = []
            return
        }
        let live = Set(entries.lazy.filter(\.isDirectory).map(\.name))
        trashItems = trash.filter { !($0.isDirectory && live.contains($0.name)) }
    }

    private func index(of id: String) -> Int? { items.firstIndex { $0.id == id } }

    private func reading(of entries: [Entry]) -> Reading {
        switch kind {
        case .folder:
            return .present(entries: entries, state: Dictionary(entries.map { ($0.name, Self.fingerprint($0)) }, uniquingKeysWith: { first, _ in first }))
        case .file:
            guard let entry = entries.first(where: { $0.name == name }) else { return .absent }
            return .present(entries: [entry], state: [entry.name: Self.fingerprint(entry)])
        }
    }

    /// What must match for an item to count as unchanged between two dates: for a file its size and modification
    /// date, as for the versions the list shows; for a subfolder its modification date, which moves when
    /// something is added to it, removed from it or renamed in it (not when a file in it is rewritten in place,
    /// and not for anything deeper: opening the subfolder tells that). The server's change time is left out: it
    /// moves when only permissions or attributes do, which is no earlier version to bring back.
    private static func fingerprint(_ entry: Entry) -> Fingerprint {
        Fingerprint(fileID: 0, size: entry.isDirectory ? 0 : entry.size, modified: entry.modified, changed: Date(timeIntervalSince1970: 0))
    }

    // MARK: Paths

    /// "a/b" -> "a"; "a" -> "".
    static func parent(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[..<slash])
    }

    /// "a/b" -> "b".
    static func name(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return path }
        return String(path[path.index(after: slash)...])
    }

    static func join(_ folder: String, _ name: String) -> String {
        folder.isEmpty ? name : folder + "/" + name
    }
}
