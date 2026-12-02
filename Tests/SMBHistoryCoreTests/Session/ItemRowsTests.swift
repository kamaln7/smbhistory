import Foundation
import Testing
@testable import SMBHistoryCore

private let c1 = fakeCapture(1)
private let c2 = fakeCapture(2)
private let c3 = fakeCapture(3)
private let c4 = fakeCapture(4)

@MainActor private func moments(_ model: ItemModel) -> [Moment] { model.shown.rows.map(\.moment) }

// MARK: A file

@MainActor @Test func capturesHoldingTheSameStateAreOneRowDatedByTheNewest() async {
    let backend = FakeBackend()
    await script(backend, folder: "docs", now: [fakeEntry("a.txt", size: 9)], captures: [
        (c3, [fakeEntry("a.txt", size: 4)]),
        (c2, [fakeEntry("a.txt", size: 4)]),
        (c1, [fakeEntry("a.txt", size: 3)]),
    ])
    let model = openItem(backend, "docs/a.txt", directory: false)
    await model.settled()
    #expect(moments(model) == [.now, .capture(c3), .capture(c1)])
}

@MainActor @Test func aFileWhoseContentDidNotChangeIsOneRowWhateverElseAboutItDid() async {
    let backend = FakeBackend()
    await script(backend, folder: "docs", now: [fakeEntry("a.txt", size: 9)], captures: [
        (c4, [fakeEntry("a.txt", size: 4, fileID: 1, changed: 10)]),
        (c3, [fakeEntry("a.txt", size: 4, fileID: 1, changed: 20)]),  // only the change time moved: permissions, attributes
        (c2, [fakeEntry("a.txt", size: 4, fileID: 2, changed: 20)]),  // only the file ID did
        (c1, [fakeEntry("a.txt", size: 4, fileID: 2, changed: 20)]),
    ])
    let model = openItem(backend, "docs/a.txt", directory: false)
    await model.settled()
    #expect(moments(model) == [.now, .capture(c4)])
}

@MainActor @Test func aRewriteOfTheSameSizeIsANewRowByItsModificationDate() async {
    let backend = FakeBackend()
    await script(backend, folder: "docs", now: [fakeEntry("a.txt", size: 4, modified: 30)], captures: [
        (c2, [fakeEntry("a.txt", size: 4, modified: 20)]),
        (c1, [fakeEntry("a.txt", size: 4, modified: 20)]),
    ])
    let model = openItem(backend, "docs/a.txt", directory: false)
    await model.settled()
    #expect(moments(model) == [.now, .capture(c2)])
}

@MainActor @Test func aFileGoneForAWhileAndBackAsItWasIsOneRow() async {
    let backend = FakeBackend()
    await script(backend, folder: "docs", now: [fakeEntry("a.txt", size: 9)], captures: [
        (c4, [fakeEntry("a.txt", size: 4)]),
        (c3, [fakeEntry("b.txt")]),  // deleted
        (c2, [fakeEntry("a.txt", size: 4)]),  // and put back unchanged
        (c1, [fakeEntry("a.txt", size: 3)]),
    ])
    let model = openItem(backend, "docs/a.txt", directory: false)
    await model.settled()
    #expect(moments(model) == [.now, .capture(c4), .capture(c1)])
}

@MainActor @Test func aStateEqualToTheLiveFileIsNotListedAgainUnderNow() async {
    let backend = FakeBackend()
    await script(backend, folder: "docs", now: [fakeEntry("a.txt", size: 4)], captures: [
        (c3, [fakeEntry("a.txt", size: 4)]),
        (c2, [fakeEntry("a.txt", size: 3)]),
        (c1, [fakeEntry("a.txt", size: 4)]),
    ])
    let model = openItem(backend, "docs/a.txt", directory: false)
    await model.settled()
    #expect(moments(model) == [.now, .capture(c2), .capture(c1)])
}

@MainActor @Test func stretchesWithoutTheFileProduceNoRow() async {
    let backend = FakeBackend()
    await script(backend, folder: "docs", now: [fakeEntry("a.txt", size: 9)], captures: [
        (c4, [fakeEntry("a.txt", size: 4)]),
        (c3, [fakeEntry("b.txt")]),  // the folder exists, the file does not
        (c2, nil),  // the folder did not exist
        (c1, [fakeEntry("a.txt", size: 3)]),
    ])
    let model = openItem(backend, "docs/a.txt", directory: false)
    await model.settled()
    #expect(moments(model) == [.now, .capture(c4), .capture(c1)])
}

