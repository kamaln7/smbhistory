import Foundation

/// Finds the mounted SMB share that holds a path.
public enum ShareResolver {
    /// `relativePath` is `url` relative to the share root: no leading or trailing slash, "" for the root.
    /// The nearest existing ancestor decides the volume when `url` itself does not exist.
    public static func resolve(_ url: URL) throws -> (share: Share, relativePath: String) {
        let (existing, missing) = nearestExisting(url.standardizedFileURL.path)
        // realpath, not Foundation's resolver, which drops "/private" and so disagrees with the mount table.
        guard let resolved = realpath(existing, nil) else { throw HistoryError.notOnSMBShare }
        defer { free(resolved) }
        let real = String(cString: resolved)

        var info = statfs()
        guard statfs(real, &info) == 0 else { throw HistoryError.notOnSMBShare }
        guard fsString(info.f_fstypename) == "smbfs" else { throw HistoryError.notOnSMBShare }

        let mount = fsString(info.f_mntonname)
        let mountURL = URL(fileURLWithPath: mount, isDirectory: true)
        guard let remount = try? mountURL.resourceValues(forKeys: [.volumeURLForRemountingKey]).volumeURLForRemounting,
              remount.scheme == "smb"
        else { throw HistoryError.failed("The share has no smb remount URL.") }

        let full = missing.isEmpty ? real : (real as NSString).appendingPathComponent(missing)
        let prefix = mount.hasSuffix("/") ? mount : mount + "/"
        let relative = full == mount ? "" : String(full.dropFirst(prefix.count))
        return (Share(mountURL: mountURL, remountURL: remount), relative.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
    }

    /// Splits `path` into its longest existing ancestor and the remainder below it.
    private static func nearestExisting(_ path: String) -> (existing: String, missing: String) {
        var existing = path
        var missing: [String] = []
        while existing != "/", !FileManager.default.fileExists(atPath: existing) {
            missing.insert((existing as NSString).lastPathComponent, at: 0)
            existing = (existing as NSString).deletingLastPathComponent
        }
        return (existing, missing.joined(separator: "/"))
    }

    private static func fsString<T>(_ tuple: T) -> String {
        withUnsafeBytes(of: tuple) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}
