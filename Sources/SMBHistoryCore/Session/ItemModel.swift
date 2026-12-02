import Foundation
import Observation

/// What the bottom bar shows besides the buttons.
public enum CopyState: Equatable, Sendable {
    case idle
    /// `progress` says how far the copy is over all its items; `name` is the item being copied now.
    case copying(progress: CopyProgress, name: String)
    /// Restored into `folder` (its name); `urls` are the saved copies under their final names.
    case saved(urls: [URL], folder: String)
    /// Copied for pasting; `urls` are on the pasteboard.
    case copied(urls: [URL])
    /// Put back on the share; `urls` are the restored items under their final names.
    case restored(urls: [URL])
    /// One plain sentence.
    case failed(String)
}

/// What the right side of the window shows.
public enum Pane: Equatable, Sendable {
    case loading
    case failed(message: String, canRetry: Bool)
    /// Nothing earlier was kept; the sentence to show.
    case empty(String)
    case content
}

/// One segment of the path bar: the share, a folder above the item, or the item itself.
public struct PathSegment: Hashable, Identifiable, Sendable {
    /// The share's name, or the item's or folder's own name.
    public let name: String
    /// Relative to the share root; "" for the share.
    public let path: String
    public let isDirectory: Bool
    /// It is on the share now. False for the first folder that is gone and everything below it.
    public var existsNow = true

    public var id: String { path }
}

/// One window's state: a stack of screens (a folder or a file, opened from the one below), what is picked and
/// selected on each, and the copy in progress.
///
/// Each screen reads its own history in the background, newest date first, a few listings at a time; the backend
/// caches a capture's listing for its lifetime. A response for a screen that was left is discarded.
@MainActor @Observable
public final class ItemModel {
    public let share: Share
    public let calendar: Calendar
    /// The screens, the one on show last.
    public private(set) var stack: [Screen]
    /// The screen on show: the top of the stack, or the one below it while the top has nothing to show yet.
    private var shownID: Screen.ID
    /// The first folder of the path on show that is gone from the share, once checked for `checkedPath`.
    private var missingPath: String?
    private var checkedPath: String?
    public private(set) var copy: CopyState = .idle

    @ObservationIgnored private let backend: any HistoryBackend
    @ObservationIgnored private let clipboardBase: URL
    /// Where Save to Downloads and Save Folder to Downloads save: the user's Downloads folder.
    @ObservationIgnored private let saveFolder: URL
    @ObservationIgnored private let listingConcurrency: Int
    @ObservationIgnored private var tasks: [Screen.ID: Task<Void, Never>] = [:]
    @ObservationIgnored private var loadCounter = 0
    @ObservationIgnored private var loadTokens: [Screen.ID: Int] = [:]
    @ObservationIgnored private var activeCancellation: RestoreCancellation?
    @ObservationIgnored private let switchDelay: Duration
    @ObservationIgnored private var switchTask: Task<Void, Never>?
    @ObservationIgnored private var pathTask: Task<Void, Never>?
    @ObservationIgnored private let clock: @Sendable () -> Date
    /// The copy running, if any, and which of its items is being copied.
    @ObservationIgnored private var tracker: CopyTracker?
    @ObservationIgnored private var activeItem: Int?

