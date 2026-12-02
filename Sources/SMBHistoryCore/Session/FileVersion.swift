import Foundation

/// One earlier state of a file: what it was while the folder's dates held it unchanged.
public struct FileVersion: Hashable, Identifiable, Sendable {
    /// The newest date that holds this state; Now when it is the current one.
    public let moment: Moment
    /// The file as of `moment`: its size, its modified time, and where to read it.
    public let entry: Entry
    /// The picked date shows this state.
    public let isShown: Bool

    public var id: Moment { moment }

    /// It is the file as it is now.
    public var isCurrent: Bool { moment == .now }
}

/// A version of a file as one row under it in the folder's list.
public struct VersionItem: Hashable, Identifiable, Sendable {
    /// The id of the file's own row.
    public let parent: String
    public let version: FileVersion

    /// Unique among all rows: the file's id and the version's date, apart by a character no name holds.
    public var id: String {
        switch version.moment {
        case .now: parent + "\0now"
        case .capture(let capture): parent + "\0" + capture.token
        }
    }

    public var entry: Entry { version.entry }
    public var name: String { version.entry.name }
}