@MainActor @Test func aFileMissingNowHasNoNowRowAndSaysSo() async {
    let backend = FakeBackend()
    await script(backend, folder: "docs", now: [fakeEntry("b.txt")], captures: [
        (c2, [fakeEntry("a.txt", size: 4)]),
        (c1, [fakeEntry("a.txt", size: 3)]),
    ])
    let model = openItem(backend, "docs/a.txt", directory: false)
    await model.settled()
    #expect(moments(model) == [.capture(c2), .capture(c1)])
    #expect(model.title == "a.txt")
    #expect(!model.shown.existsNow)
}

@MainActor @Test func theNewestEarlierStateIsPickedFirst() async {
    let backend = FakeBackend()
    await script(backend, folder: "docs", now: [fakeEntry("a.txt", size: 9)], captures: [
        (c2, [fakeEntry("a.txt", size: 4)]),
        (c1, [fakeEntry("a.txt", size: 3)]),
    ])
    let model = openItem(backend, "docs/a.txt", directory: false)
    await model.settled()
    #expect(model.shown.picked == .capture(c2))
    #expect(model.shown.fileEntry?.size == 4)
}

@MainActor @Test func withNoEarlierStateNowIsPickedAndTheRightSideSaysNothingWasKept() async {
    let backend = FakeBackend()
    await script(backend, folder: "docs", now: [fakeEntry("a.txt", size: 4)], captures: [
        (c1, [fakeEntry("a.txt", size: 4)]),
    ])
    let model = openItem(backend, "docs/a.txt", directory: false)
    await model.settled()
    #expect(moments(model) == [.now])
    #expect(model.shown.picked == .now)
    #expect(model.pane == .empty("No earlier versions of this file were kept."))
    #expect(!model.canCopy)
}

@MainActor @Test func theButtonsAreOffAtNowAndOnAtAnEarlierState() async {
    let backend = FakeBackend()
    await script(backend, folder: "docs", now: [fakeEntry("a.txt", size: 9)], captures: [
        (c1, [fakeEntry("a.txt", size: 4)]),
    ])
    let model = openItem(backend, "docs/a.txt", directory: false)
    await model.settled()
    #expect(model.canCopy)
    model.pick(.now)
    #expect(!model.canCopy)
}

@MainActor @Test func twoRowsOnOneDayShareOneSectionAndNowBelongsToNoDay() async {
    let backend = FakeBackend()
    let morning = fakeCapture(3, hour: 9)
    let evening = fakeCapture(3, hour: 18)
    await script(backend, folder: "docs", now: [fakeEntry("a.txt", size: 9)], captures: [
        (evening, [fakeEntry("a.txt", size: 5)]),
        (morning, [fakeEntry("a.txt", size: 4)]),
        (c1, [fakeEntry("a.txt", size: 3)]),
    ])
    let model = openItem(backend, "docs/a.txt", directory: false)
    await model.settled()
    #expect(model.shown.hasNowRow)
    #expect(model.shown.days.map { $0.rows.map(\.moment) } == [[.capture(evening), .capture(morning)], [.capture(c1)]])
}

// MARK: A folder

@MainActor @Test func aFolderHasARowOnlyWhereItsDirectContentsDiffer() async {
    let backend = FakeBackend()
    await script(backend, folder: "docs", now: [fakeEntry("a"), fakeEntry("b")], captures: [
        (c4, [fakeEntry("a"), fakeEntry("b")]),  // same as Now
        (c3, [fakeEntry("a"), fakeEntry("b")]),
        (c2, [fakeEntry("a"), fakeEntry("gone")]),  // one item removed, one added since
        (c1, [fakeEntry("a", size: 2), fakeEntry("gone")]),  // a changed
    ])
    let model = openItem(backend, "docs", directory: true)
    await model.settled()
    #expect(moments(model) == [.now, .capture(c2), .capture(c1)])
    #expect(model.shown.picked == .now)  // a folder opens on Now
}

@MainActor @Test func aFileOpensOnItsNewestEarlierStateButAFolderOnNow() async {
    let backend = FakeBackend()
    await script(backend, folder: "docs", now: [fakeEntry("a.txt", size: 9)], captures: [
        (c2, [fakeEntry("a.txt", size: 4)]),
        (c1, [fakeEntry("a.txt", size: 3)]),
    ])
    let file = openItem(backend, "docs/a.txt", directory: false)
    let folder = openItem(backend, "docs", directory: true)
    await file.settled()
    await folder.settled()
    #expect(file.shown.picked == .capture(c2))
    #expect(folder.shown.picked == .now)
}

