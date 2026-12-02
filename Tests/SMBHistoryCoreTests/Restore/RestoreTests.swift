import Darwin
import Foundation
import Testing
@testable import SMBHistoryCore

private func makeTempFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("smbh-restore-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func stagingItems(in folder: URL) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasPrefix(".smb-history-") }
}

private func setXattr(_ name: String, _ value: String, on url: URL) {
    _ = value.withCString { setxattr(url.path, name, $0, strlen($0), 0, 0) }
}

private func getXattr(_ name: String, on url: URL) -> String? {
    var buffer = [CChar](repeating: 0, count: 256)
    let n = getxattr(url.path, name, &buffer, buffer.count - 1, 0, 0)
    return n < 0 ? nil : String(cString: buffer)
}

private final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T
    init(_ value: T) { stored = value }
    func update(_ change: (inout T) -> Void) { lock.withLock { change(&stored) } }
    var value: T { lock.withLock { stored } }
}

private let date = Date(timeIntervalSince1970: 1_796_245_203) // 2026-12-02 21:00:03 UTC
private let utc = TimeZone(identifier: "UTC")!

// MARK: - Naming

@Test func restoredNameInsertsStampBeforeLastExtension() {
    #expect(RestoreNaming.restoredName(for: "photo.jpg", date: date, timeZone: utc) == "photo (Restored 2026-12-02 21.00.03).jpg")
    #expect(RestoreNaming.restoredName(for: "a.tar.gz", date: date, timeZone: utc) == "a.tar (Restored 2026-12-02 21.00.03).gz")
}

@Test func restoredNameWithoutExtensionHasNoDot() {
    #expect(RestoreNaming.restoredName(for: "Makefile", date: date, timeZone: utc) == "Makefile (Restored 2026-12-02 21.00.03)")
    #expect(RestoreNaming.restoredName(for: ".bashrc", date: date, timeZone: utc) == ".bashrc (Restored 2026-12-02 21.00.03)")
}

@Test func restoredNameUsesTheGivenTimeZone() {
    let tokyo = TimeZone(identifier: "Asia/Tokyo")!
    #expect(RestoreNaming.restoredName(for: "x.txt", date: date, timeZone: tokyo) == "x (Restored 2026-12-03 06.00.03).txt")
}

@Test func suggestedNameKeepsFreeOriginal() throws {
    let folder = try makeTempFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    #expect(RestoreNaming.suggestedName(for: "a.txt", date: date, in: folder, timeZone: utc) == "a.txt")
}

@Test func suggestedNameTreatsCaseOnlyDifferenceAsTaken() throws {
    let folder = try makeTempFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    try Data().write(to: folder.appendingPathComponent("Photo.JPG"))
    #expect(RestoreNaming.suggestedName(for: "photo.jpg", date: date, in: folder, timeZone: utc) == "photo (Restored 2026-12-02 21.00.03).jpg")
}

@Test func suggestedNameCountsUpWhenRestoredNameIsAlsoTaken() throws {
    let folder = try makeTempFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    try Data().write(to: folder.appendingPathComponent("a.txt"))
    try Data().write(to: folder.appendingPathComponent("a (Restored 2026-12-02 21.00.03).txt"))
    #expect(RestoreNaming.suggestedName(for: "a.txt", date: date, in: folder, timeZone: utc) == "a (Restored 2026-12-02 21.00.03) 2.txt")
    try Data().write(to: folder.appendingPathComponent("a (Restored 2026-12-02 21.00.03) 2.txt"))
    #expect(RestoreNaming.suggestedName(for: "a.txt", date: date, in: folder, timeZone: utc) == "a (Restored 2026-12-02 21.00.03) 3.txt")
}

// MARK: - Restore

@Test func restoredFileKeepsBytesAttributesAndModificationDate() async throws {
    let root = try makeTempFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("source.bin")
    let destination = root.appendingPathComponent("dest")
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
    let bytes = Data((0..<100_000).map { UInt8($0 % 251) })
    try bytes.write(to: source)
    setXattr("com.example.note", "hello", on: source)
    let modified = Date(timeIntervalSince1970: 1_500_000_000)
    try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: source.path)

    let reports = Box<[RestoreProgress]>([])
    let outcome = await Restorer.restore(source: source, toFolder: destination, name: "copy.bin") { p in reports.update { $0.append(p) } }

    let final = destination.appendingPathComponent("copy.bin")
    #expect(outcome == .restored(final))
    #expect(try Data(contentsOf: final) == bytes)
    #expect(getXattr("com.example.note", on: final) == "hello")
    let restoredDate = try FileManager.default.attributesOfItem(atPath: final.path)[.modificationDate] as? Date
    #expect(restoredDate == modified)
    #expect(stagingItems(in: destination).isEmpty)
    #expect(reports.value.last?.totalBytes == 100_000)
    #expect(reports.value.last?.completedBytes == 100_000)
    #expect(try Data(contentsOf: source) == bytes)
}

