import Foundation
import Testing
@testable import SMBHistoryCore

/// A tree of 4 files and 16 bytes: a (3), .hidden (1), sub/b (5), sub/deep/c (7), and an empty folder.
private func makeTree() throws -> (root: URL, folder: Entry) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("smbh-progress-\(UUID().uuidString)")
    let tree = root.appendingPathComponent("tree")
    let manager = FileManager.default
    try manager.createDirectory(at: tree.appendingPathComponent("sub/deep"), withIntermediateDirectories: true)
    try manager.createDirectory(at: tree.appendingPathComponent("empty"), withIntermediateDirectories: true)
    try Data(count: 3).write(to: tree.appendingPathComponent("a"))
    try Data(count: 1).write(to: tree.appendingPathComponent(".hidden"))
    try Data(count: 5).write(to: tree.appendingPathComponent("sub/b"))
    try Data(count: 7).write(to: tree.appendingPathComponent("sub/deep/c"))
    let folder = try #require(try DirectoryLister.list(root).first { $0.name == "tree" })
    return (root, folder)
}

private final class Collected: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [RestoreProgress] = []
    func add(_ progress: RestoreProgress) { lock.withLock { stored.append(progress) } }
    var all: [RestoreProgress] { lock.withLock { stored } }
}

// MARK: Totals

@Test func totalsCountFilesOnlyAcrossNestedFoldersHiddenOnesIncluded() async throws {
    let (root, folder) = try makeTree()
    defer { try? FileManager.default.removeItem(at: root) }

    let measure = await CopyTotals.measure(folder, cancellation: RestoreCancellation())

    #expect(measure == .measured(ItemTotals(files: 4, bytes: 16)))
}

@Test func aFileIsItsOwnTotals() async {
    let file = fakeEntry("a.txt", size: 42)
    #expect(await CopyTotals.measure(file, cancellation: RestoreCancellation()) == .measured(ItemTotals(files: 1, bytes: 42)))
}

@Test func aWalkThatCannotReadTheTreeFails() async {
    let missing = Entry(
        url: URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)"), name: "x", isDirectory: true, size: 0,
        modified: Date(), changed: Date(), fileID: 1, kind: .live)
    #expect(await CopyTotals.measure(missing, cancellation: RestoreCancellation()) == .failed)
}

@Test func aCancelledWalkSaysSo() async throws {
    let (root, folder) = try makeTree()
    defer { try? FileManager.default.removeItem(at: root) }
    let cancellation = RestoreCancellation()
    cancellation.cancel()

    #expect(await CopyTotals.measure(folder, cancellation: cancellation) == .cancelled)
}

// MARK: Progress of a real copy

