import Foundation
@testable import SMBHistoryCore

/// A scripted backend. A folder with no scripted listing at a moment does not exist then.
/// Requests for a held key suspend until the test releases it, so tests control completion order.
actor FakeBackend: HistoryBackend {
    struct Key: Hashable {
        let path: String
        let moment: Moment
    }

    private var captureResults: [String: Result<[Capture], HistoryError>] = [:]
    private var entryResults: [Key: Result<[Entry], HistoryError>] = [:]
    private var deletedResults: [Key: Result<[Entry], HistoryError>] = [:]
    /// Folders whose Now listing is read from a real directory, so a restore into it shows at Now.
    private var liveDirectories: [String: URL] = [:]
    private var held: Set<Key> = []
    private var waiting: [Key: [CheckedContinuation<Void, Never>]] = [:]
    private var entryRequests: [Key: Int] = [:]
    private(set) var captureRequests: [String] = []
    private(set) var closeCount = 0

    func setCaptures(_ path: String, _ result: Result<[Capture], HistoryError>) { captureResults[path] = result }
    func setEntries(_ path: String, _ moment: Moment, _ result: Result<[Entry], HistoryError>) {
        entryResults[Key(path: path, moment: moment)] = result
    }
    func setDeleted(_ path: String, _ moment: Moment, _ result: Result<[Entry], HistoryError>) {
        deletedResults[Key(path: path, moment: moment)] = result
    }
    func setLive(_ path: String, _ directory: URL) { liveDirectories[path] = directory }
    func hold(_ path: String, _ moment: Moment) { held.insert(Key(path: path, moment: moment)) }

    func release(_ path: String, _ moment: Moment) {
        let key = Key(path: path, moment: moment)
        held.remove(key)
        for continuation in waiting.removeValue(forKey: key) ?? [] { continuation.resume() }
    }

    /// Returns once the model has asked for that listing.
    func waitForRequest(_ path: String, _ moment: Moment) async {
        while entryRequests[Key(path: path, moment: moment), default: 0] == 0 { await Task.yield() }
    }

    func entryRequestCount(_ path: String, _ moment: Moment) -> Int {
        entryRequests[Key(path: path, moment: moment), default: 0]
    }

    func captures(relativePath: String) async throws -> [Capture] {
        captureRequests.append(relativePath)
        return try captureResults[relativePath, default: .success([])].get()
    }

    func entries(relativePath: String, moment: Moment) async throws -> [Entry] {
        let key = Key(path: relativePath, moment: moment)
        entryRequests[key, default: 0] += 1
        if held.contains(key) {
            await withCheckedContinuation { waiting[key, default: []].append($0) }
        }
        if moment == .now, let directory = liveDirectories[relativePath] { return try DirectoryLister.list(directory) }
        return try entryResults[key, default: .failure(.notPresent)].get()
    }

    func deleted(relativePath: String, moment: Moment) async throws -> [Entry] {
        try deletedResults[Key(path: relativePath, moment: moment), default: .success([])].get()
    }

    func prepareToRead(_ entries: [Entry]) async throws {}

    /// The fake has no server, so every restore to the share is copied through this Mac.
    func restoreOnServer(
        _ entry: Entry, toFolder relativePath: String, name: String, cancellation: RestoreCancellation,
        progress: @escaping @Sendable (RestoreProgress) -> Void
    ) async -> ServerRestore { .unavailable }

    func totalsOnServer(of entry: Entry, cancellation: RestoreCancellation) async -> ItemTotals? { nil }

    func close() async { closeCount += 1 }
}

/// Captures one day apart in January 2026, `hour` o'clock UTC; a larger `n` is newer.
func fakeCapture(_ n: Int, hour: Int = 12) -> Capture {
    let token = "@GMT-2026.01.\(String(format: "%02d", n))-\(String(format: "%02d", hour)).00.00"
    return Capture(token: token, date: Date(timeIntervalSince1970: 1_767_225_600 + Double(n - 1) * 86_400 + Double(hour) * 3_600))
}

/// A live entry. `size` and `modified` are what the unchanged rule compares; `fileID` and `changed` are not.
func fakeEntry(
    _ name: String, directory: Bool = false, size: Int64 = 1, fileID: UInt64 = 1, changed: TimeInterval = 0,
    modified: TimeInterval = 0, root: String = "/x"
) -> Entry {
    Entry(url: URL(fileURLWithPath: "\(root)/\(name)"), name: name, isDirectory: directory, size: size,
          modified: Date(timeIntervalSince1970: modified), changed: Date(timeIntervalSince1970: changed), fileID: fileID, kind: .live)
}

let fakeShare = Share(mountURL: URL(fileURLWithPath: "/x"), remountURL: URL(string: "smb://server/shared")!)

/// A trash entry: `name` is the name it had; `stored` is what the trash calls it (differs for repeat deletions).
func fakeDeleted(
    _ name: String, stored: String? = nil, at: Date? = Date(timeIntervalSince1970: 1_000), directory: Bool = false,
    root: String = "/x"
) -> Entry {
    Entry(url: URL(fileURLWithPath: "\(root)/.recycle/\(stored ?? name)"), name: name, isDirectory: directory, size: 7,
          modified: Date(timeIntervalSince1970: 0), changed: Date(timeIntervalSince1970: 0), fileID: 9,
          kind: .deleted(at: directory ? nil : at))
}
