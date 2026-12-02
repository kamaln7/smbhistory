import Foundation
import Testing
@testable import SMBHistoryCore

private func scratchDirectory() throws -> URL {
    let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("listing-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url.resolvingSymlinksInPath()
}

private func write(_ url: URL, _ bytes: Int = 0) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(count: bytes).write(to: url)
}

/// Sets access and modification time (whole seconds, UTC epoch).
private func setTimes(_ url: URL, access: TimeInterval, modify: TimeInterval) {
    var times = [timeval(tv_sec: Int(access), tv_usec: 0), timeval(tv_sec: Int(modify), tv_usec: 0)]
    #expect(utimes(url.path, &times) == 0)
}

private func date(_ ts: timespec) -> Date {
    Date(timeIntervalSince1970: TimeInterval(ts.tv_sec) + TimeInterval(ts.tv_nsec) / 1e9)
}

@Test func listFieldsMatchStat() throws {
    let dir = try scratchDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    try write(dir.appendingPathComponent("file.bin"), 1234)
    try FileManager.default.createDirectory(at: dir.appendingPathComponent("folder"), withIntermediateDirectories: false)
    setTimes(dir.appendingPathComponent("file.bin"), access: 1_600_000_000, modify: 1_700_000_000)

    let entries = try DirectoryLister.list(dir)
    #expect(entries.map(\.name) == ["file.bin", "folder"])
    for entry in entries {
        var st = stat()
        #expect(stat(entry.url.path, &st) == 0)
        #expect(entry.fileID == UInt64(st.st_ino))
        #expect(entry.fileID != 0)
        #expect(entry.modified == date(st.st_mtimespec))
        #expect(entry.changed == date(st.st_ctimespec))
        #expect(entry.kind == .live)
        #expect(entry.isDirectory == ((st.st_mode & S_IFMT) == S_IFDIR))
    }
    #expect(entries[0].size == 1234)
    #expect(entries[0].modified == Date(timeIntervalSince1970: 1_700_000_000))
    #expect(entries[1].isDirectory)
    #expect(entries[1].size == 0)
}

@Test func listHidesDotNamesUnlessAsked() throws {
    let dir = try scratchDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    try write(dir.appendingPathComponent(".hidden"))
    try write(dir.appendingPathComponent("shown"))
    #expect(try DirectoryLister.list(dir).map(\.name) == ["shown"])
    #expect(try DirectoryLister.list(dir, includeHidden: true).map(\.name) == [".hidden", "shown"])
}

@Test func listSortsNamesLikeFinder() throws {
    let dir = try scratchDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    for name in ["IMG_10.jpg", "img_2.jpg", "IMG_1.jpg", "Zebra", "apple"] { try write(dir.appendingPathComponent(name)) }
    #expect(try DirectoryLister.list(dir).map(\.name) == ["apple", "IMG_1.jpg", "img_2.jpg", "IMG_10.jpg", "Zebra"])
}

@Test func listUnicodeNameKeepsURLReadable() throws {
    let dir = try scratchDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    try write(dir.appendingPathComponent("Ünï cödé #1 (a b).txt"), 3)
    let entry = try #require(try DirectoryLister.list(dir).first)
    #expect(try Data(contentsOf: entry.url).count == 3)
}

@Test func listMissingDirectoryIsNotPresent() throws {
    let dir = try scratchDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    #expect(throws: HistoryError.notPresent) { try DirectoryLister.list(dir.appendingPathComponent("nope")) }
}

@Test func listUnreadableDirectoryIsDenied() throws {
    try #require(getuid() != 0)
    let dir = try scratchDirectory()
    defer {
        chmod(dir.path, 0o700)
        try? FileManager.default.removeItem(at: dir)
    }
    try write(dir.appendingPathComponent("a"))
    chmod(dir.path, 0)
    #expect(throws: HistoryError.denied) { try DirectoryLister.list(dir) }
}