@Test func restoredFolderKeepsItsContents() async throws {
    let root = try makeTempFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("album")
    let nested = source.appendingPathComponent("nested")
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    try Data("one".utf8).write(to: source.appendingPathComponent("1.txt"))
    try Data("two".utf8).write(to: nested.appendingPathComponent("2.txt"))
    let destination = root.appendingPathComponent("dest")
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

    let reports = Box<[RestoreProgress]>([])
    let outcome = await Restorer.restore(source: source, toFolder: destination, name: "album") { p in reports.update { $0.append(p) } }

    let final = destination.appendingPathComponent("album")
    #expect(outcome == .restored(final))
    #expect(try String(contentsOf: final.appendingPathComponent("1.txt"), encoding: .utf8) == "one")
    #expect(try String(contentsOf: final.appendingPathComponent("nested/2.txt"), encoding: .utf8) == "two")
    #expect(stagingItems(in: destination).isEmpty)
    #expect(reports.value.last?.totalBytes == 6)
    #expect(reports.value.last?.completedBytes == 6)
}

@Test func occupiedNameKeepsExistingItemAndStagedCopyCanBePublishedElsewhere() async throws {
    let root = try makeTempFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("source.txt")
    try Data("from snapshot".utf8).write(to: source)
    let destination = root.appendingPathComponent("dest")
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
    let existing = destination.appendingPathComponent("a.txt")
    try Data("live".utf8).write(to: existing)

    let outcome = await Restorer.restore(source: source, toFolder: destination, name: "a.txt")
    guard case .nameTaken(let staged) = outcome else {
        Issue.record("expected nameTaken, got \(outcome)")
        return
    }
    #expect(try String(contentsOf: existing, encoding: .utf8) == "live")
    #expect(try String(contentsOf: staged, encoding: .utf8) == "from snapshot")
    #expect(staged.lastPathComponent.hasPrefix(".smb-history-") && staged.lastPathComponent.hasSuffix(".tmp"))

    let renamed = await Restorer.publish(staged: staged, as: "b.txt")
    #expect(renamed == .restored(destination.appendingPathComponent("b.txt")))
    #expect(try String(contentsOf: destination.appendingPathComponent("b.txt"), encoding: .utf8) == "from snapshot")
    #expect(try String(contentsOf: existing, encoding: .utf8) == "live")
    #expect(stagingItems(in: destination).isEmpty)
}

@Test func occupiedFolderNameIsNeverMergedInto() async throws {
    let root = try makeTempFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("album")
    try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
    try Data("new".utf8).write(to: source.appendingPathComponent("new.txt"))
    let destination = root.appendingPathComponent("dest")
    let existing = destination.appendingPathComponent("album")
    try FileManager.default.createDirectory(at: existing, withIntermediateDirectories: true)
    try Data("old".utf8).write(to: existing.appendingPathComponent("old.txt"))

    let outcome = await Restorer.restore(source: source, toFolder: destination, name: "album")
    guard case .nameTaken(let staged) = outcome else {
        Issue.record("expected nameTaken, got \(outcome)")
        return
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: existing.path) == ["old.txt"])
    Restorer.discard(staged: staged)
    #expect(stagingItems(in: destination).isEmpty)
}

@Test func cancellingALargeCopyLeavesNothingBehind() async throws {
    let root = try makeTempFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("big.bin")
    FileManager.default.createFile(atPath: source.path, contents: nil)
    let handle = try FileHandle(forWritingTo: source)
    let chunk = Data(repeating: 0xAB, count: 1 << 20)
    for _ in 0..<128 { try handle.write(contentsOf: chunk) }
    try handle.close()
    let destination = root.appendingPathComponent("dest")
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

    let cancellation = RestoreCancellation()
    let outcome = await Restorer.restore(source: source, toFolder: destination, name: "big.bin", cancellation: cancellation) { p in
        if p.completedBytes > 0 { cancellation.cancel() }
    }
    #expect(outcome == .cancelled)
    #expect(try FileManager.default.contentsOfDirectory(atPath: destination.path).isEmpty)
}

@Test func alreadyCancelledRestoreDoesNothing() async throws {
    let root = try makeTempFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("s.txt")
    try Data("x".utf8).write(to: source)
    let cancellation = RestoreCancellation()
    cancellation.cancel()
    let outcome = await Restorer.restore(source: source, toFolder: root, name: "t.txt", cancellation: cancellation)
    #expect(outcome == .cancelled)
    #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("t.txt").path))
    #expect(stagingItems(in: root).isEmpty)
}

@Test func missingSourceFailsAndLeavesNothing() async throws {
    let root = try makeTempFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let outcome = await Restorer.restore(source: root.appendingPathComponent("gone.txt"), toFolder: root, name: "gone.txt")
    guard case .failed = outcome else {
        Issue.record("expected failed, got \(outcome)")
        return
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
}

@Test func namesWithPathSeparatorsAreRefused() async throws {
    let root = try makeTempFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("s.txt")
    try Data("x".utf8).write(to: source)
    let outcome = await Restorer.restore(source: source, toFolder: root, name: "../evil.txt")
    guard case .failed = outcome else {
        Issue.record("expected failed, got \(outcome)")
        return
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["s.txt"])
}
