import Foundation

/// How putting an item back on the share, by copying it on the server, ended.
public enum ServerRestore: Sendable, Equatable {
    /// The restored item on the live mount.
    case restored(URL)
    /// The name exists in the folder; nothing was left behind.
    case nameTaken
    /// The server cannot be asked to copy; nothing was written, and the caller copies through this Mac instead.
    case unavailable
    case cancelled
    case failed(String)
}

/// The seam between a window's model and the share. Paths are relative to the share root, no leading or trailing slash.
public protocol HistoryBackend: Sendable {
    /// Captures of that folder on the live mount, newest first. An empty list means the share exposes none.
    func captures(relativePath: String) async throws -> [Capture]
    /// Live entries of the folder as of `moment`. Throws `HistoryError.notPresent` when the folder did not exist then.
    /// An entry's `url` can only be read after `prepareToRead`.
    func entries(relativePath: String, moment: Moment) async throws -> [Entry]
    /// What the share's trash held for the folder as of `moment` (`kind == .deleted`). Empty when there is no trash.
    func deleted(relativePath: String, moment: Moment) async throws -> [Entry]
    /// Makes the files of these entries readable at their `url`: an earlier date is only mounted when asked for here.
    func prepareToRead(_ entries: [Entry]) async throws
    /// Copies `entry`, a file or a whole folder, on the server into the folder `relativePath` of the live share as
    /// `name`, keeping modification dates. The folder is made if it is gone. Nothing is ever replaced, and
    /// nothing partial is left under `name` or anywhere else.
    func restoreOnServer(
        _ entry: Entry, toFolder relativePath: String, name: String, cancellation: RestoreCancellation,
        progress: @escaping @Sendable (RestoreProgress) -> Void
    ) async -> ServerRestore
    /// What a folder that `restoreOnServer` would copy holds, counted on the server without reading it through
    /// a mount; nil when the server cannot be asked, or the count was cancelled or failed.
    func totalsOnServer(of entry: Entry, cancellation: RestoreCancellation) async -> ItemTotals?
    /// Unmounts everything this backend mounted. Safe to call twice.
    func close() async
}