@MainActor @Test func aSubfolderCountsAsChangedByItsModificationDateOnly() async {
    let backend = FakeBackend()
    func sub(modified: TimeInterval, changed: TimeInterval, size: Int64) -> Entry {
        fakeEntry("sub", directory: true, size: size, fileID: UInt64(changed), changed: changed, modified: modified)
    }
    await script(backend, folder: "docs", now: [sub(modified: 30, changed: 400, size: 0)], captures: [
        (c3, [sub(modified: 30, changed: 300, size: 9)]),  // its size, ID and change time are not compared
        (c2, [sub(modified: 20, changed: 200, size: 9)]),  // something was added to it, removed or renamed
        (c1, [sub(modified: 20, changed: 100, size: 9)]),
    ])
    let model = openItem(backend, "docs", directory: true)
    await model.settled()
    #expect(moments(model) == [.now, .capture(c2)])
}

@MainActor @Test func atAnEarlierDateTheItemsThatDifferFromNowSayChanged() async {
    let backend = FakeBackend()
    let now = Date(timeIntervalSince1970: 0)
    await script(
        backend, folder: "docs",
        now: [fakeEntry("same.txt", size: 4), fakeEntry("edited.txt", size: 9), fakeEntry("sub", directory: true, modified: 30), fakeEntry("new.txt")],
        captures: [
            (c1, [fakeEntry("same.txt", size: 4, changed: 7), fakeEntry("edited.txt", size: 3), fakeEntry("sub", directory: true, modified: 20), fakeEntry("gone.txt")]),
        ])
    let model = openItem(backend, "docs", directory: true)
    await model.settled()
    #expect(model.shown.items.allSatisfy { $0.caption(now: now, locale: .current) == nil })  // Now says nothing
    model.pick(.capture(c1))
    let captions = Dictionary(uniqueKeysWithValues: model.shown.items.map { ($0.name, $0.caption(now: now, locale: .current)) })
    #expect(captions == ["sub": "Changed", "edited.txt": "Changed", "gone.txt": "Deleted", "same.txt": nil])
    // Whatever says "Deleted" is drawn dimmed, and nothing else is.
    #expect(model.shown.items.filter(\.isDimmed).map(\.name) == ["gone.txt"])
}

@MainActor @Test func theGridMarksItemsNoLongerInTheFolderAndListsFoldersFirst() async {
    let backend = FakeBackend()
    await script(backend, folder: "docs", now: [fakeEntry("kept.txt"), fakeEntry("new.txt")], captures: [
        (c1, [fakeEntry("kept.txt"), fakeEntry("zz-gone.txt"), fakeEntry("Archive", directory: true), fakeEntry("aa-gone", directory: true)]),
    ])
    let model = openItem(backend, "docs", directory: true)
    await model.settled()
    #expect(model.shown.picked == .now)
    model.pick(.capture(c1))
    #expect(model.shown.items.map(\.name) == ["aa-gone", "Archive", "kept.txt", "zz-gone.txt"])
    #expect(model.shown.items.map(\.noLongerHere) == [true, true, false, true])

    model.pick(.now)
    #expect(model.shown.items.map(\.name) == ["kept.txt", "new.txt"])
    #expect(model.shown.items.allSatisfy { !$0.noLongerHere })
}

@MainActor @Test func aFolderWithNoEarlierStateSaysSo() async {
    let backend = FakeBackend()
    await script(backend, folder: "docs", now: [fakeEntry("a")], captures: [(c1, [fakeEntry("a")])])
    let model = openItem(backend, "docs", directory: true)
    await model.settled()
    #expect(model.pane == .empty("No earlier versions of this folder were kept."))
}

@MainActor @Test func theShareItselfIsTitledWithItsName() async {
    let backend = FakeBackend()
    await script(backend, folder: "", now: [fakeEntry("a")], captures: [(c1, [fakeEntry("b")])])
    let model = openItem(backend, "", directory: true)
    await model.settled()
    #expect(model.title == "shared")
}

// MARK: Loading

@MainActor @Test func aDateIsListedOnlyOnceItAndEveryNewerDateAreRead() async {
    let backend = FakeBackend()
    await script(backend, folder: "docs", now: [fakeEntry("a.txt", size: 9)], captures: [
        (c3, [fakeEntry("a.txt", size: 5)]),
        (c2, [fakeEntry("a.txt", size: 4)]),
        (c1, [fakeEntry("a.txt", size: 3)]),
    ])
    await backend.hold("docs", .capture(c2))
    let model = openItem(backend, "docs/a.txt", directory: false)
    await backend.waitForRequest("docs", .capture(c1))
    for _ in 0..<200 { await Task.yield() }  // c1 is read by now, but c2 is not
    #expect(moments(model) == [.now, .capture(c3)])
    #expect(model.shown.isLoading)
    #expect(model.shown.picked == .capture(c3))

    await backend.release("docs", .capture(c2))
    await model.settled()
    #expect(moments(model) == [.now, .capture(c3), .capture(c2), .capture(c1)])
    #expect(!model.shown.isLoading)
}

