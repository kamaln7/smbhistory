import Foundation
import Testing
@testable import SMBHistoryCore

/// Records mounts; optionally fails the first attempts and delays each mount.
private final class FakeMounter: SnapshotMounting, @unchecked Sendable {
    private let lock = NSLock()
    private var failuresLeft: Int
    private let delay: Duration
    private(set) var mountCalls = 0
    private(set) var peak = 0
    private var current = 0
    private(set) var mounted: [URL] = []
    private(set) var unmounted: [URL] = []

    init(failFirst: Int = 0, delay: Duration = .milliseconds(30)) {
        failuresLeft = failFirst
        self.delay = delay
    }

    func mount(share: Share, capture: Capture, at mountPoint: URL) async throws {
        lock.withLock {
            mountCalls += 1
            current += 1
            peak = max(peak, current)
        }
        try? await Task.sleep(for: delay)
        let fail: Bool = lock.withLock {
            current -= 1
            if failuresLeft > 0 { failuresLeft -= 1; return true }
            mounted.append(mountPoint)
            return false
        }
        if fail { throw HistoryError.disconnected }
    }

    func unmount(_ mountPoint: URL) async throws {
        lock.withLock { unmounted.append(mountPoint) }
    }
}

private let share = Share(mountURL: URL(fileURLWithPath: "/mnt/example"), remountURL: URL(string: "smb://user@files.example/media")!)

private func capture(_ n: Int) -> Capture {
    Capture(token: "@GMT-2026.01.\(String(format: "%02d", n))-00.00.00", date: Date(timeIntervalSince1970: Double(n) * 86_400))
}

private func tempBase() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("smbh-pool-\(UUID().uuidString)")
}

private func entries(_ base: URL) -> [String] {
    (try? FileManager.default.contentsOfDirectory(atPath: base.path)) ?? []
}

@Test func nowNeedsNoMount() async throws {
    let mounter = FakeMounter()
    let base = tempBase()
    defer { try? FileManager.default.removeItem(at: base) }
    let pool = MountPool(share: share, mounter: mounter, baseDirectory: base)
    let root = try await pool.root(for: .now)
    #expect(root == share.mountURL)
    #expect(mounter.mountCalls == 0)
}

@Test func aPlannedRootIsNotMountedUntilAskedForAndThenIsThatSamePlace() async throws {
    let mounter = FakeMounter()
    let base = tempBase()
    defer { try? FileManager.default.removeItem(at: base) }
    let pool = MountPool(share: share, mounter: mounter, baseDirectory: base)

    let planned = await pool.plannedRoot(for: capture(1))
    #expect(await pool.plannedRoot(for: capture(1)) == planned)
    #expect(await pool.plannedRoot(for: capture(2)) != planned)
    #expect(mounter.mountCalls == 0)
    #expect(!FileManager.default.fileExists(atPath: planned.path))
    #expect(await pool.capture(holding: planned.appendingPathComponent("docs/a.txt")) == capture(1))
    #expect(await pool.capture(holding: share.mountURL.appendingPathComponent("docs/a.txt")) == nil)

    #expect(try await pool.root(for: .capture(capture(1))) == planned)
    #expect(mounter.mounted == [planned])
}

@Test func aCaptureTimeBecomesTheWindowsFileTimeASnapshotOpenCarries() {
    // 2026-01-02 12:00:00 UTC.
    #expect(RemoteShare.fileTime(fakeCapture(2)) == 134_118_288_000_000_000)
    #expect(RemoteShare.fileTime(nil) == 0)
}

@Test func concurrentRequestsForOneCaptureMountOnce() async throws {
    let mounter = FakeMounter()
    let base = tempBase()
    defer { try? FileManager.default.removeItem(at: base) }
    let pool = MountPool(share: share, mounter: mounter, baseDirectory: base)
    let roots = try await withThrowingTaskGroup(of: URL.self) { group in
        for _ in 0..<10 { group.addTask { try await pool.root(for: .capture(capture(1))) } }
        return try await group.reduce(into: [URL]()) { $0.append($1) }
    }
    #expect(Set(roots).count == 1)
    #expect(mounter.mountCalls == 1)
    #expect(try await pool.root(for: .capture(capture(1))) == roots[0])
    #expect(mounter.mountCalls == 1)
    #expect(roots[0].deletingLastPathComponent().path == URL(fileURLWithPath: realpath(base.path, nil).map { String(cString: $0) }!).path)
}

