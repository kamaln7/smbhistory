// A developer's check of the real backend against a mounted share, with the keychain login the app uses.
// Sign it like the app (scripts/probe.sh) so macOS treats its keychain access as the app's.
//
//   probe history <folder on a mounted share>
//   probe restore <file on a mounted share> <folder on the same share to restore into>
import Foundation
import SMBHistoryCore

func mountCount() -> Int {
    var list: UnsafeMutablePointer<statfs>?
    let count = Int(getmntinfo(&list, MNT_NOWAIT))
    return (0..<count).filter { index in
        withUnsafePointer(to: list![index].f_fstypename) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MFSTYPENAMELEN)) { String(cString: $0) == "smbfs" }
        }
    }.count
}

func seconds(_ start: Date) -> String { String(format: "%.3fs", Date().timeIntervalSince(start)) }

let arguments = CommandLine.arguments
guard arguments.count >= 3 else {
    print("usage: probe history <folder> | probe restore <file> <folder>")
    exit(2)
}
let target = URL(fileURLWithPath: arguments[2])
let (share, relativePath) = try ShareResolver.resolve(target)
let backend = ShareBackend(share: share, logins: KeychainLogins())
let mountsBefore = mountCount()

switch arguments[1] {
case "history":
    var start = Date()
    let now = try await backend.entries(relativePath: relativePath, moment: .now)
    print("now: \(now.count) items (\(seconds(start)), sign-in included)")
    let captures = try await backend.captures(relativePath: relativePath).sorted(by: >)
    start = Date()
    for capture in captures {
        do {
            let entries = try await backend.entries(relativePath: relativePath, moment: .capture(capture))
            let trash = try await backend.deleted(relativePath: relativePath, moment: .capture(capture))
            let first = entries.first.map { "\($0.name) \($0.size) id \($0.fileID)" } ?? "-"
            print("\(capture.token): \(entries.count) items, \(trash.count) deleted; first: \(first)")
        } catch {
            print("\(capture.token): \(error)")
        }
    }
    print("\(captures.count) dates read in \(seconds(start)); mounts made: \(mountCount() - mountsBefore)")
    for entry in now.prefix(3) { print("now: \(entry.name) \(entry.size) id \(entry.fileID) \(entry.modified.timeIntervalSince1970)") }
    if let capture = captures.first, let entry = try await backend.entries(relativePath: relativePath, moment: .capture(capture)).first {
        start = Date()
        try await backend.prepareToRead([entry])
        let readable = FileManager.default.fileExists(atPath: entry.url.path)
        print("made \(capture.token) readable in \(seconds(start)): \(readable); mounts made: \(mountCount() - mountsBefore)")
    }
case "restore":
    guard arguments.count == 4 else { exit(2) }
    let folder = URL(fileURLWithPath: arguments[3], isDirectory: true)
    let name = target.lastPathComponent
    let parent = (relativePath as NSString).deletingLastPathComponent
    for capture in try await backend.captures(relativePath: parent).sorted(by: >) {
        guard let entry = try? await backend.entries(relativePath: parent, moment: .capture(capture)).first(where: { $0.name == name })
        else { continue }
        let (_, into) = try ShareResolver.resolve(folder)
        let final = RestoreNaming.suggestedName(for: name, date: capture.date, in: folder, timeZone: .current)
        let start = Date()
        let restored = await backend.restoreOnServer(entry, toFolder: into, name: final, cancellation: .init()) { _ in }
        print("\(capture.token): \(entry.isDirectory ? "folder" : "\(entry.size) bytes") restored on the server: \(restored) (\(seconds(start)))")
        break
    }
    print("mounts made: \(mountCount() - mountsBefore)")
default:
    exit(2)
}
await backend.close()
