import Foundation
import Testing
@testable import SMBHistoryCore

// Opt-in: the share `scripts/test-server/start.sh` serves and mounts, with its password.
//   eval "$(scripts/test-server/start.sh)" && swift test
private let environment = ProcessInfo.processInfo.environment
private let isEnabled = environment["SMB_HISTORY_TEST_MOUNT"] != nil && environment["SMB_HISTORY_TEST_PASSWORD"] != nil

private struct FixedLogin: SMBLoginSource {
    let password: String
    func login(for share: Share) -> SMBLogin? {
        SMBLogin(user: share.remountURL.user(percentEncoded: false) ?? "", password: password)
    }
}

/// The dates a backend has mounted: it makes one folder under its base directory for each.
private func mountCount(_ base: URL) -> Int {
    ((try? FileManager.default.contentsOfDirectory(atPath: base.path)) ?? []).count
}

/// The test share, a backend signed in with `password`, and a scratch folder on the share (its path relative to
/// the share root) that does not exist yet and is removed afterwards.
private func withBackend(
    password: String? = environment["SMB_HISTORY_TEST_PASSWORD"], _ body: (ShareBackend, Share, String, URL) async throws -> Void
) async throws {
    let (share, _) = try ShareResolver.resolve(URL(fileURLWithPath: environment["SMB_HISTORY_TEST_MOUNT"]!))
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("smbh-own-\(UUID().uuidString)")
    let scratch = ".scratch-\(UUID().uuidString)"  // hidden, so other live tests listing the share do not see it come and go
    let backend = ShareBackend(share: share, baseDirectory: base, logins: password.map(FixedLogin.init))
    defer {
        try? FileManager.default.removeItem(at: share.mountURL.appendingPathComponent(scratch))
        try? FileManager.default.removeItem(at: base)
    }
    do {
        try await body(backend, share, scratch, base)
    } catch {
        await backend.close()
        throw error
    }
    await backend.close()
}

/// What the folder holds as the server says it, hidden names included; the mount may not have caught up.
private func names(_ backend: ShareBackend, in folder: String) async throws -> [String] {
    try await backend.entries(relativePath: folder, moment: .now).map(\.name)
}

private func captures(_ backend: ShareBackend) async throws -> [Capture] {
    try await backend.captures(relativePath: "docs").sorted()
}

@Test(.enabled(if: isEnabled))
func historyIsReadOverTheOwnConnectionWithoutAMountUntilAFileIsRead() async throws {
    try await withBackend { backend, share, _, base in
        let dates = try await captures(backend)
        try #require(dates.count == 3)

        let now = try await backend.entries(relativePath: "docs", moment: .now)
        #expect(now.map(\.name) == ["a.txt", "big.bin", "sub"])
        #expect(now.first?.url == share.mountURL.appendingPathComponent("docs/a.txt"))
        var sizes: [Int64?] = []
        for date in dates {
            let entries = try await backend.entries(relativePath: "docs", moment: .capture(date))
            sizes.append(entries.first { $0.name == "a.txt" }?.size)
            #expect(entries.contains { $0.name == "sub" && $0.isDirectory })
        }
        #expect(sizes == [3, 11, 11])
        // The same file in two dates is the same version; a changed one is not.
        let first = try await backend.entries(relativePath: "docs", moment: .capture(dates[0]))
        let second = try await backend.entries(relativePath: "docs", moment: .capture(dates[1]))
        let third = try await backend.entries(relativePath: "docs", moment: .capture(dates[2]))
        #expect(second.first { $0.name == "a.txt" }?.modified == third.first { $0.name == "a.txt" }?.modified)
        #expect(first.first { $0.name == "a.txt" }?.modified != second.first { $0.name == "a.txt" }?.modified)
        #expect(first.contains { $0.name == "gone.txt" })
        #expect(!third.contains { $0.name == "gone.txt" })
        await #expect(throws: HistoryError.notPresent) {
            _ = try await backend.entries(relativePath: "nowhere", moment: .capture(dates[0]))
        }
        #expect(try await backend.deleted(relativePath: "docs", moment: .capture(dates[0])).isEmpty)
        #expect(mountCount(base) == 0)  // all of it without a mount

        let old = try #require(first.first { $0.name == "a.txt" })
        #expect(!FileManager.default.fileExists(atPath: old.url.path))
        try await backend.prepareToRead([old])
        #expect(try String(contentsOf: old.url, encoding: .utf8) == "one")
        #expect(mountCount(base) == 1)  // only the date that was read
    }
}

@Test(.enabled(if: isEnabled))
func aFileAndAFolderAreRestoredOnTheServerWithTheirDatesAndNothingIsMounted() async throws {
    try await withBackend { backend, share, scratch, base in
        let dates = try await captures(backend)
        let first = try await backend.entries(relativePath: "docs", moment: .capture(dates[0]))
        let folder = scratch + "/deeper"  // neither exists: both are made

        for name in ["a.txt", "big.bin", "sub"] {
            let entry = try #require(first.first { $0.name == name })
            let restored = await backend.restoreOnServer(entry, toFolder: folder, name: name, cancellation: .init()) { _ in }
            #expect(restored == .restored(share.mountURL.appendingPathComponent(folder).appendingPathComponent(name)))
        }
        // A name that is there is never replaced, and the attempt leaves nothing behind.
        let again = try #require(first.first { $0.name == "a.txt" })
        #expect(await backend.restoreOnServer(again, toFolder: folder, name: "a.txt", cancellation: .init()) { _ in } == .nameTaken)

        let restored = try await backend.entries(relativePath: folder, moment: .now)
        #expect(restored.map(\.name) == ["a.txt", "big.bin", "sub"])
        #expect(restored.map(\.size) == [3, 20_000_000, 0])
        #expect(restored.map(\.modified) == ["a.txt", "big.bin", "sub"].map { name in first.first { $0.name == name }!.modified })
        #expect(try await names(backend, in: folder + "/sub") == ["x.txt"])
        #expect(mountCount(base) == 0)

        // The mount shows them at once: each was renamed into place through it.
        let url = share.mountURL.appendingPathComponent(folder)
        #expect(try DirectoryLister.list(url).map(\.name) == ["a.txt", "big.bin", "sub"])
        #expect(try String(contentsOf: url.appendingPathComponent("a.txt"), encoding: .utf8) == "one")
        #expect(try String(contentsOf: url.appendingPathComponent("sub/x.txt"), encoding: .utf8) == "inner")
        let big = try Data(contentsOf: url.appendingPathComponent("big.bin"))
        #expect(big.count == 20_000_000)
        #expect(big.allSatisfy { $0 == UInt8(ascii: "x") })
    }
}

