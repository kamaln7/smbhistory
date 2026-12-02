import CSMB2
import Foundation
import os

/// The app's own SMB session on a share, beside the one macOS mounted: it reads folders as they were at a
/// capture and copies files on the server, neither of which a mount can do.
///
/// It signs in on first use with the login the source gives. When that cannot be done (no saved password, a
/// server that refuses the session) every call throws `Unavailable` from then on and the caller reads through
/// mounts instead. A session that drops is opened again once.
final class RemoteShare: @unchecked Sendable {
    /// There is no session to use; nothing was read or written.
    struct Unavailable: Error {}
    /// The name to create or rename to exists.
    struct NameTaken: Error {}
    private struct ConnectionLost: Error {}

    /// Why the app reads through mounts instead, and what a restore left out:
    /// `log show --predicate 'subsystem == "io.kamal.smbhistory"'`.
    private static let log = Logger(subsystem: "io.kamal.smbhistory", category: "connection")

    private enum State {
        case untried
        case connected(OpaquePointer)
        case unavailable
    }

    private let share: Share
    private let logins: any SMBLoginSource
    /// Everything below runs here: a connection serves one call at a time.
    private let queue = DispatchQueue(label: "io.kamal.smbhistory.remote-share", qos: .userInitiated)
    private var state = State.untried

    init(share: Share, logins: any SMBLoginSource) {
        self.share = share
        self.logins = logins
    }

