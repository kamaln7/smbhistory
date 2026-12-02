import Foundation

/// Private local folders that hold what Copy copied, one fresh folder per copy.
public enum ClipboardFolders {
    public static var defaultBase: URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("SMBHistory", isDirectory: true)
            .appendingPathComponent("Clipboard", isDirectory: true)
    }

    /// A new empty folder inside `base`.
    static func makeFresh(in base: URL) throws -> URL {
        let folder = base.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Removes every folder an earlier run left in `base`.
    public static func removeAll(in base: URL = defaultBase) {
        try? FileManager.default.removeItem(at: base)
    }
}