@Test func trashExistsOnlyForDirectory() throws {
    let root = try scratchDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    #expect(!TrashReader.exists(root: root))
    try write(root.appendingPathComponent(".recycle"))
    #expect(!TrashReader.exists(root: root))
    try FileManager.default.removeItem(at: root.appendingPathComponent(".recycle"))
    try FileManager.default.createDirectory(at: root.appendingPathComponent(".recycle"), withIntermediateDirectories: false)
    #expect(TrashReader.exists(root: root))
    #expect(!TrashReader.exists(root: root, repository: "bin"))
}

@Test func trashMapsCopiesToOriginalNameWithDeletionTimeFromAccessTime() throws {
    let root = try scratchDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let folder = root.appendingPathComponent(".recycle/Photos/2026", isDirectory: true)
    let old = folder.appendingPathComponent("a.jpg")
    let first = folder.appendingPathComponent("Copy #1 of a.jpg")
    let second = folder.appendingPathComponent("Copy #12 of a.jpg")
    try write(old, 10)
    try write(first, 20)
    try write(second, 30)
    try write(folder.appendingPathComponent("b.jpg"), 1)
    try write(folder.appendingPathComponent(".hidden"), 1)
    try FileManager.default.createDirectory(at: folder.appendingPathComponent("sub"), withIntermediateDirectories: false)
    setTimes(old, access: 1_000, modify: 5_000)
    setTimes(first, access: 3_000, modify: 5_001)
    setTimes(second, access: 2_000, modify: 5_002)
    setTimes(folder.appendingPathComponent("b.jpg"), access: 4_000, modify: 5_003)

    let entries = try TrashReader.deleted(root: root, relativePath: "Photos/2026")
    #expect(entries.map(\.name) == ["a.jpg", "a.jpg", "a.jpg", "b.jpg", "sub"])
    #expect(entries.map(\.size) == [20, 30, 10, 1, 0])
    #expect(entries[0].kind == .deleted(at: Date(timeIntervalSince1970: 3_000)))
    #expect(entries[1].kind == .deleted(at: Date(timeIntervalSince1970: 2_000)))
    #expect(entries[2].kind == .deleted(at: Date(timeIntervalSince1970: 1_000)))
    #expect(entries[0].modified == Date(timeIntervalSince1970: 5_001))
    #expect(entries[0].url.lastPathComponent == "Copy #1 of a.jpg")
    #expect(entries[4].isDirectory)
    #expect(entries[4].kind == .deleted(at: nil))
}

@Test func trashAtShareRootAndCustomRepository() throws {
    let root = try scratchDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    try write(root.appendingPathComponent("bin/x.txt"), 5)
    try write(root.appendingPathComponent(".recycle/ignored.txt"))
    let entries = try TrashReader.deleted(root: root, relativePath: "", repository: "bin")
    #expect(entries.map(\.name) == ["x.txt"])
}

@Test func trashMissingGivesEmpty() throws {
    let root = try scratchDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    #expect(try TrashReader.deleted(root: root, relativePath: "Photos").isEmpty)
    try FileManager.default.createDirectory(at: root.appendingPathComponent(".recycle"), withIntermediateDirectories: false)
    #expect(try TrashReader.deleted(root: root, relativePath: "Photos").isEmpty)
}

@Test func liveMountRootListsWithFileIDs() throws {
    guard let mount = ProcessInfo.processInfo.environment["SMB_HISTORY_TEST_MOUNT"] else { return }
    let entries = try DirectoryLister.list(URL(fileURLWithPath: mount), includeHidden: true)
    #expect(!entries.isEmpty)
    #expect(entries.allSatisfy { $0.fileID != 0 })
    for entry in entries.prefix(20) {
        var st = stat()
        #expect(stat(entry.url.path, &st) == 0)
        #expect(entry.fileID == UInt64(st.st_ino))
        if !entry.isDirectory { #expect(entry.size == Int64(st.st_size)) }
    }
}