@Test(.enabled(if: isEnabled))
func aCancelledRestoreOnTheServerLeavesNothingBehind() async throws {
    try await withBackend { backend, _, scratch, _ in
        let dates = try await captures(backend)
        let first = try await backend.entries(relativePath: "docs", moment: .capture(dates[0]))
        let entry = try #require(first.first { $0.name == "big.bin" })
        let cancellation = RestoreCancellation()
        let result = await backend.restoreOnServer(entry, toFolder: scratch, name: "big.bin", cancellation: cancellation) { _ in
            cancellation.cancel()
        }
        #expect(result == .cancelled)
        #expect(try await backend.entries(relativePath: scratch, moment: .now).isEmpty)
        #expect(try await backend.deleted(relativePath: scratch, moment: .now).isEmpty)
    }
}

@Test(.enabled(if: isEnabled))
func aLoginTheServerRefusesFallsBackToMounts() async throws {
    try await withBackend(password: "not the password") { backend, share, scratch, base in
        let dates = try await captures(backend)
        let first = try await backend.entries(relativePath: "docs", moment: .capture(dates[0]))
        #expect(first.first { $0.name == "a.txt" }?.size == 3)
        #expect(mountCount(base) == 1)
        let entry = try #require(first.first { $0.name == "a.txt" })
        #expect(await backend.restoreOnServer(entry, toFolder: scratch, name: "a.txt", cancellation: .init()) { _ in } == .unavailable)
        #expect(!FileManager.default.fileExists(atPath: share.mountURL.appendingPathComponent(scratch).path))
    }
}

@Test(.enabled(if: isEnabled))
func aCopyThroughThisMacIsPublishedOnTheShareAndNeverOverAName() async throws {
    try await withBackend(password: nil) { backend, share, scratch, _ in
        let folder = share.mountURL.appendingPathComponent(scratch)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let source = share.mountURL.appendingPathComponent("docs/a.txt")

        #expect(await Restorer.restore(source: source, toFolder: folder, name: "a.txt") == .restored(folder.appendingPathComponent("a.txt")))
        guard case .nameTaken(let staged) = await Restorer.restore(source: source, toFolder: folder, name: "a.txt") else {
            Issue.record("a name that is there was not refused")
            return
        }
        Restorer.discard(staged: staged)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { !$0.hasPrefix("._") }
        #expect(names == ["a.txt"])
    }
}

/// An extended attribute as the mount reports it; nil when the item has none of that name.
private func attribute(_ name: String, of url: URL) -> String? {
    var buffer = [UInt8](repeating: 0, count: 256)
    let length = getxattr(url.path, name, &buffer, buffer.count, 0, 0)
    return length < 0 ? nil : String(decoding: buffer[..<length], as: UTF8.self)
}

@Test(.enabled(if: isEnabled))
func aRestoreOnTheServerBringsWhatAMacKeepsBesideTheContentsAsOfThatDate() async throws {
    try await withBackend { backend, share, scratch, _ in
        let last = try #require(try await captures(backend).last)
        let then = try await backend.entries(relativePath: "meta", moment: .capture(last))
        let file = try #require(then.first { $0.name == "tagged.txt" })
        let folder = try #require(then.first { $0.name == "dir" })
        for (entry, name) in [(file, "file.txt"), (folder, "folder")] {
            guard case .restored = await backend.restoreOnServer(entry, toFolder: scratch, name: name, cancellation: .init(), progress: { _ in })
            else {
                Issue.record("\(name) was not restored")
                return
            }
        }
        // That date's values, not today's: the note has changed since, and the file's tags were removed.
        for name in ["file.txt", "folder"] {
            let url = share.mountURL.appendingPathComponent(scratch).appendingPathComponent(name)
            #expect(attribute("com.example.note", of: url) == "then")
            #expect(attribute("com.apple.metadata:_kMDItemUserTags", of: url) == "tags then")
        }
        let restored = share.mountURL.appendingPathComponent(scratch).appendingPathComponent("file.txt")
        #expect(attribute("com.apple.ResourceFork", of: restored) == "fork then")
        #expect(try String(contentsOf: restored, encoding: .utf8) == "tagged")
    }
}

@Test(.enabled(if: isEnabled))
func aFolderBoundForTheShareIsCountedOnTheServerWithoutAMount() async throws {
    try await withBackend { backend, _, _, base in
        let first = try #require(try await captures(backend).first)
        let top = try await backend.entries(relativePath: "", moment: .capture(first))
        let docs = try #require(top.first { $0.name == "docs" })
        // a.txt (3), big.bin, gone.txt (4) and sub/x.txt (5).
        #expect(await backend.totalsOnServer(of: docs, cancellation: .init()) == ItemTotals(files: 4, bytes: 20_000_012))
        #expect(mountCount(base) == 0)
    }
}
