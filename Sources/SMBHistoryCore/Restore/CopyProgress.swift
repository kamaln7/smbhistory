import Foundation

/// How far a copy has got, over all the items being copied. Files are counted, folders are not.
public struct CopyProgress: Equatable, Sendable {
    public var filesDone = 0
    public var filesTotal = 0
    public var bytesDone: Int64 = 0
    public var bytesTotal: Int64 = 0
    /// Over a short moving window; nil until there is enough data to say.
    public var bytesPerSecond: Double?
    /// The sources are still being measured.
    public var isPreparing = false
    /// The totals are known. False when measuring failed: the copy goes on with what is done so far.
    public var hasTotals = true

    public init() {}

    public static var preparing: CopyProgress {
        var progress = CopyProgress()
        progress.isPreparing = true
        return progress
    }

    /// 0...1, or nil when the bar can only be indeterminate.
    public var fraction: Double? {
        guard !isPreparing, hasTotals else { return nil }
        if bytesTotal > 0 { return min(1, Double(bytesDone) / Double(bytesTotal)) }
        return filesTotal > 0 ? min(1, Double(filesDone) / Double(filesTotal)) : 1
    }

    /// "21/60 items. 6.6MB/18MB @ 4.6MB/s"; a single file has no items part, and the speed is left out until it
    /// is known and while it is zero.
    public var line: String {
        if isPreparing { return "Preparing…" }
        var line = ""
        if hasTotals {
            if filesTotal > 1 { line += "\(filesDone)/\(filesTotal) items. " }
            line += "\(Self.bytes(bytesDone))/\(Self.bytes(bytesTotal))"
        } else {
            if filesDone > 1 { line += "\(filesDone) items. " }
            line += Self.bytes(bytesDone)
        }
        if let speed = bytesPerSecond, speed >= 1 { line += " @ \(Self.bytes(Int64(speed)))/s" }
        return line
    }

    /// "6.6MB": the system's size text without its space. Under 1 KB it is "0.5KB", not a rounded "0KB" or
    /// "1KB"; nothing at all stays "0KB".
    static func bytes(_ count: Int64) -> String {
        if count > 0, count < 1000 {
            return (Double(max(count, 100)) / 1000).formatted(.number.precision(.fractionLength(1))) + "KB"
        }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false
        formatter.allowedUnits = [.useKB, .useMB, .useGB, .useTB]
        return formatter.string(fromByteCount: count).filter { $0 != " " && $0 != "\u{00A0}" }
    }
}

/// What one top-level item holds, measured before it is copied.
public struct ItemTotals: Equatable, Sendable {
    public var files: Int
    public var bytes: Int64

    public init(files: Int, bytes: Int64) {
        self.files = files
        self.bytes = bytes
    }
}

/// Measures a source tree with the bulk directory API, one listing per folder.
public enum CopyTotals {
    public enum Measure: Equatable, Sendable {
        case measured(ItemTotals)
        case cancelled
        case failed
    }

    /// A file is itself; a folder is every file below it, hidden ones too (they are copied too).
    public static func measure(_ entry: Entry, cancellation: RestoreCancellation) async -> Measure {
        guard entry.isDirectory else { return .measured(ItemTotals(files: 1, bytes: entry.size)) }
        let url = entry.url
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(returning: walk(url, cancellation))
                }
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    private static func walk(_ root: URL, _ cancellation: RestoreCancellation) -> Measure {
        var totals = ItemTotals(files: 0, bytes: 0)
        var pending = [root]
        while let directory = pending.popLast() {
            if cancellation.isCancelled { return .cancelled }
            guard let records = try? DirectoryLister.bulkList(directory, includeHidden: true) else { return .failed }
            for record in records {
                if record.isDirectory {
                    pending.append(directory.appendingPathComponent(record.name, isDirectory: true))
                } else {
                    totals.files += 1
                    totals.bytes += record.size
                }
            }
        }
        return .measured(totals)
    }
}

/// Folds the reports of the items of one copy into one `CopyProgress`, with a speed over the last few seconds,
/// and decides which of them are worth showing: no more than a few a second, and the end of each item always.
public struct CopyTracker: Sendable {
    /// What the copy knows about each top-level item up front; `totals` is nil when it could not be measured.
    public struct Item: Sendable {
        public var isDirectory: Bool
        public var totals: ItemTotals?

        public init(isDirectory: Bool, totals: ItemTotals?) {
            self.isDirectory = isDirectory
            self.totals = totals
        }
    }

    public static let minimumInterval: TimeInterval = 0.25
    public static let speedWindow: TimeInterval = 3

    private let items: [Item]
    private let hasTotals: Bool
    private var finishedFiles = 0
    private var finishedBytes: Int64 = 0
    private var currentFiles = 0
    private var currentBytes: Int64 = 0
    private var samples: [(time: Date, bytes: Int64)] = []
    private var lastShown: Date?

    public init(items: [Item], now: Date) {
        self.items = items
        hasTotals = items.allSatisfy { $0.totals != nil }
        samples = [(now, 0)]
    }

    /// The first thing to show once the totals are known.
    public var start: CopyProgress { snapshot(speed: nil) }

    /// Progress inside item `index`; nil when it is too soon after the last one shown.
    public mutating func update(item index: Int, files: Int, bytes: Int64, now: Date) -> CopyProgress? {
        currentFiles = files
        currentBytes = bytes
        let speed = record(now)
        if let lastShown, now.timeIntervalSince(lastShown) < Self.minimumInterval { return nil }
        lastShown = now
        return snapshot(speed: speed, item: index)
    }

    /// Item `index` is done in full: always shown.
    public mutating func finish(item index: Int, now: Date) -> CopyProgress {
        let totals = items[index].totals
        finishedFiles += totals?.files ?? max(currentFiles, items[index].isDirectory ? 0 : 1)
        finishedBytes += totals?.bytes ?? currentBytes
        currentFiles = 0
        currentBytes = 0
        let speed = record(now)
        lastShown = now
        return snapshot(speed: speed)
    }

    private mutating func record(_ now: Date) -> Double? {
        samples.append((now, finishedBytes + currentBytes))
        samples.removeAll { now.timeIntervalSince($0.time) > Self.speedWindow }
        guard let oldest = samples.first else { return nil }
        let span = now.timeIntervalSince(oldest.time)
        let delta = finishedBytes + currentBytes - oldest.bytes
        guard span >= 1, delta > 0 else { return nil }
        return Double(delta) / span
    }

    private func snapshot(speed: Double?, item: Int? = nil) -> CopyProgress {
        var progress = CopyProgress()
        progress.hasTotals = hasTotals
        progress.bytesPerSecond = speed
        var files = currentFiles
        var bytes = currentBytes
        if let item, let totals = items[item].totals {  // never past what the item was measured to hold
            files = min(files, totals.files)
            bytes = min(bytes, totals.bytes)
        }
        progress.filesDone = finishedFiles + files
        progress.bytesDone = finishedBytes + bytes
        if hasTotals {
            progress.filesTotal = items.reduce(0) { $0 + ($1.totals?.files ?? 0) }
            progress.bytesTotal = items.reduce(0) { $0 + ($1.totals?.bytes ?? 0) }
        }
        return progress
    }
}
