import Foundation
import Testing
@testable import SMBHistoryCore

@Suite struct HandoffTests {
    @Test func awkwardPathsRoundTrip() throws {
        let target = URL(fileURLWithPath: "/mnt/a b/ü ñ & x=y #1/100% +plus")
        let items = [
            target.appendingPathComponent("a&b=c#d.txt"),
            target.appendingPathComponent("日本語 file?.txt"),
        ]
        let handoff = Handoff(target: target, items: items)
        let parsed = try #require(Handoff(url: handoff.url))
        #expect(parsed == handoff)
        #expect(handoff.url.scheme == "smbhistory")
        #expect(handoff.url.host == "open")
    }

    @Test func rejectsForeignURLs() {
        #expect(Handoff(url: URL(string: "https://open?target=/tmp")!) == nil)
        #expect(Handoff(url: URL(string: "smbhistory://other?target=/tmp")!) == nil)
        #expect(Handoff(url: URL(string: "smbhistory://open?item=/tmp/x")!) == nil)
    }

    @Test func destinations() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("handoff-\(UUID().uuidString)")
        let folder = root.appendingPathComponent("sub")
        let file = root.appendingPathComponent("a.txt")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: root) }

        let onFile = Handoff(target: root, items: [file]).destination
        #expect(onFile.folder == root)
        #expect(onFile.selection == ["a.txt"])

        for items in [[root], [], [folder]] {
            let d = Handoff(target: root, items: items).destination
            #expect(d.folder == (items == [folder] ? folder : root))
            #expect(d.selection.isEmpty)
        }
    }
}
