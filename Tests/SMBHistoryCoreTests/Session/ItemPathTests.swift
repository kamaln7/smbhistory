import Foundation
import Testing
@testable import SMBHistoryCore

private let c1 = fakeCapture(1)
private let c2 = fakeCapture(2)

@MainActor @Test func aNestedFilesPathIsTheShareThenEachFolderThenTheFile() {
    let model = openItem(FakeBackend(), "a/b/c.txt", directory: false)
    #expect(model.pathSegments.map(\.name) == ["shared", "a", "b", "c.txt"])
    #expect(model.pathSegments.map(\.path) == ["", "a", "a/b", "a/b/c.txt"])
    #expect(model.pathSegments.map(\.isDirectory) == [true, true, true, false])
}

@MainActor @Test func aFoldersPathEndsWithTheFolder() {
    let model = openItem(FakeBackend(), "a/b", directory: true)
    #expect(model.pathSegments.map(\.name) == ["shared", "a", "b"])
    #expect(model.pathSegments.map(\.isDirectory) == [true, true, true])
}

@MainActor @Test func theSharesPathIsJustTheShare() {
    let model = openItem(FakeBackend(), "", directory: true)
    #expect(model.pathSegments.map(\.name) == ["shared"])
    #expect(model.pathSegments.map(\.path) == [""])
}

@MainActor @Test func anAncestorNeverVisitedIsPushedAtThePickedDate() async {
    let backend = FakeBackend()
    await script(backend, folder: "docs", now: [fakeEntry("a.txt", size: 9)], captures: [
        (c2, [fakeEntry("a.txt", size: 4)]),
        (c1, [fakeEntry("a.txt", size: 3)]),
    ])
    let model = openItem(backend, "docs/a.txt", directory: false)
    await model.settled()
    model.pick(.capture(c1))
    let file = model.shown.id

    model.openAncestor(model.pathSegments[1])  // docs: never visited, so pushed
    await model.settled()
    #expect(model.stack.count == 2)
    #expect(model.shown.kind == .folder)
    #expect(model.shown.path == "docs")
    #expect(model.title == "docs")
    #expect(model.shown.picked == .capture(c1))  // the date the file was on
    #expect(model.pathSegments.map(\.name) == ["shared", "docs"])
    #expect(model.shown.id != file)
}

@MainActor @Test func theShareSegmentOpensTheShareFolder() async {
    let backend = FakeBackend()
    await backend.setEntries("", .now, .success([fakeEntry("docs", directory: true)]))
    let model = openItem(backend, "docs/a.txt", directory: false)
    model.openAncestor(model.pathSegments[0])
    await model.settled()
    #expect(model.shown.path == "")
    #expect(model.shown.kind == .folder)
    #expect(model.title == "shared")
}

@MainActor @Test func theLastSegmentAndNonAncestorsDoNothing() async {
    let model = openItem(FakeBackend(), "docs/a.txt", directory: false)
    model.openAncestor(model.pathSegments[2])  // the file itself
    model.openAncestor(PathSegment(name: "other", path: "other", isDirectory: true))
    model.openAncestor(PathSegment(name: "doc", path: "doc", isDirectory: true))  // a name prefix, not an ancestor
    #expect(model.stack.count == 1)
}