    /// The user's Downloads folder.
    public nonisolated static var downloads: URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
    }

    /// Opens the item at `relativePath` (relative to the share root; "" for the share itself) and starts reading
    /// its history. `listingConcurrency` bounds this model's own listings; the backend bounds mounts.
    public init(
        backend: any HistoryBackend, share: Share, relativePath: String, isDirectory: Bool,
        calendar: Calendar = .current, clipboardBase: URL = ClipboardFolders.defaultBase,
        saveFolder: URL = ItemModel.downloads, listingConcurrency: Int = 6,
        switchDelay: Duration = .milliseconds(400), clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.backend = backend
        self.share = share
        self.calendar = calendar
        self.clipboardBase = clipboardBase
        self.saveFolder = saveFolder
        self.listingConcurrency = max(1, listingConcurrency)
        self.switchDelay = switchDelay
        self.clock = clock
        let first = Screen(kind: isDirectory ? .folder : .file, path: relativePath, wanted: nil, calendar: calendar)
        stack = [first]
        shownID = first.id
        load(first.id)
        checkPath()
    }

    // MARK: What the window shows

    /// The screen on show. While a screen that was just opened has nothing to show yet this is still the one it
    /// was opened from; the window renders from this, never from the top of `stack`.
    public var shown: Screen { stack.first { $0.id == shownID } ?? stack[stack.count - 1] }

    /// A screen has been opened and the one on show has not yet made way for it; actions on the window wait.
    public var isSwitching: Bool { stack[stack.count - 1].id != shownID }

    private var screen: Screen { shown }

    public var title: String { screen.path.isEmpty ? share.name : screen.name }

    public var pane: Pane {
        if let failure = screen.failure {
            return .failed(message: message(for: failure), canRetry: Self.canRetry(failure))
        }
        if screen.isLoading { return screen.picked == nil ? .loading : .content }
        if screen.hasEarlierStates || screen.hasTrashItems { return .content }
        return .empty("No earlier versions of this \(screen.kind == .file ? "file" : "folder") were kept.")
    }

    /// The items Copy and Save to Downloads act on: the picked state of the file, or in a folder what is
    /// selected as of the picked date (at Now, only the deleted items among them) and the selected versions
    /// of files, each as of its own date. A file selected twice, as itself and as a version, counts once.
    public var entriesToCopy: [Entry] {
        var entries: [Entry]
        switch screen.kind {
        case .file: entries = screen.picked == .now ? [] : screen.fileEntry.map { [$0] } ?? []
        case .folder: entries = screen.itemsToCopy.map(\.entry) + screen.selectedVersions.map(\.entry)
        }
        var seen = Set<Entry>()
        entries.removeAll { !seen.insert($0).inserted }
        return entries
    }

    /// Both buttons: there is something to copy (never Now's own files), and no copy is running.
    public var canCopy: Bool {
        guard !isSwitching, screen.failure == nil, screen.picked != nil else { return false }
        if case .copying = copy { return false }
        return !entriesToCopy.isEmpty
    }

    /// Save Folder to Downloads is offered: the folder on show is gone from the share, a date is picked, and no copy is running.
    public var canRestoreFolder: Bool {
        guard !isSwitching, screen.kind == .folder, !screen.path.isEmpty, screen.isDeletedNow, screen.failure == nil,
            let picked = screen.picked, picked != .now
        else { return false }
        if case .copying = copy { return false }
        return true
    }

    /// The friendly date under a deleted item's name; nil when it is not a deleted item or has no deletion time.
    public func deletionText(of item: FolderItem, now: Date, locale: Locale) -> String? {
        item.deletedAt.map { FriendlyDate.full($0, now: now, calendar: calendar, locale: locale) }
    }

    /// Where the item on show lives, as a path bar shows it: the share, then each folder down to the item. The
    /// first folder that is gone from the share, and what is below it, say so in `existsNow`.
    public var pathSegments: [PathSegment] {
        var segments = [PathSegment(name: share.name, path: "", isDirectory: true)]
        var path = ""
        let names = screen.path.split(separator: "/").map(String.init)
        for (index, name) in names.enumerated() {
            path = Screen.join(path, name)
            let isItem = index == names.count - 1
            var gone = false
            if checkedPath == screen.path, let missingPath {
                gone = path == missingPath || path.hasPrefix(missingPath + "/")
            }
            segments.append(PathSegment(name: name, path: path, isDirectory: !isItem || screen.kind == .folder, existsNow: !gone))
        }
        return segments
    }

    // MARK: Picking, selecting, navigating

    public func pick(_ moment: Moment) {
        guard moment != screen.picked else { return }
        change { $0.pick(moment) }
    }

    public func click(_ id: String, _ mode: Screen.ClickMode) { change { $0.click(id, mode) } }

    /// Shows or hides the versions under a file of the list.
    public func setExpanded(_ id: String, _ isExpanded: Bool) { change { $0.setExpanded(id, isExpanded) } }

    /// Drops the selected versions, which only the list shows.
    public func clearVersionSelection() { change { $0.clearVersionSelection() } }

    public func clearSelection() { change { $0.clearSelection() } }

    /// Replaces the selection with these items, as a list's own selection does; ids that are not shown are dropped.
    public func select(_ ids: Set<String>) { change { $0.select(ids) } }

    /// Arrow keys: moves the selection by `offset` items in the grid's order.
    public func move(by offset: Int, extending: Bool) { change { $0.move(by: offset, extending: extending) } }

    /// Goes up to a folder above the item. When that folder's screen is already below this one it comes back as
    /// it was left (what was picked and selected); otherwise it is opened, at the picked date when it has it.
    public func openAncestor(_ segment: PathSegment) {
        let isAncestor = segment.path.isEmpty ? !shown.path.isEmpty : shown.path.hasPrefix(segment.path + "/")
        guard isAncestor else { return }
        if let shownIndex = stack.firstIndex(where: { $0.id == shownID }),
            let index = stack[..<shownIndex].lastIndex(where: { $0.kind == .folder && $0.path == segment.path })
        {
            pop(to: index)
        } else if !isSwitching {
            push(Screen(kind: .folder, path: segment.path, wanted: shown.picked, calendar: calendar))
        }
    }

    /// Opens an item of the folder on its own screen, at the picked date when it has it. A deleted item has no
    /// history to open and is left to the preview.
    public func open(_ id: String) {
        guard !isSwitching, let item = shown.items.first(where: { $0.id == id }), !item.isDeleted else { return }
        push(Screen(
            kind: item.entry.isDirectory ? .folder : .file, path: Screen.join(shown.path, item.name),
            wanted: shown.picked, calendar: calendar))
    }

    /// Opens the file of a version row on its own screen, on that version's date.
    public func openVersion(_ id: String) {
        guard !isSwitching, let version = shown.shownVersions.first(where: { $0.id == id }) else { return }
        push(Screen(
            kind: .file, path: Screen.join(shown.path, version.name), wanted: version.version.moment, calendar: calendar))
    }

    /// Reads the screen's history again.
    public func retry() {
        guard !isSwitching else { return }
        let id = screen.id
        change { $0.reset() }
        load(id)
    }

    /// Stops all reading; for when the window closes.
    public func stop() {
        switchTask?.cancel()
        pathTask?.cancel()
        for task in tasks.values { task.cancel() }
    }

    /// Returns once every screen has finished reading.
    public func settled() async {
        while let task = tasks.values.first { await task.value }
        await pathTask?.value
    }

    /// The names for one batch of copies into `folder`: the original where it is free, otherwise dated by when
    /// the copy's state was captured (a deleted item by its deletion, Now by the present). A name given to one
    /// copy counts as taken for the rest, so no two copies of a batch can meet in one name. `taken` are
    /// lowercased names known to be in the folder besides what is found there.
    private func batchNames(into folder: URL, taken: Set<String> = []) -> (Entry) -> String {
        let zone = calendar.timeZone
        let fallback = Date()
        let picked = screen.picked?.date
        let versionDates = Dictionary(
            screen.selectedVersions.map { ($0.entry, $0.version.moment.date ?? fallback) }, uniquingKeysWith: { first, _ in first })
        var claimed = taken
        return { entry in
            var date = versionDates[entry] ?? picked ?? fallback
            if case .deleted(let at) = entry.kind { date = at ?? fallback }
            let name = RestoreNaming.suggestedName(for: entry.name, date: date, in: folder, timeZone: zone, alsoTaken: claimed)
            claimed.insert(name.lowercased())
            return name
        }
    }

    // MARK: Copying

    /// Saves the items from the picked date, and each selected version from its own, into the save folder
    /// (Downloads), under their own names where free, else as "name (Restored date time)". Nothing is ever
    /// written to the share.
    public func restoreAsCopy() async {
        guard canCopy else { return }
        await save(entriesToCopy, name: batchNames(into: saveFolder))
    }

    /// Save Folder to Downloads: the whole folder on show as it was on the picked date, saved into the save folder under
    /// its own name if free.
    public func restoreFolder() async {
        guard let (entry, date) = await deletedFolder(verb: "save") else { return }
        let zone = calendar.timeZone
        let folder = saveFolder
        await save([entry]) {
            RestoreNaming.suggestedName(for: $0.name, date: date, in: folder, timeZone: zone)
        }
    }

    /// The folder on show, which is gone from the share, as its parent listed it on the picked date.
    private func deletedFolder(verb: String) async -> (Entry, Date)? {
        guard canRestoreFolder, let date = screen.picked?.date, let moment = screen.picked else { return nil }
        let name = screen.name
        copy = .copying(progress: .preparing, name: name)
        let listing = try? await backend.entries(relativePath: Screen.parent(of: screen.path), moment: moment)
        guard let entry = listing?.first(where: { $0.name == name && $0.isDirectory }) else {
            copy = .failed("Couldn't \(verb) \(name): it wasn't there on that date")
            return nil
        }
        return (entry, date)
    }

    /// Makes the files of these entries readable at their `url`, for a preview; false when that could not be done.
    public func makeReadable(_ entries: [Entry]) async -> Bool {
        (try? await backend.prepareToRead(entries)) != nil
    }

    // MARK: Restoring to the share

    /// Restore: puts the items from the picked date, and each selected version from its own, back into their
    /// folder on the share, beside what is there now: under their own names where free, else as
    /// "name (Restored date time)". Nothing on the share is replaced.
    public func restoreToShare() async {
        guard canCopy else { return }
        let path = screen.kind == .file ? Screen.parent(of: screen.path) : screen.path
        let entries = entriesToCopy
        await place(entries, inFolder: path) { self.batchNames(into: $0, taken: $1) }
    }

    /// Restore Folder: the whole folder on show, which is gone from the share, put back where it was.
    public func restoreFolderToShare() async {
        guard let (entry, date) = await deletedFolder(verb: "restore") else { return }
        let zone = calendar.timeZone
        await place([entry], inFolder: Screen.parent(of: screen.path)) { folder, taken in
            { RestoreNaming.suggestedName(for: $0.name, date: date, in: folder, timeZone: zone, alsoTaken: taken) }
        }
    }

    /// Copies the entries into the folder `path` of the share, made again if it is gone, then reads the share anew.
    private func place(_ entries: [Entry], inFolder path: String, names: (URL, Set<String>) -> (Entry) -> String) async {
        let folder = path.isEmpty ? share.mountURL : share.mountURL.appendingPathComponent(path, isDirectory: true)
        copy = .copying(progress: .preparing, name: entries.first?.name ?? "")
        // What the folder holds is asked of the backend too: the mount can lag behind what was just restored.
        let held = (try? await backend.entries(relativePath: path, moment: .now)) ?? []
        let taken = Set(held.map { $0.name.lowercased() })
        let result = await run(entries, into: folder, verb: "restore", sharePath: path, name: names(folder, taken))
        if let failure = result.failure {
            copy = .failed(failure)
        } else if result.urls.isEmpty {
            copy = .idle
        } else {
            copy = .restored(urls: result.urls)
        }
        if !result.urls.isEmpty { await rereadNow() }
    }

    /// Reads again what each screen's folder holds now; the dates and what is picked stay as they are.
    private func rereadNow() async {
        for folder in Set(stack.map(\.listingFolder)) {
            let now = await Self.listing(backend, folder, .now)
            let held = await Self.trash(backend, folder)
            for id in stack.filter({ $0.listingFolder == folder }).map(\.id) {
                update(id) {
                    $0.record(.now, now)
                    $0.setTrash(held)
                }
            }
        }
        checkPath()
    }

    /// Copies the entries into the save folder, under the name `name` gives each.
    private func save(_ entries: [Entry], name: (Entry) -> String) async {
        let result = await run(entries, into: saveFolder, verb: "save", name: name)
        if let failure = result.failure {
            copy = .failed(failure)
        } else if result.urls.isEmpty {
            copy = .idle
        } else {
            copy = .saved(urls: result.urls, folder: saveFolder.lastPathComponent)
        }
    }

    /// Copies the items from the picked date into a fresh private folder, under their own names, and returns the
    /// copies for the caller to put on the pasteboard. Empty when cancelled or failed.
    public func copyToClipboard() async -> [URL] {
        guard canCopy else { return [] }
        let folder: URL
        do {
            folder = try ClipboardFolders.makeFresh(in: clipboardBase)
        } catch {
            copy = .failed("Couldn't copy: \(error.localizedDescription)")
            return []
        }
        let result = await run(entriesToCopy, into: folder, verb: "copy", name: batchNames(into: folder))
        if let failure = result.failure {
            copy = .failed(failure)
        } else if result.wasCancelled {
            copy = .idle
        } else {
            copy = .copied(urls: result.urls)
            return result.urls
        }
        try? FileManager.default.removeItem(at: folder)
        return []
    }

    /// Stops the running copy and removes what it had half written.
    public func cancelCopy() { activeCancellation?.cancel() }

    private struct CopyResult {
        var urls: [URL] = []
        var wasCancelled = false
        var failure: String?
    }

    /// Makes the folder a restore goes into, and those above it, when they are gone from the share.
    private nonisolated static func makeFolder(_ folder: URL) async throws {
        try await Task.detached {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }.value
    }

    /// Copies the items one after another; stops at the first failure or a cancel. The sources are measured first
    /// (cancellable) so the bar can say how far the copy is; when that fails the copy goes on without totals.
    /// `sharePath`: `folder` is this folder of the share, so each item is copied on the server when the server
    /// can do it, and through this Mac when it cannot.
    private func run(
        _ entries: [Entry], into folder: URL, verb: String, sharePath: String? = nil, name: (Entry) -> String
    ) async -> CopyResult {
        let onShare = sharePath != nil
        let cancellation = RestoreCancellation()
        activeCancellation = cancellation
        defer {
            activeCancellation = nil
            activeItem = nil
            tracker = nil
        }
        var result = CopyResult()
        copy = .copying(progress: .preparing, name: entries.first?.name ?? "")
        var items: [CopyTracker.Item] = []
        if !onShare {
            do {
                try await backend.prepareToRead(entries)
            } catch {
                result.failure = "Couldn't \(verb) \(entries.first?.name ?? ""): \(message(for: Self.historyError(error)))"
                return result
            }
        }
        for entry in entries {
            // A folder bound for the share is counted on the server: measuring it here would mount its date,
            // which a copy on the server does not need. Without the count the copy goes on without totals.
            if onShare, entry.isDirectory {
                let totals = await backend.totalsOnServer(of: entry, cancellation: cancellation)
                if cancellation.isCancelled {
                    result.wasCancelled = true
                    return result
                }
                items.append(.init(isDirectory: true, totals: totals))
                continue
            }
            switch await CopyTotals.measure(entry, cancellation: cancellation) {
            case .measured(let totals): items.append(.init(isDirectory: entry.isDirectory, totals: totals))
            case .failed: items.append(.init(isDirectory: entry.isDirectory, totals: nil))
            case .cancelled:
                result.wasCancelled = true
                return result
            }
        }
        let initial = CopyTracker(items: items, now: clock())
        self.tracker = initial
        var last = initial.start
        for (index, entry) in entries.enumerated() {
            copy = .copying(progress: last, name: entry.name)
            activeItem = index
            var target = name(entry)
            let report: @Sendable (RestoreProgress) -> Void = { [weak self] progress in
                Task { @MainActor in self?.report(progress, item: index, name: entry.name) }
            }
            var onServer = ServerRestore.unavailable
            if let sharePath {
                onServer = await backend.restoreOnServer(entry, toFolder: sharePath, name: target, cancellation: cancellation, progress: report)
                if onServer == .nameTaken {
                    // Another client took the name meanwhile: once more, under the next free one.
                    target = name(entry)
                    onServer = await backend.restoreOnServer(entry, toFolder: sharePath, name: target, cancellation: cancellation, progress: report)
                }
            }
            var outcome: RestoreOutcome
            switch onServer {
            case .restored(let url): outcome = .restored(url)
            case .nameTaken: outcome = .failed("that name was taken")
            case .cancelled: outcome = .cancelled
            case .failed(let reason): outcome = .failed(reason)
            case .unavailable:
                do {
                    if onShare {
                        try await backend.prepareToRead([entry])
                        try await Self.makeFolder(folder)
                    }
                    outcome = await Restorer.restore(
                        source: entry.url, toFolder: folder, name: target, cancellation: cancellation,
                        knownTotalBytes: items[index].totals?.bytes, progress: report)
                } catch let error as HistoryError {
                    outcome = .failed(message(for: error))
                } catch {
                    outcome = .failed(error.localizedDescription)
                }
            }
            activeItem = nil
            if case .nameTaken(let staged) = outcome {
                // Another client took the name while copying: publish the finished copy under the next free one.
                outcome = await Restorer.publish(staged: staged, as: name(entry))
                if case .nameTaken(let staged) = outcome {
                    Restorer.discard(staged: staged)
                    outcome = .failed("that name was taken")
                }
            }
            switch outcome {
            case .restored(let url):
                result.urls.append(url)
                var current = self.tracker ?? initial
                last = current.finish(item: index, now: clock())
                self.tracker = current
                copy = .copying(progress: last, name: entry.name)
            case .cancelled:
                result.wasCancelled = true
                return result
            case .failed(let message):
                result.failure = "Couldn't \(verb) \(target): \(Self.reason(message))"
                return result
            case .nameTaken:
                return result
            }
        }
        return result
    }

    /// A report from the copy of item `index`, shown when it is the current one and not too soon after the last.
    private func report(_ progress: RestoreProgress, item index: Int, name: String) {
        guard activeItem == index, var tracker, case .copying = copy else { return }
        let shown = tracker.update(item: index, files: progress.completedFiles, bytes: progress.completedBytes, now: clock())
        self.tracker = tracker
        if let shown { copy = .copying(progress: shown, name: name) }
    }

    /// "Could not copy a.jpg: No such file or directory" -> "No such file or directory".
    private static func reason(_ message: String) -> String {
        guard let range = message.range(of: ": ", options: .backwards) else { return message }
        return String(message[range.upperBound...])
    }

    // MARK: Reading

    /// Changes the screen on show. The outcome of the last copy belongs to the window and stays.
    private func change(_ body: (inout Screen) -> Void) {
        guard !isSwitching else { return }
        body(&stack[stack.count - 1])
    }

    /// Changes a screen's state. The screen being switched to goes on show as soon as it has something to show.
    @discardableResult
    private func update(_ id: Screen.ID, _ body: (inout Screen) -> Void) -> Bool {
        guard let index = stack.firstIndex(where: { $0.id == id }) else { return false }
        body(&stack[index])
        if isSwitching, index == stack.count - 1, stack[index].hasSomethingToShow { show(id) }
        return true
    }

    /// Puts a screen on show, ending the wait for it.
    private func show(_ id: Screen.ID) {
        switchTask?.cancel()
        switchTask = nil
        shownID = id
        checkPath()
    }

    /// Adds a screen above the one on show. The one on show stays until the new one has something to show, or
    /// `switchDelay` has passed, so a load that is quick never flashes an empty window.
    private func push(_ next: Screen) {
        stack.append(next)
        load(next.id)
        switchTask?.cancel()
        let delay = switchDelay
        switchTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, self.stack.last?.id == next.id else { return }
            self.show(next.id)
        }
    }

    /// Drops the screens above `index` and shows that one at once, as it was left.
    private func pop(to index: Int) {
        for removed in stack[(index + 1)...] { tasks[removed.id]?.cancel() }
        stack.removeSubrange((index + 1)...)
        show(stack[index].id)
    }

    private func load(_ id: Screen.ID) {
        tasks[id]?.cancel()
        loadCounter += 1
        let token = loadCounter
        loadTokens[id] = token
        tasks[id] = Task { [weak self] in
            await self?.read(id)
            if let self, self.loadTokens[id] == token {
                self.tasks[id] = nil
                self.loadTokens[id] = nil
            }
        }
    }

    /// Reads Now and the capture list, then each capture's listing, newest first.
    private func read(_ id: Screen.ID) async {
        guard let target = stack.first(where: { $0.id == id }) else { return }
        let folder = target.listingFolder
        let backend = backend
        let isFolder = target.kind == .folder
        async let nowListing = Self.listing(backend, folder, .now)
        async let trashList = isFolder ? await Self.trash(backend, folder) : []
        async let captureList = Self.captures(backend, folder)

        let now = await nowListing
        if case .failure(let error) = now, error != .notPresent {
            update(id) { $0.fail(error) }
            return
        }
        let held = isFolder ? await trashList : []
        update(id) {
            $0.record(.now, now)
            $0.setTrash(held)
            $0.advance()
        }

        let captures: [Capture]
        switch await captureList {
        case .success(let list): captures = list.sorted(by: >)
        case .failure(.notPresent): captures = []
        case .failure(let error):
            update(id) { $0.fail(error) }
            return
        }
        update(id) { $0.setCaptures(captures) }

        var succeeded = 0
        var lastError: HistoryError?
        let width = listingConcurrency
        await withTaskGroup(of: (Moment, Result<[Entry], HistoryError>).self) { group in
            var pending = captures.map(Moment.capture).makeIterator()
            func startNext() {
                guard let moment = pending.next() else { return }
                group.addTask { (moment, await Self.listing(backend, folder, moment)) }
            }
            for _ in 0..<width { startNext() }
            while let (moment, result) = await group.next() {
                guard !Task.isCancelled, stack.contains(where: { $0.id == id }) else {
                    group.cancelAll()
                    return
                }
                if case .failure(let error) = result, error != .notPresent {
                    lastError = error  // a capture that cannot be listed is skipped
                } else {
                    succeeded += 1
                }
                update(id) {
                    $0.record(moment, result)
                    $0.advance()
                }
                startNext()
            }
        }
        guard !Task.isCancelled else { return }
        if succeeded == 0, let lastError {
            update(id) { $0.fail(lastError) }
        } else {
            update(id) { $0.finish() }
        }
    }

    /// Looks for the first folder of the path on show that is gone from the share. Once per screen shown, off the
    /// main thread; until it is known every segment counts as there.
    private func checkPath() {
        pathTask?.cancel()
        let path = screen.path
        let root = share.mountURL
        pathTask = Task { [weak self] in
            let missing = await Self.firstMissing(root: root, path: path)
            guard !Task.isCancelled, let self else { return }
            missingPath = missing
            checkedPath = path
        }
    }

    private nonisolated static func firstMissing(root: URL, path: String) async -> String? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var current = ""
                for name in path.split(separator: "/") {
                    current = Screen.join(current, String(name))
                    if !FileManager.default.fileExists(atPath: root.appendingPathComponent(current).path) {
                        return continuation.resume(returning: current)
                    }
                }
                continuation.resume(returning: nil)
            }
        }
    }

    /// What the share's trash holds for the folder now; an unreadable trash is none.
    private nonisolated static func trash(_ backend: any HistoryBackend, _ folder: String) async -> [Entry] {
        (try? await backend.deleted(relativePath: folder, moment: .now)) ?? []
    }

    private nonisolated static func listing(
        _ backend: any HistoryBackend, _ folder: String, _ moment: Moment
    ) async -> Result<[Entry], HistoryError> {
        do {
            return .success(try await backend.entries(relativePath: folder, moment: moment))
        } catch {
            return .failure(historyError(error))
        }
    }

    /// The folder's captures; when the folder is gone, those of the nearest folder above that exists.
    private nonisolated static func captures(
        _ backend: any HistoryBackend, _ folder: String
    ) async -> Result<[Capture], HistoryError> {
        var path = folder
        while true {
            do {
                return .success(try await backend.captures(relativePath: path))
            } catch HistoryError.notPresent where !path.isEmpty {
                path = Screen.parent(of: path)
            } catch {
                return .failure(historyError(error))
            }
        }
    }

    private nonisolated static func historyError(_ error: Error) -> HistoryError {
        error as? HistoryError ?? .failed(error.localizedDescription)
    }

    // MARK: Failures

    private func message(for failure: HistoryError) -> String {
        let kind = screen.kind == .file ? "file" : "folder"
        switch failure {
        case .disconnected: return "Reconnect \(share.name) to see earlier versions."
        case .notOnSMBShare: return "This isn't on a network drive."
        case .denied: return "You don't have permission to see earlier versions of this \(kind)."
        case .expired: return "That date is no longer available."
        case .noCaptures: return "No earlier versions of this \(kind) were kept."
        case .notPresent: return "This \(kind) can't be found."
        case .failed(let reason): return "Couldn't read earlier versions: \(reason)"
        }
    }

    private static func canRetry(_ failure: HistoryError) -> Bool {
        switch failure {
        case .disconnected, .expired, .failed: true
        case .notOnSMBShare, .denied, .noCaptures, .notPresent: false
        }
    }
}
