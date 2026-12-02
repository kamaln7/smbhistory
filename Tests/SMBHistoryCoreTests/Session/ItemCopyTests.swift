import Foundation
import Testing
@testable import SMBHistoryCore

private let c1 = fakeCapture(1)
private let c2 = fakeCapture(2)

/// A share with "docs": `a.txt` and `b.txt` as they are now and as they were at c2, and `a.txt` at c1.
@MainActor
private func docsWorld() throws -> World {
    let world = try World()
    try world.live(["docs/b.txt": "live b"])
    try world.past(c2, ["docs/a.txt": "old a", "docs/b.txt": "old b", "docs/sub/x.txt": "old x"])
    try world.past(c1, ["docs/a.txt": "older a"])
    try world.live(["docs/sub/x.txt": "live x"])
    return world
}

// MARK: Save to Downloads

@MainActor @Test func restoreSavesIntoTheSaveFolderUnderTheOriginalNameAndTouchesNothingOnTheShare() async throws {
    let world = try docsWorld()
    let model = try await world.open("docs", directory: true)
    model.pick(.capture(c2))  // a folder opens on Now; copies are of an earlier date
    #expect(model.shown.picked == .capture(c2))
    model.click("a.txt", .replace)

    await model.restoreAsCopy()

    #expect(world.saved("a.txt") == "old a")
    #expect(world.savedNames == ["a.txt"])  // no staging file left behind
    guard case .saved(let urls, let folder) = model.copy else {
        Issue.record("not saved: \(model.copy)")
        return
    }
    #expect(urls.map(\.lastPathComponent) == ["a.txt"])
    #expect(urls.first?.deletingLastPathComponent().path == world.saveFolder.path)
    #expect(folder == "Downloads")
    #expect(world.shareIsUntouched)
}

