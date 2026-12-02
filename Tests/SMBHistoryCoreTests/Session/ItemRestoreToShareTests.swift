import Foundation
import Testing
@testable import SMBHistoryCore

private let c1 = fakeCapture(1)
private let c2 = fakeCapture(2)

@MainActor
private func content(_ world: World, _ path: String) -> String? {
    try? String(contentsOf: world.url(path), encoding: .utf8)
}

@MainActor @Test func restorePutsAnEarlierVersionBesideTheFileThatIsThereNow() async throws {
    let world = try World()
    try world.live(["docs/b.txt": "live b"])
    try world.past(c2, ["docs/b.txt": "old b"])
    let model = try await world.open("docs/b.txt", directory: false)
    #expect(model.shown.picked == .capture(c2))

    await model.restoreToShare()

    let name = "b (Restored 2026-01-02 12.00.00).txt"
    #expect(content(world, "docs/b.txt") == "live b")  // what is there now is not replaced
    #expect(content(world, "docs/\(name)") == "old b")
    let names = try FileManager.default.contentsOfDirectory(atPath: world.url("docs").path).sorted()
    #expect(names == [name, "b.txt"])  // no staging file left behind
    #expect(model.copy == .restored(urls: [world.url("docs/\(name)")]))
    #expect(world.savedNames.isEmpty)
}

@MainActor @Test func restoringAFileThatIsGonePutsItBackUnderItsOwnNameAndNowShowsIt() async throws {
    let world = try World()
    try world.live(["docs/b.txt": "live b"])
    try world.past(c2, ["docs/a.txt": "old a", "docs/b.txt": "live b"])
    let model = try await world.open("docs", directory: true)
    model.pick(.capture(c2))
    model.click("a.txt", .replace)

    await model.restoreToShare()

    #expect(content(world, "docs/a.txt") == "old a")
    #expect(model.shown.picked == .capture(c2))  // the window stays on its date
    model.pick(.now)
    #expect(model.shown.items.map(\.name) == ["a.txt", "b.txt"])
}

@MainActor @Test func restoreFolderPutsADeletedFolderBackWhereItWasWithItsTree() async throws {
    let world = try World()
    try world.live(["keep.txt": "x"])
    try world.past(c2, ["outer/proj/a.txt": "new a"])
    try world.past(c1, ["outer/proj/a.txt": "old a", "outer/proj/inner/c.txt": "old c"])
    let model = try await world.open("outer/proj", directory: true)
    model.pick(.capture(c1))
    #expect(model.shown.isDeletedNow)

    await model.restoreFolderToShare()

    #expect(content(world, "outer/proj/a.txt") == "old a")  // the picked date, and its parent is made again
    #expect(content(world, "outer/proj/inner/c.txt") == "old c")
    #expect(model.copy == .restored(urls: [world.url("outer/proj")]))
    #expect(!model.shown.isDeletedNow)
    await model.settled()
    #expect(model.pathSegments.filter { !$0.existsNow }.isEmpty)
}

@MainActor @Test func nothingIsRestoredFromNow() async throws {
    let world = try World()
    try world.live(["docs/b.txt": "live b"])
    try world.past(c2, ["docs/b.txt": "old b"])
    let model = try await world.open("docs", directory: true)
    model.click("b.txt", .replace)
    #expect(model.shown.picked == .now)

    await model.restoreToShare()

    #expect(model.copy == .idle)
    #expect(world.shareIsUntouched)
}