@Test func theProgressOfARealCopyEndsWithEveryFileAndByteDone() async throws {
    let (root, folder) = try makeTree()
    defer { try? FileManager.default.removeItem(at: root) }
    let destination = root.appendingPathComponent("out")
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
    guard case .measured(let totals) = await CopyTotals.measure(folder, cancellation: RestoreCancellation()) else {
        Issue.record("not measured")
        return
    }
    var tracker = CopyTracker(items: [.init(isDirectory: true, totals: totals)], now: Date(timeIntervalSince1970: 0))
    let collected = Collected()

    let outcome = await Restorer.restore(
        source: folder.url, toFolder: destination, name: "tree", knownTotalBytes: totals.bytes
    ) { collected.add($0) }

    guard case .restored = outcome else {
        Issue.record("not restored: \(outcome)")
        return
    }
    var shown: [CopyProgress] = []
    for (second, report) in collected.all.enumerated() {
        // A second apart: never throttled.
        let update = tracker.update(
            item: 0, files: report.completedFiles, bytes: report.completedBytes, now: Date(timeIntervalSince1970: Double(second + 1)))
        shown.append(try #require(update))
    }
    let last = tracker.finish(item: 0, now: Date(timeIntervalSince1970: 100))
    #expect(last.filesDone == 4 && last.filesTotal == 4)
    #expect(last.bytesDone == 16 && last.bytesTotal == 16)
    #expect(last.fraction == 1)
    #expect(zip(shown, shown.dropFirst()).allSatisfy { $0.bytesDone <= $1.bytesDone && $0.filesDone <= $1.filesDone })
    #expect(shown.allSatisfy { $0.filesDone <= 4 && $0.bytesDone <= 16 })
}

// MARK: The line

@Test func aSingleFileHasNoItemsPart() {
    var progress = CopyProgress()
    progress.filesTotal = 1
    progress.filesDone = 0
    progress.bytesDone = 120_000_000
    progress.bytesTotal = 2_400_000_000
    progress.bytesPerSecond = 18_000_000
    #expect(progress.line == "120MB/2.4GB @ 18MB/s")
}

@Test func severalFilesSayHowManyAreDone() {
    var progress = CopyProgress()
    progress.filesTotal = 340
    progress.filesDone = 12
    progress.bytesDone = 120_000_000
    progress.bytesTotal = 2_400_000_000
    progress.bytesPerSecond = 18_000_000
    #expect(progress.line == "12/340 items. 120MB/2.4GB @ 18MB/s")
}

@Test func theSpeedIsLeftOutUntilKnownAndWhenZero() {
    var progress = CopyProgress()
    progress.filesTotal = 2
    progress.bytesTotal = 10_000_000
    #expect(progress.line == "0/2 items. 0KB/10MB")
    progress.bytesPerSecond = 0
    #expect(progress.line == "0/2 items. 0KB/10MB")
}

@Test func whilePreparingTheBarIsIndeterminateAndTheLineSaysSo() {
    #expect(CopyProgress.preparing.line == "Preparing…")
    #expect(CopyProgress.preparing.fraction == nil)
}

@Test func withoutTotalsOnlyTheDoneFiguresShowAndTheBarIsIndeterminate() {
    var progress = CopyProgress()
    progress.hasTotals = false
    progress.filesDone = 5
    progress.bytesDone = 2_000
    #expect(progress.line == "5 items. 2KB")
    #expect(progress.fraction == nil)
}

// MARK: Speed and throttling

@Test func theSpeedComesFromAnInjectedClockOverTheLastFewSeconds() {
    let t0 = Date(timeIntervalSince1970: 1_000)
    var tracker = CopyTracker(items: [.init(isDirectory: false, totals: ItemTotals(files: 1, bytes: 100_000_000))], now: t0)

    #expect(tracker.update(item: 0, files: 0, bytes: 1_000_000, now: t0.addingTimeInterval(0.5))?.bytesPerSecond == nil)  // too soon
    #expect(tracker.update(item: 0, files: 0, bytes: 10_000_000, now: t0.addingTimeInterval(2))?.bytesPerSecond == 5_000_000)
    #expect(tracker.update(item: 0, files: 0, bytes: 10_000_000, now: t0.addingTimeInterval(2.1)) == nil)  // throttled
    // Four seconds in, the first sample has left the window: the speed is that of the last three seconds.
    let later = tracker.update(item: 0, files: 0, bytes: 40_000_000, now: t0.addingTimeInterval(5))
    #expect(later?.bytesPerSecond == 10_000_000)  // 30 MB since t0 + 2
}

@Test func noProgressMeansNoSpeed() {
    let t0 = Date(timeIntervalSince1970: 1_000)
    var tracker = CopyTracker(items: [.init(isDirectory: false, totals: ItemTotals(files: 1, bytes: 10))], now: t0)
    #expect(tracker.update(item: 0, files: 0, bytes: 0, now: t0.addingTimeInterval(2))?.bytesPerSecond == nil)
}

@Test func throttlingNeverDropsTheFinalUpdate() {
    let t0 = Date(timeIntervalSince1970: 1_000)
    let items = [CopyTracker.Item(isDirectory: false, totals: ItemTotals(files: 1, bytes: 100))]
    var tracker = CopyTracker(items: items, now: t0)

    #expect(tracker.update(item: 0, files: 0, bytes: 10, now: t0.addingTimeInterval(1)) != nil)
    #expect(tracker.update(item: 0, files: 0, bytes: 50, now: t0.addingTimeInterval(1.1)) == nil)
    #expect(tracker.update(item: 0, files: 0, bytes: 99, now: t0.addingTimeInterval(1.2)) == nil)
    let final = tracker.finish(item: 0, now: t0.addingTimeInterval(1.3))  // 0.3 s after the last shown, and too soon after 1.2
    #expect(final.bytesDone == 100 && final.bytesTotal == 100)
    #expect(final.filesDone == 1 && final.fraction == 1)
}

@Test func severalItemsAddUp() {
    let t0 = Date(timeIntervalSince1970: 1_000)
    let items = [
        CopyTracker.Item(isDirectory: true, totals: ItemTotals(files: 3, bytes: 30)),
        CopyTracker.Item(isDirectory: false, totals: ItemTotals(files: 1, bytes: 70)),
    ]
    var tracker = CopyTracker(items: items, now: t0)
    #expect(tracker.start.filesTotal == 4 && tracker.start.bytesTotal == 100)

    let first = tracker.finish(item: 0, now: t0.addingTimeInterval(1))
    #expect(first.filesDone == 3 && first.bytesDone == 30)
    let during = tracker.update(item: 1, files: 0, bytes: 35, now: t0.addingTimeInterval(2))
    #expect(during?.bytesDone == 65 && during?.filesDone == 3)
    let end = tracker.finish(item: 1, now: t0.addingTimeInterval(3))
    #expect(end.filesDone == 4 && end.bytesDone == 100 && end.fraction == 1)
}

@Test func anItemThatCouldNotBeMeasuredLeavesTheTotalsUnknownButCountsWhatIsDone() {
    let t0 = Date(timeIntervalSince1970: 1_000)
    let items = [
        CopyTracker.Item(isDirectory: true, totals: nil),
        CopyTracker.Item(isDirectory: false, totals: ItemTotals(files: 1, bytes: 10)),
    ]
    var tracker = CopyTracker(items: items, now: t0)
    #expect(!tracker.start.hasTotals)

    let during = tracker.update(item: 0, files: 2, bytes: 500, now: t0.addingTimeInterval(1))
    #expect(during?.filesDone == 2 && during?.bytesDone == 500 && during?.fraction == nil)
    let afterFolder = tracker.finish(item: 0, now: t0.addingTimeInterval(2))
    #expect(afterFolder.filesDone == 2 && afterFolder.bytesDone == 500)
    let end = tracker.finish(item: 1, now: t0.addingTimeInterval(3))
    #expect(end.filesDone == 3 && end.bytesDone == 510)
}

@Test func aSizeUnderOneKilobyteIsNotRoundedToNothing() {
    #expect(CopyProgress.bytes(0) == "0KB")
    #expect(CopyProgress.bytes(18) == "0.1KB")
    #expect(CopyProgress.bytes(512) == "0.5KB")
    #expect(CopyProgress.bytes(6_600_000) == "6.6MB")
}
