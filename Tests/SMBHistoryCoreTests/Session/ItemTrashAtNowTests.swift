import Foundation
import Testing
@testable import SMBHistoryCore

private let c1 = fakeCapture(1)
private let c2 = fakeCapture(2)

/// Folder "docs" with a changing file, so the folder has earlier dates, and what the trash holds for it.
private func docs(trash: Result<[Entry], HistoryError>, now: [Entry] = [fakeEntry("a.txt", size: 9)]) async -> FakeBackend {
    let backend = FakeBackend()
    await script(backend, folder: "docs", now: now, captures: [(c2, [fakeEntry("a.txt", size: 4)]), (c1, [fakeEntry("a.txt", size: 3)])])
    await backend.setDeleted("docs", .now, trash)
    return backend
}

@MainActor private func openDocs(_ backend: FakeBackend, at moment: Moment = .now) async -> ItemModel {
    let model = openItem(backend, "docs", directory: true)
    await model.settled()
    model.pick(moment)
    return model
}

private let en = Locale(identifier: "en_US")

@MainActor @Test func nowShowsTheLiveItemsThenWhatTheTrashHolds() async {
    let model = await openDocs(await docs(
        trash: .success([fakeDeleted("b.txt"), fakeDeleted("0.txt")]), now: [fakeEntry("a.txt", size: 9), fakeEntry("z.txt")]))
    #expect(model.shown.items.map(\.name) == ["a.txt", "z.txt", "0.txt", "b.txt"])  // trash after all live, by name
    #expect(model.shown.items.map(\.isDeleted) == [false, false, true, true])
    #expect(model.shown.items.map(\.isDimmed) == [false, false, true, true])
}

@MainActor @Test func nothingExtraAppearsWhenTheTrashIsEmptyOrCannotBeRead() async {
    for trash in [Result<[Entry], HistoryError>.success([]), .failure(.denied)] {
        let model = await openDocs(await docs(trash: trash))
        #expect(model.shown.items.map(\.name) == ["a.txt"])
        #expect(!model.shown.hasTrashItems)
        #expect(model.shown.failure == nil)
        #expect(model.pane == .content)
    }
}

@MainActor @Test func trashItemsAreNotShownAtAnEarlierDate() async {
    let model = await openDocs(await docs(trash: .success([fakeDeleted("gone.txt")])), at: .capture(c1))
    #expect(model.shown.items.map(\.name) == ["a.txt"])
    #expect(model.shown.items.allSatisfy { !$0.isDeleted })
}

@MainActor @Test func aFolderOpensOnNowWithItsLiveAndDeletedItems() async {
    let model = openItem(await docs(trash: .success([fakeDeleted("gone.txt")])), "docs", directory: true)
    await model.settled()
    #expect(model.shown.picked == .now)
    #expect(model.shown.items.map(\.name) == ["a.txt", "gone.txt"])
}

@MainActor @Test func aTrashFolderThatIsOnlyTheContainerOfDeeperDeletionsIsLeftOut() async {
    let model = await openDocs(await docs(
        trash: .success([fakeDeleted("sub", directory: true), fakeDeleted("old", directory: true), fakeDeleted("gone.txt")]),
        now: [fakeEntry("a.txt", size: 9), fakeEntry("sub", directory: true, fileID: 5)]))
    #expect(model.shown.items.filter(\.isDeleted).map(\.name) == ["gone.txt", "old"])  // "sub" is live
}

@MainActor @Test func severalDeletedCopiesOfOneNameAreSeparateItemsNewestFirst() async {
    let older = fakeDeleted("a.txt", stored: "Copy #1 of a.txt", at: Date(timeIntervalSince1970: 1_000))
    let newer = fakeDeleted("a.txt", at: Date(timeIntervalSince1970: 5_000))
    let model = await openDocs(await docs(trash: .success([older, newer])))
    let deleted = model.shown.items.filter(\.isDeleted)
    #expect(deleted.map(\.entry) == [newer, older])
    #expect(Set(model.shown.items.map(\.id)).count == 3)  // the live a.txt and two copies

    model.click(deleted[1].id, .replace)  // selecting one copy selects only that copy
    #expect(model.shown.selectedItems.map(\.entry) == [older])
}

