import Foundation
import Testing
@testable import SMBHistoryCore

private let enUS = Locale(identifier: "en_US")
private let now = date(2026, 12, 4, 12, 0)

private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date {
    utcCalendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
}

private func plain(_ text: String) -> String { text.replacingOccurrences(of: "\u{202F}", with: " ") }

private func item(
    _ name: String, directory: Bool = false, size: Int64 = 1, modified: TimeInterval = 0, deletedAt: Date? = nil, deleted: Bool = false
) -> FolderItem {
    let entry = Entry(
        url: URL(fileURLWithPath: "/x/\(deleted ? ".recycle/" : "")\(name)"), name: name, isDirectory: directory, size: size,
        modified: Date(timeIntervalSince1970: modified), changed: Date(timeIntervalSince1970: 0), fileID: 1,
        kind: deleted ? .deleted(at: deletedAt) : .live)
    return FolderItem(entry: entry, noLongerHere: false)
}

private func order(_ items: [FolderItem], _ key: FolderSortKey, ascending: Bool = true, kind: @escaping (FolderItem) -> String = { _ in "" }) -> [String] {
    FolderItem.ordered(items, by: key, ascending: ascending, kind: kind).map { $0.deleted(\.name) }
}

private extension FolderItem {
    func deleted(_ path: KeyPath<FolderItem, String>) -> String { isDeleted ? "trash:" + self[keyPath: path] : self[keyPath: path] }
}

// MARK: Selection

@MainActor @Test func selectReplacesTheSelectionAndDropsWhatIsNotShown() async {
    let backend = FakeBackend()
    await script(backend, folder: "docs", now: ["a", "b", "c"].map { fakeEntry($0) }, captures: [])
    let model = openItem(backend, "docs", directory: true)
    await model.settled()

    model.select(["a", "c"])
    #expect(model.shown.selection == ["a", "c"])
    model.select(["b", "nothing-like-it"])
    #expect(model.shown.selection == ["b"])
    model.select([])
    #expect(model.shown.selection.isEmpty)

    model.select(["a"])
    model.move(by: 1, extending: false)  // the keyboard goes on from the list's selection
    #expect(model.shown.selection == ["b"])
}

// MARK: Date Modified

@Test func dateModifiedIsFinderStyle() {
    func text(_ date: Date) -> String { plain(FriendlyDate.modified(date, now: now, calendar: utcCalendar, locale: enUS)) }
    #expect(text(date(2026, 12, 4, 4, 14)) == "Today at 4:14 AM")
    #expect(text(date(2026, 12, 3, 21, 0)) == "Yesterday at 9:00 PM")
    let older = text(date(2026, 12, 2, 22, 6))
    #expect(older.contains("Dec 2, 2026"))
    #expect(older.contains("10:06 PM"))
}

// MARK: Order

@Test func nameOrderPutsFoldersFirstInEitherDirectionAndTrashLast() {
    let items = [
        item("b", size: 5), item("z-dir", directory: true), item("a", size: 9), item("0-gone", deleted: true), item("Y-dir", directory: true),
    ]
    #expect(order(items, .name) == ["Y-dir", "z-dir", "a", "b", "trash:0-gone"])
    #expect(order(items, .name, ascending: false) == ["z-dir", "Y-dir", "b", "a", "trash:0-gone"])
}

@Test func otherOrdersMixFoldersWithFilesAndStillKeepTrashLast() {
    let items = [
        item("b", size: 5, modified: 20), item("dir", directory: true, size: 0, modified: 30), item("a", size: 9, modified: 10),
        item("gone", size: 1, modified: 5, deleted: true),
    ]
    #expect(order(items, .size) == ["dir", "b", "a", "trash:gone"])
    #expect(order(items, .size, ascending: false) == ["a", "b", "dir", "trash:gone"])
    #expect(order(items, .dateModified, ascending: false) == ["dir", "b", "a", "trash:gone"])
    #expect(order(items, .dateModified) == ["a", "b", "dir", "trash:gone"])
}

@Test func kindOrderUsesTheKindTextAndTiesFallBackToTheName() {
    let items = [item("b"), item("a"), item("c")]
    let kinds = ["a": "Plain Text", "b": "Image", "c": "Image"]
    #expect(order(items, .kind, kind: { kinds[$0.name]! }) == ["b", "c", "a"])
}

@Test func severalDeletedCopiesOfOneNameKeepNewestFirstWhateverTheDirection() {
    let older = item("a", deletedAt: Date(timeIntervalSince1970: 1_000), deleted: true)
    let newer = item("a", deletedAt: Date(timeIntervalSince1970: 5_000), deleted: true)
    let sorted = FolderItem.ordered([older, newer], by: .name, ascending: false, kind: { _ in "" })
    #expect(sorted.map(\.deletedAt) == [newer.deletedAt, older.deletedAt])
}

// MARK: Captions

@Test func aDeletedItemsCaptionSaysHowLongAgoAndAFolderSaysJustDeleted() {
    let recent = item("a", deletedAt: now.addingTimeInterval(-240), deleted: true)
    let caption = recent.caption(now: now, locale: enUS)
    #expect(caption?.hasPrefix("Deleted ") == true)
    #expect(caption?.contains("min") == true)
    #expect(item("dir", directory: true, deleted: true).caption(now: now, locale: enUS) == "Deleted")
    #expect(recent.label(now: now, locale: enUS) == "a, \(caption!)")
}

@Test func aDeletionIsTimedToTheMinuteNeverInSeconds() {
    for seconds in [0.0, 12, 59] {
        let item = item("a", deletedAt: now.addingTimeInterval(-seconds), deleted: true)
        #expect(item.caption(now: now, locale: enUS) == "Deleted just now")
    }
    let minute = item("a", deletedAt: now.addingTimeInterval(-60), deleted: true).caption(now: now, locale: enUS)
    #expect(minute?.contains("min") == true)
}

@Test func anItemGoneSinceThePickedDateSaysDeletedAndALiveOneSaysNothing() {
    let gone = FolderItem(entry: item("a").entry, noLongerHere: true)
    #expect(gone.caption(now: now, locale: enUS) == "Deleted")
    #expect(item("a").caption(now: now, locale: enUS) == nil)
    #expect(item("a").tooltip(now: now, calendar: utcCalendar, locale: enUS) == "a")
}

@Test func aDeletedItemsTooltipHasTheExactTime() {
    let deleted = item("a", deletedAt: date(2026, 12, 3, 17, 45), deleted: true)
    #expect(plain(deleted.tooltip(now: now, calendar: utcCalendar, locale: enUS)) == "a\nDeleted Yesterday, 5:45 PM")
}