    /// The folder at `path` (relative to the share root) as of `capture`, or now; sorted by name.
    func list(_ path: String, at capture: Capture?, includeHidden: Bool) async throws -> [DirectoryLister.Record] {
        try await perform(retrying: true) { connection in
            var handle = csmb2_handle()
            try Self.check(csmb2_open(connection, path, Self.fileTime(capture), 1, &handle), connection)
            let box = Unmanaged.passRetained(Records())
            defer { box.release() }
            let status = csmb2_list(connection, &handle, { context, entry in
                guard let context, let entry = entry?.pointee else { return }
                // No file ID: Samba gives a file a different one in every snapshot, so it cannot say that a file
                // is the same in two of them. (A mount does no better: its IDs are made from the names.)
                Unmanaged<Records>.fromOpaque(context).takeUnretainedValue().list.append(
                    DirectoryLister.Record(
                        name: String(cString: entry.name), isDirectory: entry.is_directory != 0, size: Int64(entry.size),
                        modified: Date(timeIntervalSince1970: entry.modified), changed: Date(timeIntervalSince1970: entry.changed),
                        accessed: Date(timeIntervalSince1970: entry.accessed), fileID: 0))
            }, box.toOpaque())
            let closed = csmb2_close(connection, &handle)
            try Self.check(status, connection)
            try Self.check(closed, connection)
            return box.takeUnretainedValue().list
                .filter { includeHidden || !$0.name.hasPrefix(".") }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    /// Copies the file at `path` as of `capture` (or now) into a new file `destination` on the live share, on
    /// the server. `proceed` is asked along the way with the bytes copied; false stops the copy, and this
    /// returns false. A copy that stops or throws may leave a partial `destination` behind.
    func copy(
        _ path: String, at capture: Capture?, to destination: String, proceed: @escaping @Sendable (Int64) -> Bool
    ) async throws -> Bool {
        try await perform(retrying: false) { connection in
            var handle = csmb2_handle()
            try Self.check(csmb2_open(connection, path, Self.fileTime(capture), 0, &handle), connection)
            let box = Unmanaged.passRetained(Proceed(ask: proceed))
            defer { box.release() }
            var stopped: Int32 = 0
            let status = csmb2_copy(connection, &handle, destination, 0, { context, copied in
                guard let context else { return 1 }
                return Unmanaged<Proceed>.fromOpaque(context).takeUnretainedValue().ask(Int64(copied)) ? 1 : 0
            }, box.toOpaque(), &stopped)
            let closed = csmb2_close(connection, &handle)
            try Self.check(status, connection)
            try Self.check(closed, connection)
            return stopped == 0
        }
    }

    /// Copies what a Mac keeps beside the contents of the file or folder at `path` as of `capture` (tags,
    /// extended attributes, the resource fork: on a share, named streams) onto `destination`, which exists.
    /// A server that keeps none has nothing to copy, and one that will not take a stream leaves it out: the
    /// contents are what was asked for. Only a lost connection throws.
    func copyStreams(of path: String, at capture: Capture?, to destination: String, isDirectory: Bool) async throws {
        try await perform(retrying: false) { connection in
            var handle = csmb2_handle()
            try Self.check(csmb2_open(connection, path, Self.fileTime(capture), isDirectory ? 1 : 0, &handle), connection)
            let box = Unmanaged.passRetained(Names())
            defer { box.release() }
            let status = csmb2_streams(connection, &handle, { context, name, _ in
                guard let context, let name else { return }
                Unmanaged<Names>.fromOpaque(context).takeUnretainedValue().list.append(String(cString: name))
            }, box.toOpaque())
            try Self.check(csmb2_close(connection, &handle), connection)
            if status == CSMB2_TRANSPORT { throw ConnectionLost() }
            guard status == 0 else { return }
            for name in box.takeUnretainedValue().list {
                var stream = csmb2_handle()
                var status = csmb2_open(connection, path + name, Self.fileTime(capture), 0, &stream)
                if status == 0 {
                    var stopped: Int32 = 0
                    status = csmb2_copy(connection, &stream, destination + name, 1, { _, _ in 1 }, nil, &stopped)
                    let closed = csmb2_close(connection, &stream)
                    if status == 0 { status = closed }
                }
                if status == CSMB2_TRANSPORT { throw ConnectionLost() }
                if status != 0 {
                    let reason = String(cString: csmb2_error(connection))
                    Self.log.notice("Left out \(name, privacy: .public) of a restored item: \(reason, privacy: .public)")
                }
            }
        }
    }

    /// Makes one folder on the live share; its parent must exist.
    func makeDirectory(_ path: String) async throws {
        try await perform(retrying: false) { try Self.check(csmb2_mkdir($0, path), $0) }
    }

    /// Renames on the live share, never onto a name that exists.
    func rename(_ path: String, to destination: String) async throws {
        try await perform(retrying: false) { try Self.check(csmb2_rename($0, path, destination), $0) }
    }

    /// Removes a file or an empty folder of the live share.
    func remove(_ path: String, isDirectory: Bool) async throws {
        try await perform(retrying: false) { try Self.check(csmb2_remove($0, path, isDirectory ? 1 : 0), $0) }
    }

    func setModified(_ path: String, isDirectory: Bool, to date: Date) async throws {
        try await perform(retrying: false) {
            try Self.check(csmb2_set_modified($0, path, isDirectory ? 1 : 0, date.timeIntervalSince1970), $0)
        }
    }

    /// Ends the session. A later call signs in again.
    func close() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                if case .connected(let connection) = self.state {
                    csmb2_disconnect(connection)
                    self.state = .untried
                }
                continuation.resume()
            }
        }
    }

    // MARK: The session

    private final class Records {
        var list: [DirectoryLister.Record] = []
    }

    private final class Names {
        var list: [String] = []
    }

    private final class Proceed {
        let ask: @Sendable (Int64) -> Bool
        init(ask: @escaping @Sendable (Int64) -> Bool) { self.ask = ask }
    }

    private func perform<T: Sendable>(retrying: Bool, _ body: @escaping (OpaquePointer) throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result {
                    do {
                        return try body(try self.connection())
                    } catch is ConnectionLost {
                        self.drop()
                        guard retrying else { throw HistoryError.failed("The connection to the server was lost.") }
                    }
                    do {
                        return try body(try self.connection())
                    } catch is ConnectionLost {
                        self.drop()
                        self.state = .unavailable
                        throw Unavailable()
                    }
                })
            }
        }
    }

    private func drop() {
        if case .connected(let connection) = state { csmb2_disconnect(connection) }
        state = .untried
    }

    private func connection() throws -> OpaquePointer {
        switch state {
        case .connected(let connection): return connection
        case .unavailable: throw Unavailable()
        case .untried: break
        }
        let log = Self.log
        state = .unavailable
        guard let login = logins.login(for: share) else {
            log.notice("No saved password to use for \(self.share.server, privacy: .public)")
            throw Unavailable()
        }
        let host = share.remountURL.host(percentEncoded: false) ?? ""
        let addresses = SMBAddress.candidates(host: host, port: share.remountURL.port)
        if addresses.isEmpty { log.notice("No address found for \(host, privacy: .public)") }
        var message = [CChar](repeating: 0, count: 256)
        for address in addresses {
            if let connection = csmb2_connect(address, share.name, login.user, login.password, 5, &message, message.count) {
                log.info("Connected to \(address, privacy: .public)")
                state = .connected(connection)
                return connection
            }
            log.notice("Could not connect to \(address, privacy: .public): \(String(cString: message), privacy: .public)")
        }
        throw Unavailable()
    }

    private static func check(_ status: UInt32, _ connection: OpaquePointer) throws {
        switch status {
        case 0: return
        case CSMB2_TRANSPORT: throw ConnectionLost()
        // Name not found, path not found, not a directory.
        case 0xC000_0034, 0xC000_003A, 0xC000_0103: throw HistoryError.notPresent
        case 0xC000_0022: throw HistoryError.denied
        case 0xC000_0035: throw NameTaken()
        default: throw HistoryError.failed(String(cString: csmb2_error(connection)))
        }
    }

    /// The capture's time as the Windows FILETIME a snapshot open carries; 0 for the live share.
    static func fileTime(_ capture: Capture?) -> UInt64 {
        guard let capture else { return 0 }
        return (UInt64(capture.date.timeIntervalSince1970.rounded()) + 11_644_473_600) * 10_000_000
    }
}
