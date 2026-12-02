import Foundation
import Testing
@testable import SMBHistoryCore

private let c1 = fakeCapture(1)
private let c2 = fakeCapture(2)
private let c3 = fakeCapture(3)
private let c4 = fakeCapture(4)

/// "docs" with a.txt: 9 bytes now and at c4, 4 at c3 and c2, 3 at c1 (distinct roots tell which date an entry came from).
private func docs(extra: [(Capture, [Entry]?)] = []) async -> FakeBackend {
    let backend = FakeBackend()
    func a(_ size: Int64, _ capture: Capture?) -> Entry {
        fakeEntry("a.txt", size: size, root: capture.map { "/\($0.token)" } ?? "/x")
    }
    await script(backend, folder: "docs", now: [a(9, nil)], captures: [
        (c4, [a(9, c4)]), (c3, [a(4, c3)]), (c2, [a(4, c2)]), (c1, [a(3, c1)]),
    ] + extra)
    return backend
}

@MainActor private func openDocs(_ backend: FakeBackend) async -> ItemModel {
    let model = openItem(backend, "docs", directory: true)
    await model.settled()
    return model
}

private func sizes(_ versions: [FileVersion]) -> [Int64] { versions.map(\.entry.size) }

// MARK: Deriving versions

@MainActor @Test func consecutiveDatesWithTheSameStateAreOneVersionDatedByTheNewestNewestFirst() async {
    let model = await openDocs(await docs())
    let versions = model.shown.versions(of: "a.txt")

    #expect(versions.map(\.moment) == [.now, .capture(c3), .capture(c1)])  // c4 is Now's, c2 is c3's
    #expect(sizes(versions) == [9, 4, 3])
    #expect(versions.map(\.isCurrent) == [true, false, false])
    #expect(versions[1].entry.url.path == "/\(c3.token)/a.txt")  // the entry is the newest date's own
}

@MainActor @Test func aFileThatDoesNotChangeHasNoVersionsToOffer() async {
    let backend = FakeBackend()
    await script(backend, folder: "docs", now: [fakeEntry("a.txt"), fakeEntry("b.txt", size: 2)], captures: [
        (c2, [fakeEntry("a.txt"), fakeEntry("b.txt", size: 1)]), (c1, [fakeEntry("a.txt")]),
    ])
    let model = await openDocs(backend)
    #expect(model.shown.versions(of: "a.txt").isEmpty)
    #expect(model.shown.versions(of: "b.txt").map(\.moment) == [.now, .capture(c2)])
    #expect(model.shown.versions(of: "nothing.txt").isEmpty)
}

@MainActor @Test func aFileThatComesBackUnchangedAfterBeingGoneIsStillOneVersion() async {
    let backend = FakeBackend()
    await script(backend, folder: "docs", now: [fakeEntry("a.txt", size: 9)], captures: [
        (c4, [fakeEntry("a.txt", size: 4)]),
        (c3, [fakeEntry("b.txt")]),  // the folder was there, the file was not
        (c2, nil),  // the folder was not
        (c1, [fakeEntry("a.txt", size: 4)]),
    ])
    let model = await openDocs(backend)
    #expect(model.shown.versions(of: "a.txt").map(\.moment) == [.now, .capture(c4)])
}

@MainActor @Test func aFileDeletedSinceHasItsDatedVersionsAndNoneIsCurrent() async {
    let backend = FakeBackend()
    await script(backend, folder: "docs", now: [fakeEntry("b.txt")], captures: [
        (c3, [fakeEntry("a.txt", size: 5), fakeEntry("b.txt")]),
        (c2, [fakeEntry("a.txt", size: 4), fakeEntry("b.txt")]),
        (c1, [fakeEntry("a.txt", size: 4), fakeEntry("b.txt")]),
    ])
    let model = await openDocs(backend)
    let versions = model.shown.versions(of: "a.txt")
    #expect(versions.map(\.moment) == [.capture(c3), .capture(c2)])
    #expect(versions.map(\.isCurrent) == [false, false])
    #expect(versions.allSatisfy { !$0.isShown })  // Now is picked, and it holds neither

    model.pick(.capture(c2))  // c1 holds the same state, so c2 is its row
    #expect(model.shown.versions(of: "a.txt").map(\.isShown) == [false, true])
}