@MainActor @Test func aDeletedItemsCaptionDateIsFriendlyAndAFolderHasNone() async {
    let now = utcCalendar.date(from: DateComponents(year: 2026, month: 12, day: 4, hour: 12))!
    let yesterday = utcCalendar.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 17, minute: 45))!
    let model = await openDocs(await docs(trash: .success([fakeDeleted("b.txt", at: yesterday), fakeDeleted("dir", directory: true)])))
    let texts = model.shown.items.filter(\.isDeleted)
        .map { model.deletionText(of: $0, now: now, locale: en)?.replacingOccurrences(of: "\u{202F}", with: " ") }
    #expect(texts == ["Yesterday, 5:45 PM", nil])  // trash items by name, no folders first
}

@MainActor @Test func aFolderThatIsGoneShowsNoTrashItems() async {
    let backend = FakeBackend()
    await script(backend, folder: "docs/old", now: nil, captures: [(c1, [fakeEntry("a.txt")])])
    await backend.setDeleted("docs/old", .now, .success([fakeDeleted("x.txt")]))
    let model = openItem(backend, "docs/old", directory: true)
    await model.settled()
    #expect(model.shown.isDeletedNow)
    #expect(!model.shown.hasTrashItems)
    #expect(model.shown.items.map(\.name) == ["a.txt"])
}

@MainActor @Test func theNoEarlierVersionsLineIsOnlyForNoDatesAndNoTrashItems() async {
    func backend(trash: [Entry]) async -> FakeBackend {
        let backend = FakeBackend()
        await script(backend, folder: "docs", now: [fakeEntry("a.txt")], captures: [(c1, [fakeEntry("a.txt")])])
        await backend.setDeleted("docs", .now, .success(trash))
        return backend
    }
    let bare = openItem(await backend(trash: []), "docs", directory: true)
    await bare.settled()
    #expect(bare.pane == .empty("No earlier versions of this folder were kept."))

    let withTrash = openItem(await backend(trash: [fakeDeleted("gone.txt")]), "docs", directory: true)
    await withTrash.settled()
    #expect(withTrash.pane == .content)
    #expect(withTrash.shown.picked == .now)
    #expect(withTrash.shown.items.map(\.name) == ["a.txt", "gone.txt"])
}

@MainActor @Test func theFileScreenIsUnchanged() async {
    let model = openItem(await docs(trash: .success([fakeDeleted("a.txt")])), "docs/a.txt", directory: false)
    await model.settled()
    #expect(model.shown.items.isEmpty)
    #expect(!model.shown.hasTrashItems)
    #expect(model.shown.fileEntry?.size == 4)
}

@MainActor @Test func copyAtNowNeedsADeletedItemSelectedAndActsOnTheDeletedOnes() async {
    let gone = fakeDeleted("gone.txt")
    let model = await openDocs(await docs(trash: .success([gone])))
    #expect(!model.canCopy)  // nothing selected
    model.click("a.txt", .replace)
    #expect(!model.canCopy)  // only a live item
    #expect(model.entriesToCopy.isEmpty)

    model.click(model.shown.items[1].id, .toggle)  // the deleted item joins the selection
    #expect(model.canCopy)
    #expect(model.entriesToCopy == [gone])  // the live item is ignored

    model.pick(.capture(c1))  // at a date the live item counts again
    model.click("a.txt", .replace)
    #expect(model.canCopy)
}

@MainActor @Test func openingADeletedItemNeverNavigatesButALiveOneDoes() async {
    let backend = await docs(trash: .success([fakeDeleted("gone.txt"), fakeDeleted("dir", directory: true)]))
    let model = await openDocs(backend)
    for item in model.shown.items.filter(\.isDeleted) { model.open(item.id) }
    #expect(model.stack.count == 1)

    model.open("a.txt")
    #expect(model.stack.count == 2)
}

