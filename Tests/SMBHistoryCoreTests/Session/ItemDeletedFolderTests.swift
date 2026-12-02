import Foundation
import Testing
@testable import SMBHistoryCore

private let c1 = fakeCapture(1)
private let c2 = fakeCapture(2)

// MARK: What the window says about a deleted folder

@MainActor @Test func aDeletedFolderIsDeletedNowAndItsItemsCarryNoCaption() async throws {
    let world = try World()
    try world.live(["keep.txt": "x"])
    try world.past(c2, ["gone/a.txt": "a", "gone/b.txt": "b"])
    let model = try await world.open("gone", directory: true)

    #expect(model.shown.isDeletedNow)
    #expect(model.shown.picked == .capture(c2))
    #expect(model.shown.items.map(\.name) == ["a.txt", "b.txt"])
    #expect(model.shown.items.allSatisfy { !$0.noLongerHere })
}

@MainActor @Test func inAFolderThatExistsAnItemThatIsGoneKeepsItsCaption() async throws {
    let world = try World()
    try world.live(["docs/b.txt": "b2"])
    try world.past(c2, ["docs/a.txt": "a", "docs/b.txt": "b"])
    let model = try await world.open("docs", directory: true)
    model.pick(.capture(c2))

    #expect(!model.shown.isDeletedNow)
    #expect(model.shown.items.map(\.name) == ["a.txt", "b.txt"])
    #expect(model.shown.items.map(\.noLongerHere) == [true, false])
}

@MainActor @Test func aSubfolderOfADeletedFolderIsDeletedToo() async throws {
    let world = try World()
    try world.past(c2, ["gone/inner/x.txt": "x"])
    let model = try await world.open("gone", directory: true)
    model.open("inner")
    await model.settled()

    #expect(model.shown.path == "gone/inner")
    #expect(model.shown.isDeletedNow)
    #expect(model.shown.items.allSatisfy { !$0.noLongerHere })
}

@MainActor @Test func aDeletedFileIsDeletedNowAndAFileThatIsThereIsNot() async throws {
    let world = try World()
    try world.live(["docs/here.txt": "h"])
    try world.past(c2, ["docs/here.txt": "h0", "docs/gone.txt": "g"])

    let gone = try await world.open("docs/gone.txt", directory: false)
    #expect(gone.shown.isDeletedNow)
    let here = try await world.open("docs/here.txt", directory: false)
    #expect(!here.shown.isDeletedNow)
    let folder = try await world.open("docs", directory: true)
    #expect(!folder.shown.isDeletedNow)
}

@MainActor @Test func restoreFolderIsOfferedOnlyForADeletedFolderWithADatePicked() async throws {
    let world = try World()
    try world.live(["docs/b.txt": "b2"])
    try world.past(c2, ["docs/b.txt": "b", "gone/a.txt": "a"])

    let live = try await world.open("docs", directory: true)
    #expect(!live.canRestoreFolder)
    let gone = try await world.open("gone", directory: true)
    #expect(gone.canRestoreFolder)
    gone.pick(.capture(c2))
    #expect(gone.canRestoreFolder)
    let file = try await world.open("docs/b.txt", directory: false)
    #expect(!file.canRestoreFolder)
}

// MARK: Save Folder to Downloads

@MainActor @Test func restoreFolderSavesTheTreeAsOfTheDateIntoTheSaveFolder() async throws {
    let world = try World()
    try world.live(["keep.txt": "x"])
    try world.past(c2, ["proj/a.txt": "new a", "proj/inner/b.txt": "new b"])
    try world.past(c1, ["proj/a.txt": "old a", "proj/inner/deep/c.txt": "old c"])
    let model = try await world.open("proj", directory: true)
    model.pick(.capture(c1))
    #expect(model.canRestoreFolder)

    await model.restoreFolder()

    #expect(world.saved("proj/a.txt") == "old a")  // the picked date, not the newest
    #expect(world.saved("proj/inner/deep/c.txt") == "old c")
    #expect(world.saved("proj/inner/b.txt") == nil)
    #expect(world.savedNames == ["proj"])  // no staging item left behind
    guard case .saved(let urls, let folder) = model.copy else {
        Issue.record("not saved: \(model.copy)")
        return
    }
    #expect(urls.map(\.lastPathComponent) == ["proj"])
    #expect(folder == "Downloads")
    #expect(model.shown.isDeletedNow)  // nothing on the share changed: the banner stays
    #expect(world.shareIsUntouched)
}

@MainActor @Test func restoreFolderTakesTheSuffixedNameWhenTheNameIsOccupied() async throws {
    let world = try World()
    try world.past(c2, ["proj/a.txt": "a"])
    try FileManager.default.createDirectory(at: world.saveFolder.appendingPathComponent("proj"), withIntermediateDirectories: true)
    let model = try await world.open("proj", directory: true)

    await model.restoreFolder()

    let name = RestoreNaming.restoredName(for: "proj", date: c2.date, timeZone: utcCalendar.timeZone)
    #expect(world.saved("\(name)/a.txt") == "a")
    #expect(world.savedNames == [name, "proj"].sorted())
    #expect(world.shareIsUntouched)
}

@MainActor @Test func restoreFolderOfANestedDeletedFolderSavesItByItsOwnName() async throws {
    let world = try World()
    try world.past(c2, ["gone/mid/proj/a.txt": "a"])
    let model = try await world.open("gone/mid/proj", directory: true)

    await model.restoreFolder()

    #expect(world.saved("proj/a.txt") == "a")
    #expect(!FileManager.default.fileExists(atPath: world.url("gone").path))  // no parents made again
    #expect(world.shareIsUntouched)
}

@MainActor @Test func aCancelledRestoreFolderLeavesNothingBehind() async throws {
    let world = try World()
    try world.past(c2, ["proj/a.txt": "a"])
    let model = try await world.open("proj", directory: true)

    let restoring = Task { await model.restoreFolder() }
    restoring.cancel()
    await restoring.value

    #expect(model.copy == .idle)
    #expect(world.savedNames.isEmpty)
    #expect(world.shareIsUntouched)
}

// MARK: The path bar

@MainActor @Test func theFirstMissingFolderAndEverythingBelowItAreDimmed() async throws {
    let world = try World()
    try world.live(["docs/keep.txt": "x"])
    try world.past(c2, ["docs/gone/inner/a.txt": "a"])
    let model = try await world.open("docs/gone/inner/a.txt", directory: false)

    #expect(model.pathSegments.map(\.name) == ["shared", "docs", "gone", "inner", "a.txt"])
    #expect(model.pathSegments.map(\.existsNow) == [true, true, false, false, false])
}

@MainActor @Test func everySegmentThatIsThereIsNotDimmed() async throws {
    let world = try World()
    try world.live(["docs/a.txt": "x"])
    let model = try await world.open("docs/a.txt", directory: false)

    #expect(model.pathSegments.map(\.existsNow) == [true, true, true])
}

@MainActor @Test func aDeletedFileInAFolderThatExistsDimsOnlyTheFile() async throws {
    let world = try World()
    try world.live(["docs/keep.txt": "x"])
    try world.past(c2, ["docs/gone.txt": "g"])
    let model = try await world.open("docs/gone.txt", directory: false)

    #expect(model.pathSegments.map(\.existsNow) == [true, true, false])
}
