import Foundation
import Testing
@testable import SMBHistoryCore

private func run(_ tool: String, _ arguments: [String]) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(decoding: data, as: UTF8.self)
}

/// Opt-in: needs SMB_HISTORY_TEST_MOUNT, the path of a mounted share with at least one capture.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SMB_HISTORY_TEST_MOUNT"] != nil))
func liveMountOfNewestCaptureIsReadOnlyAndGoneAfterShutdown() async throws {
    let mountURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SMB_HISTORY_TEST_MOUNT"]!)
    let remountURL = try #require(try mountURL.resourceValues(forKeys: [.volumeURLForRemountingKey]).volumeURLForRemounting)
    let share = Share(mountURL: mountURL, remountURL: remountURL)

    let json = try run("/usr/bin/smbutil", ["snapshot", "-m", mountURL.path, "-f", "Json"])
    let parsed = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: [String: Any]])
    let tokens = parsed.values.flatMap { $0.values.compactMap { ($0 as? [String: Any])?["GMT"] as? String } }
    let newest = try #require(tokens.max())  // tokens sort by time
    let capture = Capture(token: newest, date: Date())

    let base = FileManager.default.temporaryDirectory.appendingPathComponent("smbh-live-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: base) }
    let pool = MountPool(share: share, mounter: NetFSMounter(), baseDirectory: base)
    do {
        let root = try await pool.root(for: .capture(capture))
        _ = try FileManager.default.contentsOfDirectory(atPath: root.path)
        #expect(throws: (any Error).self) { try Data().write(to: root.appendingPathComponent("smb-history-test-\(UUID().uuidString)")) }
        #expect(try run("/sbin/mount", []).contains(root.path))
        await pool.shutdown()
        #expect(!(try run("/sbin/mount", [])).contains(root.path))
    } catch {
        await pool.shutdown()
        throw error
    }
}