@MainActor @Test func aDeletedFileInTheTrashOffersVersionsOnItsNewestCopyOnlyAndNotWhenTheNameIsLiveAgain() async {
    let backend = FakeBackend()
    await script(backend, folder: "docs", now: [fakeEntry("b.txt")], captures: [
        (c2, [fakeEntry("a.txt", size: 5), fakeEntry("b.txt")]), (c1, [fakeEntry("a.txt", size: 4), fakeEntry("b.txt")]),
    ])
    await backend.setDeleted("docs", .now, .success([
        fakeDeleted("a.txt", stored: "a.txt", at: Date(timeIntervalSince1970: 2_000)),
        fakeDeleted("a.txt", stored: "Copy #1 of a.txt", at: Date(timeIntervalSince1970: 1_000)),
    ]))
    let model = await openDocs(backend)
    let trashed = model.shown.items.filter { $0.name == "a.txt" }
    #expect(trashed.count == 2 && trashed.allSatisfy(\.isDeleted))
    #expect(model.shown.versionRows(of: trashed[0]).map(\.version.moment) == [.capture(c2), .capture(c1)])
    #expect(model.shown.versionRows(of: trashed[1]).isEmpty)
}

@MainActor @Test func theVersionTheShownDateHoldsIsMarkedEvenWhenTheDateIsNotTheNewestOfItsStretch() async {
    // b changes between c3 and c2, so c2 is its own date in the list while a is unchanged from c3 to c2.
    let backend = FakeBackend()
    await script(backend, folder: "docs", now: [fakeEntry("a.txt", size: 9), fakeEntry("b.txt", size: 1)], captures: [
        (c3, [fakeEntry("a.txt", size: 4), fakeEntry("b.txt", size: 1)]),
        (c2, [fakeEntry("a.txt", size: 4), fakeEntry("b.txt", size: 2)]),
        (c1, [fakeEntry("a.txt", size: 3), fakeEntry("b.txt", size: 2)]),
    ])
    let model = await openDocs(backend)
    func shown() -> [Moment] { model.shown.versions(of: "a.txt").filter(\.isShown).map(\.moment) }

    #expect(shown() == [.now])
    model.pick(.capture(c2))
    #expect(model.shown.rows.map(\.moment).contains(.capture(c2)))
    #expect(shown() == [.capture(c3)])  // a's version dated c3 is what c2 shows
    model.pick(.capture(c1))
    #expect(shown() == [.capture(c1)])
    #expect(model.shown.versions(of: "a.txt").count == 3)  // newer versions stay listed
}

@MainActor @Test func versionsGrowDownwardAsDatesAreReadAndAFolderOrAnUnchangedFileHasNone() async {
    let backend = await docs()
    await backend.hold("docs", .capture(c2))
    let model = openItem(backend, "docs", directory: true)
    await backend.waitForRequest("docs", .capture(c1))
    for _ in 0..<200 { await Task.yield() }  // c1 is read by now, but c2 is not
    #expect(model.shown.versions(of: "a.txt").map(\.moment) == [.now, .capture(c3)])

    await backend.release("docs", .capture(c2))
    await model.settled()
    #expect(model.shown.versions(of: "a.txt").map(\.moment) == [.now, .capture(c3), .capture(c1)])
}

@MainActor @Test func aFolderRowNeverHasVersionRows() async {
    let backend = FakeBackend()
    await script(backend, folder: "docs", now: [fakeEntry("sub", directory: true, fileID: 5)], captures: [
        (c2, [fakeEntry("sub", directory: true, fileID: 6)]), (c1, [fakeEntry("sub", directory: true, fileID: 7)]),
    ])
    let model = await openDocs(backend)
    #expect(model.shown.versions(of: "sub").isEmpty)
    #expect(model.shown.versionRows(of: model.shown.items[0]).isEmpty)
}