@MainActor @Test func restoreNamesTheCopyByCaptureTimeWhenTheNameIsOccupiedInTheSaveFolder() async throws {
    let world = try docsWorld()
    try "mine".write(to: world.saveFolder.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
    let model = try await world.open("docs/a.txt", directory: false)
    #expect(model.shown.picked == .capture(c2))

    await model.restoreAsCopy()

    let name = RestoreNaming.restoredName(for: "a.txt", date: c2.date, timeZone: utcCalendar.timeZone)
    #expect(name == "a (Restored 2026-01-02 12.00.00).txt")
    #expect(world.saved("a.txt") == "mine")  // what was there is untouched
    #expect(world.saved(name) == "old a")
    guard case .saved(let urls, _) = model.copy else {
        Issue.record("not saved: \(model.copy)")
        return
    }
    #expect(urls.map(\.lastPathComponent) == [name])
    #expect(world.shareIsUntouched)
}

@MainActor @Test func restoringSeveralItemsSavesEachAndAFolderWithItsTree() async throws {
    let world = try docsWorld()
    let model = try await world.open("docs", directory: true)
    model.pick(.capture(c2))  // a folder opens on Now; copies are of an earlier date
    model.click("a.txt", .replace)
    model.click("sub", .toggle)

    await model.restoreAsCopy()

    #expect(world.saved("a.txt") == "old a")
    #expect(world.saved("sub/x.txt") == "old x")
    #expect(world.saved("b.txt") == nil)  // not selected
    guard case .saved(let urls, _) = model.copy else {
        Issue.record("not saved: \(model.copy)")
        return
    }
    #expect(Set(urls.map(\.lastPathComponent)) == ["a.txt", "sub"])
    #expect(world.shareIsUntouched)
}

@MainActor @Test func aCancelledRestoreLeavesNothingBehind() async throws {
    let world = try World()
    try world.live(["docs/keep.txt": "k"])
    try world.past(c2, ["docs/a.txt": String(repeating: "x", count: 100_000)])
    let model = try await world.open("docs/a.txt", directory: false)

    let restoring = Task { await model.restoreAsCopy() }
    restoring.cancel()
    await restoring.value

    #expect(model.copy == .idle)
    #expect(world.savedNames.isEmpty)  // neither the copy nor its hidden staging item
    #expect(world.shareIsUntouched)
}

@MainActor @Test func aCopyThatCannotBeReadSaysSoInOnePlainSentenceAndLeavesNothing() async throws {
    let world = try docsWorld()
    let model = try await world.open("docs/a.txt", directory: false)
    try FileManager.default.removeItem(at: world.pastRoot(c2).appendingPathComponent("docs/a.txt"))  // gone mid-way

    await model.restoreAsCopy()

    #expect(model.copy == .failed("Couldn't save a.txt: No such file or directory"))
    #expect(world.savedNames.isEmpty)
    #expect(world.shareIsUntouched)
}

// MARK: The outcome stays

@MainActor @Test func theOutcomeSurvivesPickingSelectingOpeningAndGoingUp() async throws {
    let world = try docsWorld()
    let model = try await world.open("docs", directory: true)
    model.pick(.capture(c2))  // a folder opens on Now; copies are of an earlier date
    model.click("a.txt", .replace)
    await model.restoreAsCopy()
    guard case .saved = model.copy else {
        Issue.record("not saved: \(model.copy)")
        return
    }
    let saved = model.copy

    model.pick(.capture(c1))
    #expect(model.copy == saved)
    model.click("a.txt", .replace)
    model.clearSelection()
    #expect(model.copy == saved)
    model.pick(.now)
    model.open("sub")
    await model.settled()
    #expect(model.shown.path == "docs/sub")
    #expect(model.copy == saved)
    model.openAncestor(model.pathSegments[1])
    #expect(model.shown.path == "docs")
    #expect(model.copy == saved)
}

@MainActor @Test func aFailedOutcomeAlsoStaysAndTheNextSuccessReplacesIt() async throws {
    let world = try docsWorld()
    let model = try await world.open("docs", directory: true)
    model.pick(.capture(c2))  // a folder opens on Now; copies are of an earlier date
    try FileManager.default.removeItem(at: world.pastRoot(c2).appendingPathComponent("docs/a.txt"))
    model.click("a.txt", .replace)
    await model.restoreAsCopy()
    #expect(model.copy == .failed("Couldn't save a.txt: No such file or directory"))

    model.pick(.capture(c1))
    model.pick(.capture(c2))
    #expect(model.copy == .failed("Couldn't save a.txt: No such file or directory"))

    model.click("b.txt", .replace)
    await model.restoreAsCopy()
    guard case .saved(let urls, _) = model.copy else {
        Issue.record("not saved: \(model.copy)")
        return
    }
    #expect(urls.map(\.lastPathComponent) == ["b.txt"])
}

@MainActor @Test func aNewCopyReplacesTheLastOutcome() async throws {
    let world = try docsWorld()
    let model = try await world.open("docs", directory: true)
    model.pick(.capture(c2))  // a folder opens on Now; copies are of an earlier date
    model.click("a.txt", .replace)
    await model.restoreAsCopy()
    model.click("b.txt", .replace)

    let urls = await model.copyToClipboard()

    #expect(model.copy == .copied(urls: urls))
}

// MARK: Copy

@MainActor @Test func theClipboardCopyLandsInAFreshPrivateFolderUnderItsOriginalNames() async throws {
    let world = try docsWorld()
    let model = try await world.open("docs", directory: true)
    model.pick(.capture(c2))  // a folder opens on Now; copies are of an earlier date
    model.click("a.txt", .replace)
    model.click("b.txt", .toggle)

    let first = await model.copyToClipboard()

    #expect(Set(first.map(\.lastPathComponent)) == ["a.txt", "b.txt"])
    #expect(Set(first.map { $0.deletingLastPathComponent().path }).count == 1)
    #expect(first.allSatisfy { $0.path.hasPrefix(world.clipboard.path + "/") })
    #expect(try first.map { try String(contentsOf: $0, encoding: .utf8) }.sorted() == ["old a", "old b"])
    #expect(model.copy == .copied(urls: first))
    #expect(world.savedNames.isEmpty)
    #expect(world.shareIsUntouched)

    let second = await model.copyToClipboard()
    #expect(second.first?.deletingLastPathComponent() != first.first?.deletingLastPathComponent())
}

@MainActor @Test func aCancelledClipboardCopyReturnsNothingAndLeavesNoFolder() async throws {
    let world = try docsWorld()
    let model = try await world.open("docs/a.txt", directory: false)

    let copying = Task { await model.copyToClipboard() }
    copying.cancel()
    let urls = await copying.value

    #expect(urls.isEmpty)
    #expect(model.copy == .idle)
    #expect((try? FileManager.default.contentsOfDirectory(atPath: world.clipboard.path)) ?? [] == [])
}

@Test func oldClipboardFoldersAreRemovedAtLaunch() throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("smbh-clip-\(UUID().uuidString)")
    let old = try ClipboardFolders.makeFresh(in: base)
    try "x".write(to: old.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)

    ClipboardFolders.removeAll(in: base)

    #expect(!FileManager.default.fileExists(atPath: old.path))
}
