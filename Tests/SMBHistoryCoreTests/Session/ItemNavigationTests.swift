import Foundation
import Testing
@testable import SMBHistoryCore

private let c1 = fakeCapture(1)
private let c2 = fakeCapture(2)
private let c3 = fakeCapture(3)

/// A folder "docs" that held a.txt (changed at every capture) and a subfolder "sub".
private func docsBackend() async -> FakeBackend {
    let backend = FakeBackend()
    func docs(_ size: Int64) -> [Entry] { [fakeEntry("a.txt", size: size), fakeEntry("sub", directory: true, fileID: 7)] }
    await script(backend, folder: "docs", now: docs(9), captures: [(c3, docs(5)), (c2, docs(4)), (c1, docs(3))])
    return backend
}

@MainActor @Test func openingAFileAndClickingItsFolderReturnsToTheSameScreenAndSelection() async {
    let backend = await docsBackend()
    let model = openItem(backend, "docs", directory: true)
    await model.settled()
    model.pick(.capture(c1))
    model.click("a.txt", .replace)
    let folder = model.shown.id

    model.open("a.txt")
    await model.settled()
    #expect(model.stack.count == 2)
    #expect(model.shown.kind == .file)
    #expect(model.title == "a.txt")
    #expect(model.shown.picked == .capture(c1))  // the date the folder was on
    #expect(model.shown.fileEntry?.size == 3)

    model.pick(.capture(c3))
    model.openAncestor(model.pathSegments[1])  // docs
    #expect(model.stack.count == 1)  // popped, not pushed
    #expect(model.shown.id == folder)
    #expect(model.shown.picked == .capture(c1))
    #expect(model.shown.selection == ["a.txt"])
}

@MainActor @Test func goingIntoASubfolderAndClickingTheFirstFolderReturnsToItAsLeft() async {
    let backend = await docsBackend()
    await script(backend, folder: "docs/sub", now: [fakeEntry("x")], captures: [(c1, [fakeEntry("x", size: 2)])])
    let model = openItem(backend, "docs", directory: true)
    await model.settled()
    model.pick(.capture(c2))
    model.click("a.txt", .replace)
    let folder = model.shown.id
    model.open("sub")
    await model.settled()
    #expect(model.stack.count == 2)

    model.openAncestor(model.pathSegments[1])
    #expect(model.stack.count == 1)
    #expect(model.shown.id == folder)
    #expect(model.shown.picked == .capture(c2))
    #expect(model.shown.selection == ["a.txt"])
}

@MainActor @Test func clickingAnAncestorThatWasNeverVisitedPushesIt() async {
    let backend = await docsBackend()
    await backend.setEntries("", .now, .success([fakeEntry("docs", directory: true)]))
    let model = openItem(backend, "docs/a.txt", directory: false)
    await model.settled()

    model.openAncestor(model.pathSegments[1])
    await model.settled()
    #expect(model.stack.count == 2)
    #expect(model.shown.path == "docs")

    model.openAncestor(model.pathSegments[0])  // the share: not on the stack either
    await model.settled()
    #expect(model.stack.count == 3)
    #expect(model.shown.path == "")

    model.openAncestor(PathSegment(name: "docs", path: "docs", isDirectory: true))  // from the share: not an ancestor
    #expect(model.stack.count == 3)
}

@MainActor @Test func goingIntoASubfolderKeepsTheDateWhenTheSubfolderHasIt() async {
    let backend = await docsBackend()
    await script(backend, folder: "docs/sub", now: [fakeEntry("x")], captures: [
        (c3, [fakeEntry("x")]),
        (c2, [fakeEntry("x", size: 2)]),  // the run holding c2 is dated c2
        (c1, [fakeEntry("x", size: 2)]),
    ])
    let model = openItem(backend, "docs", directory: true)
    await model.settled()
    model.pick(.capture(c1))
    model.open("sub")
    await model.settled()
    #expect(model.shown.kind == .folder)
    #expect(model.shown.path == "docs/sub")
    #expect(model.shown.picked == .capture(c2))  // c1's state, listed under the newest capture that holds it
}

@MainActor @Test func aSubfolderThatLacksTheDateOpensOnNow() async {
    let backend = await docsBackend()
    await script(backend, folder: "docs/sub", now: [fakeEntry("x")], captures: [
        (c2, [fakeEntry("x", size: 2)]),
        (c1, nil),  // the subfolder did not exist yet
    ])
    let model = openItem(backend, "docs", directory: true)
    await model.settled()
    model.pick(.capture(c1))
    model.open("sub")
    await model.settled()
    #expect(model.shown.picked == .now)  // a folder that exists opens on Now when it lacks the carried date
}

@MainActor @Test func aDeletedSubfolderThatLacksTheDatePicksItsNewestEarlierState() async {
    let backend = await docsBackend()
    await script(backend, folder: "docs/sub", now: nil, captures: [
        (c2, [fakeEntry("x", size: 2)]),
        (c1, nil),
    ])
    let model = openItem(backend, "docs", directory: true)
    await model.settled()
    model.pick(.capture(c1))
    model.open("sub")
    await model.settled()
    #expect(model.shown.isDeletedNow)
    #expect(model.shown.picked == .capture(c2))
}

@MainActor @Test func selectionFollowsTheFinderRules() async {
    let backend = FakeBackend()
    let names = ["a", "b", "c", "d", "e"]
    await script(backend, folder: "docs", now: names.map { fakeEntry($0) }, captures: [(c1, names.map { fakeEntry($0, size: 2) })])
    let model = openItem(backend, "docs", directory: true)
    await model.settled()

    model.click("b", .replace)
    #expect(model.shown.selection == ["b"])
    model.click("d", .toggle)
    #expect(model.shown.selection == ["b", "d"])
    model.click("b", .toggle)
    #expect(model.shown.selection == ["d"])
    model.click("a", .extend)  // from the last clicked item b, keeping d
    #expect(model.shown.selection == ["a", "b", "d"])
    model.click("a", .replace)
    #expect(model.shown.selection == ["a"])
    model.clearSelection()
    #expect(model.shown.selection.isEmpty)

    model.move(by: 1, extending: false)  // nothing selected: the first item
    #expect(model.shown.selection == ["a"])
    model.move(by: 2, extending: false)
    #expect(model.shown.selection == ["c"])
    model.move(by: 1, extending: true)
    #expect(model.shown.selection == ["c", "d"])
    model.move(by: 99, extending: false)  // stops at the last item
    #expect(model.shown.selection == ["e"])
}

@MainActor @Test func pickingAnotherDateDropsSelectedItemsThatWereNotThere() async {
    let backend = FakeBackend()
    await script(backend, folder: "docs", now: [fakeEntry("a"), fakeEntry("new")], captures: [(c1, [fakeEntry("a")])])
    let model = openItem(backend, "docs", directory: true)
    await model.settled()
    model.pick(.now)
    model.click("a", .replace)
    model.click("new", .toggle)
    model.pick(.capture(c1))
    #expect(model.shown.selection == ["a"])
}

@MainActor @Test func theButtonsNeedASelectionInAFolder() async {
    let backend = FakeBackend()
    await script(backend, folder: "docs", now: [fakeEntry("a")], captures: [(c1, [fakeEntry("a", size: 2)])])
    let model = openItem(backend, "docs", directory: true)
    await model.settled()
    model.pick(.capture(c1))
    #expect(!model.canCopy)
    model.click("a", .replace)
    #expect(model.canCopy)
    model.pick(.now)
    #expect(!model.canCopy)
}