// MARK: Rows, expansion and selection

@MainActor @Test func versionRowsAreSelectableOnlyWhileTheirFileIsExpandedAndCollapsingDropsThem() async {
    let model = await openDocs(await docs())
    let rows = model.shown.versionRows(of: model.shown.items[0])
    #expect(rows.count == 3)
    #expect(Set(rows.map(\.id)).count == 3 && !rows.map(\.id).contains("a.txt"))

    model.select(["a.txt", rows[1].id])  // collapsed: the version row is not there
    #expect(model.shown.selection == ["a.txt"])

    model.setExpanded("a.txt", true)
    model.select(["a.txt", rows[1].id, rows[2].id])
    #expect(model.shown.selection == ["a.txt", rows[1].id, rows[2].id])
    #expect(model.shown.selectedVersions.map(\.id) == [rows[1].id, rows[2].id])

    model.pick(.capture(c3))  // expansion and selection stay while the date changes
    #expect(model.shown.expanded == ["a.txt"])
    #expect(model.shown.selectedVersions.count == 2)

    model.setExpanded("a.txt", false)
    #expect(model.shown.selection == ["a.txt"])
    #expect(model.shown.selectedVersions.isEmpty)

    model.setExpanded("a.txt", true)
    model.select([rows[0].id])
    model.clearVersionSelection()
    #expect(model.shown.selection.isEmpty)
}

@MainActor @Test func versionRowsReadAsTheFileNameAndTheDate() async {
    let model = await openDocs(await docs())
    let rows = model.shown.versionRows(of: model.shown.items[0])
    let now = c3.date.addingTimeInterval(3_600)  // the day of c3, an hour later
    let text = rows.map { $0.label(now: now, calendar: utcCalendar, locale: Locale(identifier: "en_US")).replacingOccurrences(of: "\u{202F}", with: " ") }
    #expect(text == ["a.txt, Now", "a.txt, Today, 12:00 PM", "a.txt, Thursday, Jan 1, 12:00 PM"])
    #expect(rows[0].title(now: now, calendar: utcCalendar, locale: Locale(identifier: "en_US")) == "Now")
}

@MainActor @Test func openingAVersionOpensTheFileOnThatDate() async {
    let model = await openDocs(await docs())
    model.setExpanded("a.txt", true)
    let version = model.shown.versionRows(of: model.shown.items[0])[2]  // c1
    model.openVersion(version.id)
    await model.settled()

    #expect(model.shown.kind == .file)
    #expect(model.shown.path == "docs/a.txt")
    #expect(model.shown.picked == .capture(c1))

    let again = await openDocs(await docs())
    again.setExpanded("a.txt", true)
    again.openVersion(again.shown.versionRows(of: again.shown.items[0])[0].id)  // Now
    await again.settled()
    #expect(again.shown.picked == .now)
}

// MARK: Copying versions

@MainActor private func world() throws -> World {
    let world = try World()
    try world.live(["docs/a.txt": "live a"])
    try world.past(c2, ["docs/a.txt": "old a"])
    try world.past(c1, ["docs/a.txt": "older a"])
    return world
}

