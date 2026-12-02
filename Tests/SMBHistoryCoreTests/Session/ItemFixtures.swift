import Foundation
@testable import SMBHistoryCore

let utcCalendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
}()

@MainActor
func openItem(
    _ backend: FakeBackend, _ path: String, directory: Bool, share: Share = fakeShare,
    switchDelay: Duration = .seconds(30),
    clipboard: URL = FileManager.default.temporaryDirectory.appendingPathComponent("smbh-unused-clipboard")
) -> ItemModel {
    ItemModel(backend: backend, share: share, relativePath: path, isDirectory: directory, calendar: utcCalendar, clipboardBase: clipboard,
        switchDelay: switchDelay)
}

/// Scripts `folder`'s captures (given oldest to newest by number) and the entries at Now and at each of them.
func script(
    _ backend: FakeBackend, folder: String, now: [Entry]?, captures: [(Capture, [Entry]?)]
) async {
    await backend.setCaptures(folder, .success(captures.map(\.0).sorted(by: >)))
    if let now { await backend.setEntries(folder, .now, .success(now)) }
    for (capture, entries) in captures {
        if let entries { await backend.setEntries(folder, .capture(capture), .success(entries)) }
    }
}

/// A share in a temp directory with real files, and a save folder (the stand-in for Downloads) beside it. `live`
/// files are on the share now, `past` files in a capture, `trashed` files in the share's trash. Listings are
/// served the way the real backend would, from those directories.
@MainActor
final class World {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("smbh-world-\(UUID().uuidString)")
    let share: Share
    let saveFolder: URL
    let clipboard: URL
    let backend = FakeBackend()
    private var folders: Set<String> = [""]
    private var captures: [Capture] = []
    private var shareBefore: [String] = []

    init() throws {
        share = Share(mountURL: root.appendingPathComponent("share"), remountURL: URL(string: "smb://server/shared")!)
        saveFolder = root.appendingPathComponent("Downloads", isDirectory: true)
        clipboard = root.appendingPathComponent("clipboard")
        try FileManager.default.createDirectory(at: share.mountURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: saveFolder, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func pastRoot(_ capture: Capture) -> URL { root.appendingPathComponent("capture-\(capture.token)") }

    func live(_ files: [String: String]) throws { try write(files, under: share.mountURL) }

    func past(_ capture: Capture, _ files: [String: String]) throws {
        if !captures.contains(capture) { captures.append(capture) }
        try write(files, under: pastRoot(capture))
    }

    /// Files the share's trash holds for a folder; each was deleted at `at`.
    func trashed(_ files: [String: String], in folder: String, at: Date) throws {
        let directory = share.mountURL.appendingPathComponent(".recycle").appendingPathComponent(folder)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (name, content) in files {
            let file = directory.appendingPathComponent(name)
            try content.write(to: file, atomically: true, encoding: .utf8)
            var times = [timeval(tv_sec: Int(at.timeIntervalSince1970), tv_usec: 0)]
            times.append(times[0])
            utimes(file.path, &times)
        }
        folders.insert(folder)
    }

    func url(_ path: String) -> URL { share.mountURL.appendingPathComponent(path) }

    func saved(_ path: String) -> String? {
        try? String(contentsOf: saveFolder.appendingPathComponent(path), encoding: .utf8)
    }

    /// What the save folder holds, hidden staging files included.
    var savedNames: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: saveFolder.path)) ?? []).sorted()
    }

    /// Every path under the share, relative to it.
    func shareContents() -> [String] {
        let base = share.mountURL.path + "/"
        let walker = FileManager.default.enumerator(atPath: share.mountURL.path)
        return (walker?.allObjects as? [String] ?? []).map { $0.hasPrefix(base) ? String($0.dropFirst(base.count)) : $0 }.sorted()
    }

    /// Nothing was created, changed or removed under the share since the model was opened.
    var shareIsUntouched: Bool { shareContents() == shareBefore }

    func open(_ path: String, directory: Bool) async throws -> ItemModel {
        var ancestor = path
        while !ancestor.isEmpty {
            folders.insert(ancestor)
            ancestor = Screen.parent(of: ancestor)
        }
        for folder in folders {
            await backend.setLive(folder, folder.isEmpty ? share.mountURL : url(folder))
            await backend.setCaptures(folder, .success(captures.sorted(by: >)))
            await backend.setDeleted(folder, .now, .success((try? TrashReader.deleted(root: share.mountURL, relativePath: folder)) ?? []))
            for capture in captures {
                var isDirectory: ObjCBool = false
                let past = folder.isEmpty ? pastRoot(capture) : pastRoot(capture).appendingPathComponent(folder)
                if FileManager.default.fileExists(atPath: past.path, isDirectory: &isDirectory), isDirectory.boolValue {
                    await backend.setEntries(folder, .capture(capture), .success(try DirectoryLister.list(past)))
                }
            }
        }
        shareBefore = shareContents()
        let model = ItemModel(
            backend: backend, share: share, relativePath: path, isDirectory: directory, calendar: utcCalendar,
            clipboardBase: clipboard, saveFolder: saveFolder, switchDelay: .seconds(30))
        await model.settled()
        return model
    }

    private func write(_ files: [String: String], under base: URL) throws {
        for (path, content) in files {
            let file = base.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try content.write(to: file, atomically: true, encoding: .utf8)
            var folder = Screen.parent(of: path)
            while !folder.isEmpty {
                folders.insert(folder)
                folder = Screen.parent(of: folder)
            }
        }
    }
}
