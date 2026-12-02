import Foundation

/// A mounted SMB share, identified by where macOS says it can be remounted from.
public struct Share: Hashable, Sendable {
    /// Root of the live mount, e.g. the volume's directory.
    public let mountURL: URL
    /// `smb://user@server/share`, from the volume's remount URL.
    public let remountURL: URL

    public init(mountURL: URL, remountURL: URL) {
        self.mountURL = mountURL
        self.remountURL = remountURL
    }

    public var server: String { remountURL.host ?? "" }
    public var name: String { remountURL.lastPathComponent }
}

/// One server snapshot of a share.
public struct Capture: Hashable, Sendable, Comparable {
    /// The SMB token, `@GMT-YYYY.MM.DD-HH.MM.SS`.
    public let token: String
    /// The capture time the token encodes (UTC).
    public let date: Date

    public init(token: String, date: Date) {
        self.token = token
        self.date = date
    }

    public static func < (lhs: Capture, rhs: Capture) -> Bool { lhs.date < rhs.date }
}

/// A point in a folder's history: the live state, or one capture.
public enum Moment: Hashable, Sendable {
    case now
    case capture(Capture)
}

extension Moment {
    /// The capture time; nil for Now.
    public var date: Date? {
        if case .capture(let capture) = self { return capture.date }
        return nil
    }
}

/// What must match for a file to count as unchanged between two captures.
public struct Fingerprint: Hashable, Sendable {
    public let fileID: UInt64
    public let size: Int64
    public let modified: Date
    public let changed: Date

    public init(fileID: UInt64, size: Int64, modified: Date, changed: Date) {
        self.fileID = fileID
        self.size = size
        self.modified = modified
        self.changed = changed
    }
}

public enum EntryKind: Hashable, Sendable {
    case live
    /// Held by the share's trash; `at` is when it was deleted, if the server records it.
    case deleted(at: Date?)
}

/// One item of a folder as of one moment.
public struct Entry: Hashable, Sendable {
    /// Where to read it: on the live mount, a snapshot mount, or inside the trash.
    public let url: URL
    /// The name to show. For a deleted item, the name it had before deletion.
    public let name: String
    public let isDirectory: Bool
    public let size: Int64
    public let modified: Date
    public let changed: Date
    public let fileID: UInt64
    public let kind: EntryKind

    public init(url: URL, name: String, isDirectory: Bool, size: Int64, modified: Date, changed: Date, fileID: UInt64, kind: EntryKind) {
        self.url = url
        self.name = name
        self.isDirectory = isDirectory
        self.size = size
        self.modified = modified
        self.changed = changed
        self.fileID = fileID
        self.kind = kind
    }

    public var fingerprint: Fingerprint {
        Fingerprint(fileID: fileID, size: size, modified: modified, changed: changed)
    }
}

/// The failures the window tells apart.
public enum HistoryError: Error, Equatable, Sendable {
    /// The path is not on a mounted SMB share.
    case notOnSMBShare
    /// The share is no longer mounted or reachable.
    case disconnected
    case denied
    /// The capture no longer exists on the server.
    case expired
    /// The share exposes no captures.
    case noCaptures
    /// The folder or item does not exist at this moment.
    case notPresent
    case failed(String)
}

/// Mounts one capture of a share read-only at a private path.
public protocol SnapshotMounting: Sendable {
    /// `mountPoint` is an existing empty directory at a real (symlink-free) path.
    func mount(share: Share, capture: Capture, at mountPoint: URL) async throws
    func unmount(_ mountPoint: URL) async throws
}
