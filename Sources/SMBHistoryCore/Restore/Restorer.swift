import Darwin
import Foundation

public struct RestoreProgress: Sendable {
    public let completedBytes: Int64
    public let totalBytes: Int64
    /// Files finished so far inside this item; a single file is 1 once it is done.
    public let completedFiles: Int
}

public final class RestoreCancellation: @unchecked Sendable {
    private let flag = NSLock()
    private var cancelled = false

    public init() {}

    public func cancel() {
        flag.withLock { cancelled = true }
    }

    public var isCancelled: Bool { flag.withLock { cancelled } }
}

public enum RestoreOutcome: Sendable, Equatable {
    /// The published item.
    case restored(URL)
    /// The final name exists; the finished staged copy is kept so the caller can publish it under another name.
    case nameTaken(staged: URL)
    case cancelled
    case failed(String)
}

/// Copies an item out of a snapshot into a local folder without ever replacing anything: the copy is staged beside
/// its destination under a hidden name and published with an exclusive rename, so nothing partial is ever under
/// the final name.
public enum Restorer {
    /// A fresh hidden name in `folder` for a copy in the making, to be published with `publish(staged:as:)`.
    public static func stagedURL(in folder: URL) -> URL {
        folder.appendingPathComponent(".smb-history-\(UUID().uuidString).tmp")
    }

    /// Copies `source` into `folder` as `name`. Stages as `.smb-history-<uuid>.tmp`, then publishes without replacing.
    /// `knownTotalBytes` spares the walk that measures the source, when the caller has measured it already.
    public static func restore(
        source: URL,
        toFolder folder: URL,
        name: String,
        cancellation: RestoreCancellation = .init(),
        knownTotalBytes: Int64? = nil,
        progress: @escaping @Sendable (RestoreProgress) -> Void = { _ in }
    ) async -> RestoreOutcome {
        guard isPlainName(name) else { return .failed("Invalid name: \(name)") }
        let staged = stagedURL(in: folder)
        let copy: CopyResult = await withTaskCancellationHandler {
            await onBackgroundThread {
                copyItem(from: source, to: staged, cancellation: cancellation, knownTotalBytes: knownTotalBytes, progress: progress)
            }
        } onCancel: {
            cancellation.cancel()
        }
        switch copy {
        case .cancelled:
            remove(staged)
            return .cancelled
        case .failed(let message):
            remove(staged)
            return .failed(message)
        case .done:
            return await publish(staged: staged, as: name)
        }
    }

    /// Publishes an already staged copy (from `.nameTaken`) under another name in the same folder.
    public static func publish(staged: URL, as name: String) async -> RestoreOutcome {
        guard isPlainName(name) else { return .failed("Invalid name: \(name)") }
        let final = staged.deletingLastPathComponent().appendingPathComponent(name)
        return await onBackgroundThread { publishNow(staged: staged, final: final) }
    }

    /// Removes a staged copy that will not be published.
    public static func discard(staged: URL) { remove(staged) }

    // MARK: - Publishing

    private static func publishNow(staged: URL, final target: URL) -> RestoreOutcome {
        var info = stat()
        guard lstat(staged.path, &info) == 0 else { return failure("Staged copy is missing", errno) }
        let isFolder = (info.st_mode & S_IFMT) == S_IFDIR
        let final = URL(fileURLWithPath: target.path, isDirectory: isFolder)
        if renamex_np(staged.path, final.path, UInt32(RENAME_EXCL)) == 0 { return .restored(final) }
        if errno == EEXIST { return .nameTaken(staged: staged) }
        if errno == ENOTSUP {
            // A network volume has no exclusive rename: look first, then rename. A name another client takes in
            // between is the one case this cannot refuse.
            if lstat(final.path, &info) == 0 { return .nameTaken(staged: staged) }
            if rename(staged.path, final.path) == 0 { return .restored(final) }
        }
        return failure("Could not save \(final.lastPathComponent); the copy is kept at \(staged.path)", errno)
    }

    // MARK: - Copying

    private enum CopyResult { case done, cancelled, failed(String) }

