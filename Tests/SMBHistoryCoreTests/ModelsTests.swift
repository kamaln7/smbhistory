import Foundation
import Testing
@testable import SMBHistoryCore

@Test func shareNameAndServerComeFromRemountURL() {
    let share = Share(mountURL: URL(fileURLWithPath: "/mnt/example"), remountURL: URL(string: "smb://user@files.example/media")!)
    #expect(share.server == "files.example")
    #expect(share.name == "media")
}

@Test func capturesOrderByDate() {
    let older = Capture(token: "@GMT-2026.01.01-00.00.00", date: Date(timeIntervalSince1970: 100))
    let newer = Capture(token: "@GMT-2026.01.02-00.00.00", date: Date(timeIntervalSince1970: 200))
    #expect(older < newer)
}