@MainActor @Test func nothingIsPickedWhileNothingEarlierHasBeenRead() async {
    let backend = FakeBackend()
    await script(backend, folder: "docs", now: [fakeEntry("a.txt", size: 9)], captures: [
        (c1, [fakeEntry("a.txt", size: 3)]),
    ])
    await backend.hold("docs", .capture(c1))
    let model = openItem(backend, "docs/a.txt", directory: false)
    await backend.waitForRequest("docs", .capture(c1))
    for _ in 0..<200 { await Task.yield() }
    #expect(moments(model) == [.now])
    #expect(model.shown.picked == nil)
    #expect(model.pane == .loading)

    await backend.release("docs", .capture(c1))
    await model.settled()
    #expect(model.shown.picked == .capture(c1))
}

@MainActor @Test func aCaptureThatFailsToListIsSkippedWithoutEndingTheList() async {
    let backend = FakeBackend()
    await script(backend, folder: "docs", now: [fakeEntry("a.txt", size: 9)], captures: [
        (c3, [fakeEntry("a.txt", size: 5)]),
        (c1, [fakeEntry("a.txt", size: 3)]),
    ])
    await backend.setCaptures("docs", .success([c3, c2, c1]))
    await backend.setEntries("docs", .capture(c2), .failure(.failed("Operation timed out")))
    let model = openItem(backend, "docs/a.txt", directory: false)
    await model.settled()
    #expect(moments(model) == [.now, .capture(c3), .capture(c1)])
    #expect(model.shown.failure == nil)
    #expect(model.pane == .content)
}

@MainActor @Test func whenNoCaptureCanBeListedTheScreenFails() async {
    let backend = FakeBackend()
    await backend.setCaptures("docs", .success([c2, c1]))
    await backend.setEntries("docs", .now, .success([fakeEntry("a.txt")]))
    await backend.setEntries("docs", .capture(c2), .failure(.failed("Operation timed out")))
    await backend.setEntries("docs", .capture(c1), .failure(.failed("Operation timed out")))
    let model = openItem(backend, "docs/a.txt", directory: false)
    await model.settled()
    #expect(model.pane == .failed(message: "Couldn't read earlier versions: Operation timed out", canRetry: true))
}

@MainActor @Test func aDisconnectedShareAsksToReconnectAndRetryReadsAgain() async {
    let backend = FakeBackend()
    await backend.setCaptures("docs", .failure(.disconnected))
    await backend.setEntries("docs", .now, .failure(.disconnected))
    let model = openItem(backend, "docs/a.txt", directory: false)
    await model.settled()
    #expect(model.pane == .failed(message: "Reconnect shared to see earlier versions.", canRetry: true))

    await script(backend, folder: "docs", now: [fakeEntry("a.txt", size: 9)], captures: [(c1, [fakeEntry("a.txt", size: 3)])])
    model.retry()
    await model.settled()
    #expect(model.pane == .content)
    #expect(model.shown.picked == .capture(c1))
}

@MainActor @Test func aShareThatExposesNoCapturesHasOnlyNow() async {
    let backend = FakeBackend()
    await backend.setEntries("docs", .now, .success([fakeEntry("a.txt")]))
    let model = openItem(backend, "docs/a.txt", directory: false)
    await model.settled()
    #expect(moments(model) == [.now])
    #expect(model.pane == .empty("No earlier versions of this file were kept."))
}

@MainActor @Test func aDeletedFoldersHistoryComesFromTheNearestFolderThatStillExists() async {
    let backend = FakeBackend()
    await backend.setCaptures("docs/old", .failure(.notPresent))
    await backend.setCaptures("docs", .success([c2, c1]))
    await backend.setEntries("docs/old", .capture(c2), .success([fakeEntry("a.txt")]))
    await backend.setEntries("docs/old", .capture(c1), .success([fakeEntry("b.txt")]))
    let model = openItem(backend, "docs/old", directory: true)
    await model.settled()
    #expect(moments(model) == [.capture(c2), .capture(c1)])
    #expect(!model.shown.existsNow)
    #expect(model.shown.items.map(\.name) == ["a.txt"])
}