@MainActor @Test func aSubfolderHasItsOwnTrashItemsAtNow() async {
    let backend = await docs(trash: .success([fakeDeleted("gone.txt")]), now: [fakeEntry("sub", directory: true, fileID: 5)])
    await script(backend, folder: "docs/sub", now: [fakeEntry("x")], captures: [(c1, [fakeEntry("x", size: 2)])])
    await backend.setDeleted("docs/sub", .now, .success([fakeDeleted("inner.txt")]))
    let model = await openDocs(backend)
    model.open("sub")
    await model.settled()
    model.pick(.now)
    #expect(model.shown.path == "docs/sub")
    #expect(model.shown.items.map(\.name) == ["x", "inner.txt"])
}

// MARK: Saving a deleted item

private let deletedAt = Date(timeIntervalSince1970: 1_767_355_200)  // 2026-01-02 12:00:00 UTC

@MainActor private func trashWorld(live: [String: String]) throws -> World {
    let world = try World()
    try world.live(live.merging(["docs/keep.txt": "k"]) { a, _ in a })
    try world.past(c1, ["docs/keep.txt": "older k"])
    try world.trashed(["a.txt": "deleted"], in: "docs", at: deletedAt)
    return world
}

@MainActor @Test func aDeletedItemIsSavedUnderItsOriginalNameWhenFreeAndStaysListedAsDeleted() async throws {
    let world = try trashWorld(live: [:])
    let model = try await world.open("docs", directory: true)
    model.pick(.now)
    model.click(model.shown.items.first { $0.isDeleted }!.id, .replace)
    #expect(model.canCopy)  // at Now, a deleted item can be brought back

    await model.restoreAsCopy()

    #expect(world.saved("a.txt") == "deleted")
    #expect(try String(contentsOf: world.url(".recycle/docs/a.txt"), encoding: .utf8) == "deleted")  // the trash copy is untouched
    guard case .saved(let urls, let folder) = model.copy else {
        Issue.record("not saved: \(model.copy)")
        return
    }
    #expect(urls.map(\.lastPathComponent) == ["a.txt"])
    #expect(folder == "Downloads")
    // The share did not change: the item is still listed as deleted, and nothing was written there.
    #expect(model.shown.items.filter(\.isDeleted).map(\.name) == ["a.txt"])
    #expect(world.shareIsUntouched)
}

@MainActor @Test func aDeletedItemWhoseNameIsTakenIsNamedByItsDeletionTime() async throws {
    let world = try trashWorld(live: ["docs/a.txt": "new"])
    try "mine".write(to: world.saveFolder.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
    let model = try await world.open("docs", directory: true)
    model.pick(.now)
    model.click(model.shown.items.first { $0.isDeleted }!.id, .replace)

    await model.restoreAsCopy()

    let name = "a (Restored 2026-01-02 12.00.00).txt"
    #expect(world.saved("a.txt") == "mine")
    #expect(world.saved(name) == "deleted")
    #expect(try String(contentsOf: world.url(".recycle/docs/a.txt"), encoding: .utf8) == "deleted")
    guard case .saved(let urls, _) = model.copy else {
        Issue.record("not saved: \(model.copy)")
        return
    }
    #expect(urls.map(\.lastPathComponent) == [name])
    #expect(world.shareIsUntouched)
}

@MainActor @Test func aDeletedItemCopiesToTheClipboardUnderItsOriginalName() async throws {
    let world = try trashWorld(live: [:])
    let model = try await world.open("docs", directory: true)
    model.pick(.now)
    model.click(model.shown.items.first { $0.isDeleted }!.id, .replace)

    let urls = await model.copyToClipboard()

    #expect(urls.map(\.lastPathComponent) == ["a.txt"])
    #expect(try String(contentsOf: urls[0], encoding: .utf8) == "deleted")
    #expect(world.shareIsUntouched)
}