@Test func burstRespectsInFlightCap() async throws {
    let mounter = FakeMounter()
    let base = tempBase()
    defer { try? FileManager.default.removeItem(at: base) }
    let pool = MountPool(share: share, mounter: mounter, baseDirectory: base, maxConcurrent: 3)
    try await withThrowingTaskGroup(of: Void.self) { group in
        for n in 1...25 { group.addTask { _ = try await pool.root(for: .capture(capture(n))) } }
        try await group.waitForAll()
    }
    #expect(mounter.mountCalls == 25)
    #expect(mounter.peak <= 3)
    #expect(mounter.peak >= 2)
}

@Test func failedMountIsNotCachedAndFreesItsSlotAndDirectory() async throws {
    let mounter = FakeMounter(failFirst: 1)
    let base = tempBase()
    defer { try? FileManager.default.removeItem(at: base) }
    let pool = MountPool(share: share, mounter: mounter, baseDirectory: base, maxConcurrent: 1)
    await #expect(throws: HistoryError.disconnected) { try await pool.root(for: .capture(capture(1))) }
    #expect(entries(base.resolvingSymlinksInPath()).isEmpty)
    // With a cap of 1 this would hang if the failed attempt kept its slot.
    let root = try await pool.root(for: .capture(capture(1)))
    #expect(mounter.mountCalls == 2)
    #expect(FileManager.default.fileExists(atPath: root.path))
}

@Test func shutdownUnmountsEverythingAndIsRepeatable() async throws {
    let mounter = FakeMounter()
    let base = tempBase()
    defer { try? FileManager.default.removeItem(at: base) }
    let pool = MountPool(share: share, mounter: mounter, baseDirectory: base)
    for n in 1...3 { _ = try await pool.root(for: .capture(capture(n))) }
    await pool.shutdown()
    #expect(Set(mounter.unmounted) == Set(mounter.mounted))
    #expect(mounter.unmounted.count == 3)
    #expect(entries(base.resolvingSymlinksInPath()).isEmpty)
    await pool.shutdown()
    #expect(mounter.unmounted.count == 3)
    // Nothing is mounted after shutdown: a request left in flight at exit can hang the system's mount agent.
    await #expect(throws: HistoryError.self) { _ = try await pool.root(for: .capture(capture(1))) }
    #expect(mounter.mountCalls == 3)
}

@Test func baseDirectoryResolvesSymlinks() async throws {
    let real = tempBase()
    let link = tempBase()
    try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
    defer { try? FileManager.default.removeItem(at: real); try? FileManager.default.removeItem(at: link) }
    let mounter = FakeMounter()
    let pool = MountPool(share: share, mounter: mounter, baseDirectory: link)
    let root = try await pool.root(for: .capture(capture(1)))
    #expect(!root.path.hasPrefix(link.path))
    await pool.shutdown()
}

@Test func removeStaleMountsDeletesEmptyLeftovers() async throws {
    let base = tempBase()
    defer { try? FileManager.default.removeItem(at: base) }
    try FileManager.default.createDirectory(at: base.appendingPathComponent("left-over"), withIntermediateDirectories: true)
    let kept = base.appendingPathComponent("has-file")
    try FileManager.default.createDirectory(at: kept, withIntermediateDirectories: true)
    try Data().write(to: kept.appendingPathComponent("x"))
    await MountPool.removeStaleMounts(in: base)
    #expect(entries(base) == ["has-file"])
}

@Test func mountReturnCodesMapToHistoryErrors() {
    #expect(NetFSMounter.historyError(forMountReturn: 0) == nil)
    #expect(NetFSMounter.historyError(forMountReturn: 12) == .expired)
    #expect(NetFSMounter.historyError(forMountReturn: ENOENT) == .expired)
    for rc in [EACCES, EPERM, EAUTH] { #expect(NetFSMounter.historyError(forMountReturn: rc) == .denied) }
    for rc in [ENOTCONN, EHOSTUNREACH, ETIMEDOUT, ENETDOWN, EHOSTDOWN] {
        #expect(NetFSMounter.historyError(forMountReturn: rc) == .disconnected)
    }
    #expect(NetFSMounter.historyError(forMountReturn: 62) == .failed("mount failed: 62"))
}