@MainActor @Test func severalVersionsSavedTogetherGetDistinctNamesAndTheOriginalGoesToAtMostOne() async throws {
    let world = try world()
    let model = try await world.open("docs", directory: true)
    model.setExpanded("a.txt", true)
    let rows = model.shown.versionRows(of: model.shown.items[0])
    #expect(rows.map(\.version.moment) == [.now, .capture(c2), .capture(c1)])
    model.select(Set(rows.map(\.id)))
    #expect(model.canCopy)  // even at Now: these are versions

    await model.restoreAsCopy()

    guard case .saved(let urls, _) = model.copy else {
        Issue.record("not saved: \(model.copy)")
        return
    }
    let names = urls.map(\.lastPathComponent)
    #expect(Set(names.map { $0.lowercased() }).count == 3)
    #expect(names.filter { $0 == "a.txt" }.count == 1)
    #expect(Set(urls.compactMap { try? String(contentsOf: $0, encoding: .utf8) }) == ["live a", "old a", "older a"])
    #expect(world.saved("a.txt") == "live a")  // the newest, first of the batch, has the name
    #expect(world.saved(RestoreNaming.restoredName(for: "a.txt", date: c2.date, timeZone: utcCalendar.timeZone)) == "old a")
    #expect(world.saved(RestoreNaming.restoredName(for: "a.txt", date: c1.date, timeZone: utcCalendar.timeZone)) == "older a")
    #expect(world.savedNames.count == 3)
    #expect(world.shareIsUntouched)
}

@MainActor @Test func versionsSavedWhileTheOriginalNameIsTakenAllGetDatedNames() async throws {
    let world = try world()
    try "mine".write(to: world.saveFolder.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
    let model = try await world.open("docs", directory: true)
    model.setExpanded("a.txt", true)
    let rows = model.shown.versionRows(of: model.shown.items[0])
    model.select([rows[1].id, rows[2].id])

    await model.restoreAsCopy()

    #expect(world.saved("a.txt") == "mine")
    #expect(world.savedNames.count == 3)
    #expect(world.saved(RestoreNaming.restoredName(for: "a.txt", date: c2.date, timeZone: utcCalendar.timeZone)) == "old a")
    #expect(world.saved(RestoreNaming.restoredName(for: "a.txt", date: c1.date, timeZone: utcCalendar.timeZone)) == "older a")
}

@MainActor @Test func aFileSelectedWithItsShownVersionIsSavedOnce() async throws {
    let world = try world()
    let model = try await world.open("docs", directory: true)
    model.pick(.capture(c2))
    model.setExpanded("a.txt", true)
    let shown = model.shown.versionRows(of: model.shown.items[0]).first { $0.version.isShown }
    model.select(["a.txt", try #require(shown).id])
    #expect(model.entriesToCopy.count == 1)

    await model.restoreAsCopy()
    #expect(world.savedNames == ["a.txt"])
    #expect(world.saved("a.txt") == "old a")
}

@MainActor @Test func copyingSeveralVersionsMakesOneFileEachUnderDistinctNames() async throws {
    let world = try world()
    let model = try await world.open("docs", directory: true)
    model.setExpanded("a.txt", true)
    let rows = model.shown.versionRows(of: model.shown.items[0])
    model.select([rows[1].id, rows[2].id])

    let urls = await model.copyToClipboard()

    #expect(urls.count == 2)
    #expect(Set(urls.map { $0.lastPathComponent.lowercased() }).count == 2)
    #expect(Set(urls.compactMap { try? String(contentsOf: $0, encoding: .utf8) }) == ["old a", "older a"])
    #expect(urls.contains { $0.lastPathComponent == "a.txt" })
}

// MARK: Naming a batch

@Test func namesClaimedEarlierInTheBatchCountAsTaken() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("smbh-naming-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let zone = TimeZone(identifier: "UTC")!
    let date = c2.date
    let dated = RestoreNaming.restoredName(for: "a.txt", date: date, timeZone: zone)

    var claimed = Set<String>()
    func next() -> String {
        let name = RestoreNaming.suggestedName(for: "a.txt", date: date, in: folder, timeZone: zone, alsoTaken: claimed)
        claimed.insert(name.lowercased())
        return name
    }
    // The same date three times over: the original once, then the dated name, then the dated name with a counter.
    #expect(next() == "a.txt")
    #expect(next() == dated)
    #expect(next() == dated.replacingOccurrences(of: ").txt", with: ") 2.txt"))
    #expect(RestoreNaming.suggestedName(for: "A.TXT", date: date, in: folder, timeZone: zone, alsoTaken: ["a.txt"]).hasPrefix("A (Restored"))
}
