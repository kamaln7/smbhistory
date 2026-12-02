import Foundation
import Testing
@testable import SMBHistoryCore

@Suite struct CaptureParserTests {
    private func json(_ s: String) -> Data { Data(s.utf8) }

    @Test func parsesObservedShapeIgnoringSiblings() throws {
        let data = json("""
        {"\\/some\\/dir": {
          "0": {"GMT": "@GMT-2026.12.02-19.00.03", "Local": "Wed Dec  2 21:00:03 2026 "},
          "1": {"GMT": "@GMT-2026.12.02-20.00.04", "Local": "x"},
          "count": 2, "note": "hi", "other": {"Local": "no gmt"}, "bad": {"GMT": 5}
        }}
        """)
        let captures = try CaptureParser.parse(data)
        #expect(captures.map(\.token) == ["@GMT-2026.12.02-20.00.04", "@GMT-2026.12.02-19.00.03"])
        #expect(captures[1].date == Date(timeIntervalSince1970: 1_796_238_003))
    }

    @Test func tokenIsUTCNotLocal() throws {
        let c = try CaptureParser.parse(json(#"{"p":{"0":{"GMT":"@GMT-1970.01.01-00.01.00"}}}"#))
        #expect(c.first?.date == Date(timeIntervalSince1970: 60))
    }

    @Test func combinesDuplicatesAndSortsNewestFirst() throws {
        let data = json(#"""
        {"p":{"0":{"GMT":"@GMT-2026.01.01-00.00.00"},"1":{"GMT":"@GMT-2026.03.01-00.00.00"},
              "2":{"GMT":"@GMT-2026.01.01-00.00.00"},"3":{"GMT":"@GMT-2026.02.01-00.00.00"}}}
        """#)
        let captures = try CaptureParser.parse(data)
        #expect(captures.map(\.token) == ["@GMT-2026.03.01-00.00.00", "@GMT-2026.02.01-00.00.00", "@GMT-2026.01.01-00.00.00"])
    }

    @Test func skipsMalformedTokens() throws {
        let data = json(#"""
        {"p":{"0":{"GMT":"@GMT-2026.13.01-00.00.00"},"1":{"GMT":"@GMT-2026.02.30-00.00.00"},
              "2":{"GMT":"GMT-2026.01.01-00.00.00"},"3":{"GMT":"@GMT-2026.01.01-25.00.00"},
              "4":{"GMT":"@GMT-2026.01.01-00.00.00 "},"5":{"GMT":"@GMT-2026.01.01-00.00.01"}}}
        """#)
        #expect(try CaptureParser.parse(data).map(\.token) == ["@GMT-2026.01.01-00.00.01"])
    }

    @Test func emptyResultsMeanNoCaptures() throws {
        #expect(try CaptureParser.parse(json("{}")).isEmpty)
        #expect(try CaptureParser.parse(json(#"{"p":{}}"#)).isEmpty)
        #expect(try CaptureParser.parse(json("{\n\n}")).isEmpty)
    }

    @Test func garbageIsAFailure() {
        #expect(throws: HistoryError.self) { try CaptureParser.parse(json("not json")) }
        #expect(throws: HistoryError.self) { try CaptureParser.parse(json("[1]")) }
    }
}

@Suite struct ShareResolverTests {
    @Test func localPathIsNotOnSMBShare() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("smb-history-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(throws: HistoryError.notOnSMBShare) { try ShareResolver.resolve(dir) }
        // A missing path resolves through its nearest existing ancestor.
        #expect(throws: HistoryError.notOnSMBShare) { try ShareResolver.resolve(dir.appendingPathComponent("a/b")) }
    }
}

/// Opt-in: set SMB_HISTORY_TEST_MOUNT to a mounted share root.
@Suite struct ShareLiveTests {
    static let mount = ProcessInfo.processInfo.environment["SMB_HISTORY_TEST_MOUNT"]

    @Test(.enabled(if: mount != nil)) func resolvesSubfolderAndMissingPath() throws {
        let root = URL(fileURLWithPath: Self.mount!, isDirectory: true)
        let atRoot = try ShareResolver.resolve(root)
        #expect(atRoot.relativePath == "")
        #expect(atRoot.share.remountURL.scheme == "smb")
        #expect(!atRoot.share.name.isEmpty)

        let sub = try #require(try FileManager.default.contentsOfDirectory(atPath: root.path).first {
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path, isDirectory: &isDir) && isDir.boolValue && !$0.hasPrefix(".")
        })
        let found = try ShareResolver.resolve(root.appendingPathComponent(sub).appendingPathComponent("not-there/deeper/"))
        #expect(found.relativePath == "\(sub)/not-there/deeper")
        #expect(found.share == atRoot.share)
    }

    @Test(.enabled(if: mount != nil)) func listsCapturesNewestFirst() async throws {
        let captures = try await CaptureLister.captures(for: URL(fileURLWithPath: Self.mount!, isDirectory: true))
        #expect(!captures.isEmpty)
        #expect(captures == captures.sorted { $0 > $1 })
    }

    @Test(.enabled(if: mount != nil)) func missingDirectoryIsDisconnected() async {
        let gone = URL(fileURLWithPath: Self.mount!).appendingPathComponent("smb-history-test-\(UUID().uuidString)")
        await #expect(throws: HistoryError.disconnected) { try await CaptureLister.captures(for: gone) }
    }
}

@Test func aDrivesServerIsNamedWithoutItsBonjourSuffix() {
    #expect(MountedShares.serverName("nas._smb._tcp.local") == "nas")
    #expect(MountedShares.serverName("nas.local") == "nas")
    #expect(MountedShares.serverName("files.example.com") == "files.example.com")
    #expect(MountedShares.serverName("192.0.2.10") == "192.0.2.10")
}