    private final class CopyContext {
        let cancellation: RestoreCancellation
        let progress: @Sendable (RestoreProgress) -> Void
        let total: Int64
        var base: Int64 = 0
        var current: Int64 = 0
        var files = 0
        var reportedBytes: Int64 = -1
        var reportedFiles = -1

        init(cancellation: RestoreCancellation, progress: @escaping @Sendable (RestoreProgress) -> Void, total: Int64) {
            self.cancellation = cancellation
            self.progress = progress
            self.total = total
        }

        func report() {
            let done = min(base + current, total)
            guard done != reportedBytes || files != reportedFiles else { return }
            reportedBytes = done
            reportedFiles = files
            progress(RestoreProgress(completedBytes: done, totalBytes: total, completedFiles: files))
        }
    }

    private static func copyItem(
        from source: URL,
        to staged: URL,
        cancellation: RestoreCancellation,
        knownTotalBytes: Int64?,
        progress: @escaping @Sendable (RestoreProgress) -> Void
    ) -> CopyResult {
        var info = stat()
        guard lstat(source.path, &info) == 0 else { return .failed(message("Cannot read \(source.lastPathComponent)", errno)) }
        let isFolder = (info.st_mode & S_IFMT) == S_IFDIR
        if cancellation.isCancelled { return .cancelled }

        let context = CopyContext(cancellation: cancellation, progress: progress, total: knownTotalBytes ?? totalSize(of: source))
        context.report()

        guard let state = copyfile_state_alloc() else { return .failed("Out of memory") }
        defer { copyfile_state_free(state) }
        let callback: copyfile_callback_t = { what, stage, state, _, _, ctx in
            guard let ctx else { return Int32(COPYFILE_CONTINUE) }
            let context = Unmanaged<CopyContext>.fromOpaque(ctx).takeUnretainedValue()
            if context.cancellation.isCancelled { return Int32(COPYFILE_QUIT) }
            switch (what, stage) {
            case (Int32(COPYFILE_RECURSE_ERROR), _):
                return Int32(COPYFILE_QUIT)
            case (Int32(COPYFILE_RECURSE_FILE), Int32(COPYFILE_START)):
                context.base += context.current
                context.current = 0
            case (Int32(COPYFILE_RECURSE_FILE), Int32(COPYFILE_FINISH)):
                context.files += 1
                context.report()
            case (Int32(COPYFILE_COPY_DATA), Int32(COPYFILE_PROGRESS)):
                var copied: off_t = 0
                if copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied) == 0 {
                    context.current = Int64(copied)
                    context.report()
                }
            default:
                break
            }
            return Int32(COPYFILE_CONTINUE)
        }
        let unmanaged = Unmanaged.passUnretained(context)
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(callback, to: UnsafeRawPointer.self))
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), unmanaged.toOpaque())

        var flags = copyfile_flags_t(COPYFILE_ALL)
        if isFolder { flags |= copyfile_flags_t(COPYFILE_RECURSIVE) }
        let status = withExtendedLifetime(context) { copyfile(source.path, staged.path, state, flags) }
        if cancellation.isCancelled { return .cancelled }
        if status != 0 { return .failed(message("Could not copy \(source.lastPathComponent)", errno)) }
        context.base = context.total
        context.current = 0
        if !isFolder { context.files = 1 }
        context.report()
        return .done
    }

    private static func totalSize(of source: URL) -> Int64 {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        func size(_ url: URL) -> Int64 {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { return 0 }
            return Int64(values.fileSize ?? 0)
        }
        var total = size(source)
        if let walker = FileManager.default.enumerator(at: source, includingPropertiesForKeys: keys) {
            for case let url as URL in walker { total += size(url) }
        }
        return total
    }

    // MARK: - Helpers

    private static func isPlainName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
    }

    private static func remove(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    private static func message(_ text: String, _ code: Int32) -> String {
        "\(text): \(String(cString: strerror(code)))"
    }

    private static func failure(_ text: String, _ code: Int32) -> RestoreOutcome {
        .failed(message(text, code))
    }

    private static func onBackgroundThread<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: work()) }
        }
    }
}
