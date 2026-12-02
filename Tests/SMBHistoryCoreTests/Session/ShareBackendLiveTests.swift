import Foundation
import Testing
@testable import SMBHistoryCore

private func mounts() throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/sbin/mount")
    let pipe = Pipe()
    process.standardOutput = pipe
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(decoding: data, as: UTF8.self)
}

/// Opt-in: needs SMB_HISTORY_TEST_MOUNT, the path of a mounted share with at least one capture at its root.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SMB_HISTORY_TEST_MOUNT"] != nil))
func liveShareBackendListsCapturesAndEntriesAndLeavesNoMountBehind() async throws {
    let mountURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SMB_HISTORY_TEST_MOUNT"]!)
    let (share, relativePath) = try ShareResolver.resolve(mountURL)
    #expect(relativePath == "")

    let base = FileManager.default.temporaryDirectory.appendingPathComponent("smbh-backend-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: base) }

    let backend = ShareBackend(share: share, baseDirectory: base)
    let model = await ItemModel(backend: backend, share: share, relativePath: relativePath, isDirectory: true)
    await model.settled()
    do {
        let captures = try await backend.captures(relativePath: "")
        let newest = try #require(captures.first)
        let live = try await backend.entries(relativePath: "", moment: .now)
        let past = try await backend.entries(relativePath: "", moment: .capture(newest))
        #expect(try await backend.entries(relativePath: "", moment: .capture(newest)) == past)  // cached listing agrees
        // The trash reads at Now and at a capture without failing.
        _ = try await backend.deleted(relativePath: "", moment: .now)
        _ = try await backend.deleted(relativePath: "", moment: .capture(newest))

        // The model path: the folder at Now (live times may move while we look, so compare names).
        #expect(await model.shown.failure == nil)
        #expect(await model.shown.rows.first?.moment == .now)
        await model.pick(.now)
        // Other live tests create and remove scratch folders at the share root while this runs.
        let stable = { (names: [String]) in names.filter { !$0.hasPrefix("smb-history-test-") } }
        #expect(await stable(model.shown.items.map(\.name)) == stable(live.map(\.name)))

        // Only this backend's own mount directory counts: other tests run in parallel and mount captures too.
        let ownMounts = base.resolvingSymlinksInPath().path
        #expect(try mounts().contains(ownMounts))

        await backend.close()
        #expect(!(try mounts().contains(ownMounts)))
    } catch {
        await backend.close()
        throw error
    }
}