/// The real backend. Captures come through `smbutil`. Folders are read over the app's own connection to the
/// server when it can sign in, which needs no mount; otherwise, and for reading a file's contents, a capture
/// is mounted hidden through a `MountPool` the first time it is needed.
public actor ShareBackend: HistoryBackend {
    private struct Key: Hashable {
        let relativePath: String
        let capture: Capture
    }

    private struct Cancelled: Error {}

    public let share: Share
    private let pool: MountPool
    private var remote: RemoteShare?
    private var cache: [Key: [Entry]] = [:]
    private var deletedCache: [Key: [Entry]] = [:]

    /// Mounts live in the user's temporary directory. macOS refuses a network mount inside the folders it
    /// guards as app data (`~/Library/Caches` among them) unless the app holds that privacy grant.
    public static var defaultMountBase: URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("SMBHistory", isDirectory: true)
            .appendingPathComponent("Mounts", isDirectory: true)
    }

    /// `logins` gives the app's own connection its sign-in; without one everything is read through mounts.
    public init(share: Share, baseDirectory: URL = ShareBackend.defaultMountBase, logins: (any SMBLoginSource)? = nil) {
        self.share = share
        pool = MountPool(share: share, mounter: NetFSMounter(), baseDirectory: baseDirectory)
        remote = logins.map { RemoteShare(share: share, logins: $0) }
    }

    public func captures(relativePath: String) async throws -> [Capture] {
        let directory = Self.directory(in: share.mountURL, relativePath)
        do {
            return try await CaptureLister.captures(for: directory)
        } catch HistoryError.disconnected {
            // The lister reports a missing directory as disconnected; tell a vanished folder from a vanished share.
            let fm = FileManager.default
            if fm.fileExists(atPath: share.mountURL.path), !fm.fileExists(atPath: directory.path) {
                throw HistoryError.notPresent
            }
            throw HistoryError.disconnected
        }
    }

    public func entries(relativePath: String, moment: Moment) async throws -> [Entry] {
        let key = Self.key(relativePath, moment)  // Now is never cached
        if let key, let cached = cache[key] { return cached }
        let listing: [Entry]
        if let records = try await remoteList(relativePath, moment, includeHidden: false) {
            let directory = Self.directory(in: await plannedRoot(for: moment), relativePath)
            listing = records.map { $0.entry(in: directory, name: $0.name, kind: .live) }
        } else {
            let directory = Self.directory(in: try await pool.root(for: moment), relativePath)
            listing = try await Self.offMainThread { try DirectoryLister.list(directory) }
        }
        if let key { cache[key] = listing }
        return listing
    }

    public func deleted(relativePath: String, moment: Moment) async throws -> [Entry] {
        let key = Self.key(relativePath, moment)
        if let key, let cached = deletedCache[key] { return cached }
        let listing: [Entry]
        do {
            let trash = relativePath.isEmpty ? TrashReader.repository : TrashReader.repository + "/" + relativePath
            if let records = try await remoteList(String(trash), moment, includeHidden: true) {
                let directory = TrashReader.directory(root: await plannedRoot(for: moment), relativePath: relativePath)
                listing = TrashReader.entries(records, in: directory)
            } else {
                let root = try await pool.root(for: moment)
                listing = try await Self.offMainThread { try TrashReader.deleted(root: root, relativePath: relativePath) }
            }
        } catch HistoryError.notPresent {
            listing = []
        }
        if let key { deletedCache[key] = listing }
        return listing
    }

    public func prepareToRead(_ entries: [Entry]) async throws {
        var captures = Set<Capture>()
        for entry in entries {
            if let capture = await pool.capture(holding: entry.url) { captures.insert(capture) }
        }
        for capture in captures { _ = try await pool.root(for: .capture(capture)) }
    }

    public func totalsOnServer(of entry: Entry, cancellation: RestoreCancellation) async -> ItemTotals? {
        guard let remote else { return nil }
        let capture = await pool.capture(holding: entry.url)
        let root = await plannedRoot(for: capture.map(Moment.capture) ?? .now)
        guard let source = Self.relativePath(of: entry.url, in: root) else { return nil }
        var totals = ItemTotals(files: 0, bytes: 0)
        var pending = [source]
        while let folder = pending.popLast() {
            guard !cancellation.isCancelled, let records = try? await remote.list(folder, at: capture, includeHidden: true)
            else { return nil }
            for record in records {
                if record.isDirectory {
                    pending.append(folder + "/" + record.name)
                } else {
                    totals.files += 1
                    totals.bytes += record.size
                }
            }
        }
        return totals
    }

    public func restoreOnServer(
        _ entry: Entry, toFolder relativePath: String, name: String, cancellation: RestoreCancellation,
        progress: @escaping @Sendable (RestoreProgress) -> Void
    ) async -> ServerRestore {
        guard let remote else { return .unavailable }
        let capture = await pool.capture(holding: entry.url)
        let root = await plannedRoot(for: capture.map(Moment.capture) ?? .now)
        guard let source = Self.relativePath(of: entry.url, in: root) else { return .unavailable }
        // Staged under a hidden name beside its destination and renamed when complete, as a local copy is.
        let staged = Self.join(relativePath, Restorer.stagedURL(in: share.mountURL).lastPathComponent)
        var wrote = false
        do {
            var folder = ""
            for component in relativePath.split(separator: "/") {
                folder = Self.join(folder, String(component))
                do { try await remote.makeDirectory(folder) } catch is RemoteShare.NameTaken {}
            }
            wrote = true
            var tally = Tally()
            try await copyTree(
                remote, isDirectory: entry.isDirectory, size: entry.size, modified: entry.modified, from: source, at: capture,
                to: staged, tally: &tally, cancellation: cancellation, progress: progress)
            // Renamed through the mount when it can be: the mount then knows of the item at once, and so does
            // Finder. A rename made on the server would show there only when the mount next reads the folder,
            // which takes up to half a minute. The mount finds the staged item by its name straight away.
            let folderURL = Self.directory(in: share.mountURL, relativePath)
            switch await Restorer.publish(staged: folderURL.appendingPathComponent((staged as NSString).lastPathComponent), as: name) {
            case .restored(let url):
                // macOS marks what it renames with an attribute of its own, and a server that keeps attributes
                // as streams moves the item's date for it. Put back; the item is restored either way.
                try? await remote.setModified(Self.join(relativePath, name), isDirectory: entry.isDirectory, to: entry.modified)
                return .restored(url)
            case .nameTaken: throw RemoteShare.NameTaken()
            case .cancelled, .failed: break
            }
            try await remote.rename(staged, to: Self.join(relativePath, name))
            return .restored(folderURL.appendingPathComponent(name, isDirectory: entry.isDirectory))
        } catch {
            if wrote { await removeTree(remote, staged, isDirectory: entry.isDirectory) }
            switch error {
            case is RemoteShare.Unavailable:
                forgetRemote()
                return .unavailable
            case is RemoteShare.NameTaken: return .nameTaken
            case is Cancelled: return .cancelled
            case HistoryError.notPresent: return .failed("it is no longer there")
            case HistoryError.denied: return .failed("you don't have permission")
            case HistoryError.failed(let reason): return .failed(reason)
            default: return .failed(error.localizedDescription)
            }
        }
    }

    public func close() async {
        cache = [:]
        deletedCache = [:]
        await remote?.close()
        await pool.shutdown()
    }

    // MARK: The app's own connection

    /// The folder's listing over the app's own connection; nil when there is none, and from then on.
    private func remoteList(_ relativePath: String, _ moment: Moment, includeHidden: Bool) async throws -> [DirectoryLister.Record]? {
        guard let remote else { return nil }
        var capture: Capture?
        if case .capture(let asked) = moment { capture = asked }
        do {
            return try await remote.list(relativePath, at: capture, includeHidden: includeHidden)
        } catch is RemoteShare.Unavailable {
            forgetRemote()
            return nil
        }
    }

    /// The two routes do not report a file's identity alike, so listings of one are not kept beside the other's.
    private func forgetRemote() {
        remote = nil
        cache = [:]
        deletedCache = [:]
    }

    private func plannedRoot(for moment: Moment) async -> URL {
        guard case .capture(let capture) = moment else { return share.mountURL }
        return await pool.plannedRoot(for: capture)
    }

    private struct Tally {
        var bytes: Int64 = 0
        var files = 0
    }

    /// Copies a file, or a folder with everything in it, to `destination` on the live share.
    private func copyTree(
        _ remote: RemoteShare, isDirectory: Bool, size: Int64, modified: Date, from source: String, at capture: Capture?,
        to destination: String, tally: inout Tally, cancellation: RestoreCancellation,
        progress: @escaping @Sendable (RestoreProgress) -> Void
    ) async throws {
        guard !cancellation.isCancelled else { throw Cancelled() }
        if isDirectory {
            try await remote.makeDirectory(destination)
            for record in try await remote.list(source, at: capture, includeHidden: true) {
                try await copyTree(
                    remote, isDirectory: record.isDirectory, size: record.size, modified: record.modified,
                    from: source + "/" + record.name, at: capture, to: destination + "/" + record.name,
                    tally: &tally, cancellation: cancellation, progress: progress)
            }
        } else {
            let before = tally
            let finished = try await remote.copy(source, at: capture, to: destination) { copied in
                progress(RestoreProgress(completedBytes: before.bytes + copied, totalBytes: 0, completedFiles: before.files))
                return !cancellation.isCancelled
            }
            guard finished else { throw Cancelled() }
            tally.bytes += size
            tally.files += 1
            progress(RestoreProgress(completedBytes: tally.bytes, totalBytes: 0, completedFiles: tally.files))
        }
        // Tags, extended attributes and the resource fork, as a copy through the Mac would bring them.
        try await remote.copyStreams(of: source, at: capture, to: destination, isDirectory: isDirectory)
        // The server stamps the copy with the time of copying. After the children, which would move a folder's again.
        try await remote.setModified(destination, isDirectory: isDirectory, to: modified)
    }

    /// Removes what a copy that did not finish left on the live share; what cannot be removed stays.
    private func removeTree(_ remote: RemoteShare, _ path: String, isDirectory: Bool) async {
        if isDirectory, let records = try? await remote.list(path, at: nil, includeHidden: true) {
            for record in records { await removeTree(remote, path + "/" + record.name, isDirectory: record.isDirectory) }
        }
        try? await remote.remove(path, isDirectory: isDirectory)
    }

    private static func join(_ folder: String, _ name: String) -> String { folder.isEmpty ? name : folder + "/" + name }

    private static func relativePath(of url: URL, in root: URL) -> String? {
        let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        return url.path.hasPrefix(prefix) ? String(url.path.dropFirst(prefix.count)) : nil
    }

    private static func key(_ relativePath: String, _ moment: Moment) -> Key? {
        if case .capture(let capture) = moment { return Key(relativePath: relativePath, capture: capture) }
        return nil
    }

    private static func directory(in root: URL, _ relativePath: String) -> URL {
        relativePath.isEmpty ? root : root.appendingPathComponent(relativePath, isDirectory: true)
    }

    /// Runs a blocking call on a global queue so neither the main thread nor the cooperative pool waits on it.
    private static func offMainThread<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try work() })
            }
        }
    }
}
