import Foundation

/// Lists the server snapshots of a folder on a mounted share.
public enum CaptureLister {
    /// Newest first. An empty list is returned as is; the caller decides what that means.
    public static func captures(for directory: URL) async throws -> [Capture] {
        let path = directory.path
        let result = await withCheckedContinuation { (continuation: CheckedContinuation<Result<Data, Failure>, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: runSmbutil(path))
            }
        }
        switch result {
        case .success(let data):
            return try CaptureParser.parse(data)
        case .failure(let failure):
            if !FileManager.default.fileExists(atPath: path) { throw HistoryError.disconnected }
            throw HistoryError.failed(failure.message)
        }
    }

    private struct Failure: Error { let message: String }

    private static func runSmbutil(_ path: String) -> Result<Data, Failure> {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/smbutil")
        process.arguments = ["snapshot", "-m", path, "-f", "Json"]
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        do { try process.run() } catch {
            return .failure(Failure(message: "Could not run smbutil: \(error.localizedDescription)"))
        }
        // Drain stdout before waiting: a long capture list exceeds the pipe buffer.
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let message = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let text = String(decoding: message, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return .failure(Failure(message: text.isEmpty ? "smbutil exited with status \(process.terminationStatus)." : text))
        }
        return .success(data)
    }
}
