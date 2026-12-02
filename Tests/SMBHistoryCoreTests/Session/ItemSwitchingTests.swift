import Foundation
import Testing
@testable import SMBHistoryCore

private let c1 = fakeCapture(1)
private let c2 = fakeCapture(2)

/// "docs" with a file and a subfolder "sub" that has its own history.
private func backendWithSub() async -> FakeBackend {
    let backend = FakeBackend()
    func docs(_ size: Int64) -> [Entry] { [fakeEntry("a.txt", size: size), fakeEntry("sub", directory: true, fileID: 7)] }
    await script(backend, folder: "docs", now: docs(9), captures: [(c2, docs(4)), (c1, docs(3))])
    await script(backend, folder: "docs/sub", now: [fakeEntry("x")], captures: [(c1, [fakeEntry("x", size: 2)])])
    return backend
}

@MainActor @Test func theWindowKeepsTheOldScreenUntilTheOpenedOneHasContentAndIgnoresActionsMeanwhile() async {
    let backend = await backendWithSub()
    let model = openItem(backend, "docs", directory: true)
    await model.settled()
    model.pick(.capture(c1))
    model.click("a.txt", .replace)
    await backend.hold("docs/sub", .now)

    model.open("sub")
    await backend.waitForRequest("docs/sub", .now)
    #expect(model.isSwitching)
    #expect(model.stack.count == 2)
    #expect(model.shown.path == "docs")  // still the folder, not an empty window with a spinner
    #expect(model.title == "docs")
    #expect(model.pathSegments.map(\.name) == ["shared", "docs"])

    model.pick(.now)  // all of these are for a screen that is about to go
    model.click("a.txt", .toggle)
    model.clearSelection()
    model.open("sub")
    model.openAncestor(model.pathSegments[0])
    #expect(!model.canCopy)
    #expect(model.stack.count == 2)
    #expect(model.shown.picked == .capture(c1))
    #expect(model.shown.selection == ["a.txt"])

    await backend.release("docs/sub", .now)
    await model.settled()
    #expect(!model.isSwitching)
    #expect(model.shown.path == "docs/sub")
    #expect(model.shown.picked == .capture(c1))
}

@MainActor @Test func aSlowLoadSwitchesAfterTheGracePeriodAndShowsLoading() async throws {
    let backend = await backendWithSub()
    let model = openItem(backend, "docs", directory: true, switchDelay: .milliseconds(50))
    await model.settled()
    await backend.hold("docs/sub", .now)

    model.open("sub")
    #expect(model.isSwitching)
    try await Task.sleep(for: .milliseconds(400))

    #expect(!model.isSwitching)
    #expect(model.shown.path == "docs/sub")
    #expect(model.shown.isLoading)
    #expect(model.pane == .loading)

    await backend.release("docs/sub", .now)
    await model.settled()
    #expect(model.pane == .content)
}

@MainActor @Test func aFailureSwitchesAtOnce() async {
    let backend = await backendWithSub()
    await backend.setEntries("docs/sub", .now, .failure(.disconnected))
    let model = openItem(backend, "docs", directory: true)  // a 30 s grace: only the failure can switch it
    await model.settled()

    model.open("sub")
    await model.settled()

    #expect(!model.isSwitching)
    #expect(model.shown.path == "docs/sub")
    #expect(model.pane == .failed(message: "Reconnect shared to see earlier versions.", canRetry: true))
}

@MainActor @Test func aScreenReadToTheEndWithNothingEarlierSwitchesToo() async {
    let backend = await backendWithSub()
    await script(backend, folder: "docs/sub", now: [fakeEntry("x")], captures: [(c1, [fakeEntry("x")])])
    let model = openItem(backend, "docs", directory: true)
    await model.settled()

    model.open("sub")
    await model.settled()

    #expect(model.shown.path == "docs/sub")
    #expect(model.pane == .empty("No earlier versions of this folder were kept."))
}

@MainActor @Test func goingBackUpIsImmediateAndCancelsTheScreensRemoved() async {
    let backend = await backendWithSub()
    let model = openItem(backend, "docs", directory: true)
    await model.settled()
    let folder = model.shown.id
    model.open("sub")
    await model.settled()
    #expect(model.shown.path == "docs/sub")

    model.openAncestor(model.pathSegments[1])  // no waiting: nothing is read for a screen already there

    #expect(model.shown.id == folder)
    #expect(model.stack.count == 1)
    #expect(!model.isSwitching)
}

@MainActor @Test func goingUpToAnUnvisitedFolderWhileItLoadsChangesNothingElse() async {
    let backend = await backendWithSub()
    let model = openItem(backend, "docs/sub/x", directory: false)
    await model.settled()
    await backend.hold("docs", .now)
    await backend.setEntries("docs", .now, .success([fakeEntry("sub", directory: true, fileID: 7)]))
    model.openAncestor(model.pathSegments[2])  // docs/sub: pushed from the file
    await model.settled()
    let sub = model.shown.id
    model.openAncestor(model.pathSegments[1])  // docs: not on the stack, held while it loads
    await backend.waitForRequest("docs", .now)
    #expect(model.isSwitching)

    model.openAncestor(model.pathSegments[0])  // the share is not below either; nothing happens while switching
    #expect(model.stack.count == 3)
    #expect(model.shown.id == sub)

    await backend.release("docs", .now)
    await model.settled()
}
