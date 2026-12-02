import Foundation

/// Mounts captures on first use, shares one mount per capture, and caps concurrent mount attempts.
public actor MountPool {
    private let share: Share
    private let mounter: any SnapshotMounting
    private let baseDirectory: URL
    private let maxConcurrent: Int

    /// Where each capture is or would be mounted; `roots` holds the ones that are.
    private var planned: [Capture: URL] = [:]
    private var roots: [Capture: URL] = [:]
    private var attempts: [Capture: Task<URL, Error>] = [:]
    private var running = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var isShutDown = false

    /// `baseDirectory` is created if missing and resolved to a symlink-free path.
    public init(share: Share, mounter: any SnapshotMounting, baseDirectory: URL, maxConcurrent: Int = 6) {
        self.share = share
        self.mounter = mounter
        self.baseDirectory = Self.realURL(baseDirectory)
        self.maxConcurrent = max(1, maxConcurrent)
    }

    /// The root to read at `moment`: the live mount for `.now`, else the capture's mount.
    public func root(for moment: Moment) async throws -> URL {
        guard case .capture(let capture) = moment else { return share.mountURL }
        if let root = roots[capture] { return root }
        // A mount request still in flight when the process exits can hang the system's mount agent.
        guard !isShutDown else { throw HistoryError.failed("The window was closed.") }
        if let attempt = attempts[capture] { return try await attempt.value }
        let attempt = Task { try await self.mountNew(capture) }
        attempts[capture] = attempt
        return try await attempt.value
    }

    /// Where `capture` is mounted once something asks `root(for:)` for it. Nothing is there before that.
    public func plannedRoot(for capture: Capture) -> URL {
        if let directory = planned[capture] { return directory }
        let directory = baseDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        planned[capture] = directory
        return directory
    }

    /// The capture whose mount holds `url`, mounted or not; nil for a path outside this pool's mounts.
    public func capture(holding url: URL) -> Capture? {
        let path = url.path
        return planned.first { path.hasPrefix($0.value.path + "/") }?.key
    }

    /// Unmounts everything this pool mounted and removes the directories; no mount starts afterwards.
    /// Safe to call twice.
    public func shutdown() async {
        isShutDown = true
        while let attempt = attempts.values.first { _ = try? await attempt.value }
        for (capture, root) in roots {
            do {
                try await mounter.unmount(root)
                rmdir(root.path)
                roots[capture] = nil
            } catch {
                // Still mounted: keep the directory, removeStaleMounts cleans it up next launch.
            }
        }
    }

    /// Force-unmounts smbfs mounts left under `baseDirectory` by a crash and removes empty leftovers.
    public static func removeStaleMounts(in baseDirectory: URL) async {
        let base = realURL(baseDirectory).path
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .utility).async {
                var list: UnsafeMutablePointer<statfs>?
                let count = getmntinfo(&list, MNT_NOWAIT)
                for i in 0..<Int(max(count, 0)) {
                    guard let info = list?[i] else { continue }
                    let type = withUnsafePointer(to: info.f_fstypename) {
                        $0.withMemoryRebound(to: CChar.self, capacity: Int(MFSTYPENAMELEN)) { String(cString: $0) }
                    }
                    let path = withUnsafePointer(to: info.f_mntonname) {
                        $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
                    }
                    if type == "smbfs", path.hasPrefix(base + "/") { _ = Darwin.unmount(path, MNT_FORCE) }
                }
                let children = (try? FileManager.default.contentsOfDirectory(atPath: base)) ?? []
                for child in children { rmdir(base + "/" + child) }  // fails unless empty
                continuation.resume()
            }
        }
    }

    private func mountNew(_ capture: Capture) async throws -> URL {
        defer { attempts[capture] = nil }
        await acquireSlot()
        defer { releaseSlot() }
        let directory = plannedRoot(for: capture)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            try await mounter.mount(share: share, capture: capture, at: directory)
        } catch {
            rmdir(directory.path)
            throw error
        }
        roots[capture] = directory
        return directory
    }

    private func acquireSlot() async {
        if running < maxConcurrent {
            running += 1
        } else {
            await withCheckedContinuation { waiters.append($0) }  // the slot is handed over by releaseSlot
        }
    }

    private func releaseSlot() {
        if waiters.isEmpty {
            running -= 1
        } else {
            waiters.removeFirst().resume()
        }
    }

    private static func realURL(_ url: URL) -> URL {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        guard let resolved = realpath(url.path, nil) else { return url }
        defer { free(resolved) }
        return URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
    }
}
