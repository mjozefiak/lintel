import Foundation
import LintelTestSupport
import Testing

@testable import LintelConnectors

@Suite struct InvitationFolderTests {
    private let folder = TemporaryFolder()
    private let clock = TestClock()

    private func permissions(_ url: URL) throws -> Int {
        try #require(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int)
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    @Test func onlyTheUserCanReadAFile() async throws {
        let file = try await InvitationFolder(root: folder.url, clock: clock).write(Data("x".utf8))
        #expect(try permissions(file) == 0o600)
        #expect(try permissions(file.deletingLastPathComponent()) == 0o700)
        #expect(try permissions(folder.url) == 0o700)
    }

    @Test func anExistingFolderIsClosedToOthers() async throws {
        try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: folder.url.path)
        _ = try await InvitationFolder(root: folder.url, clock: clock).write(Data("x".utf8))
        #expect(try permissions(folder.url) == 0o700)
    }

    @Test func aLinkInThePlaceOfTheFolderIsRefused() async throws {
        let elsewhere = TemporaryFolder()
        try FileManager.default.createDirectory(at: elsewhere.url, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: folder.url.path, withDestinationPath: elsewhere.url.path)
        let invitations = InvitationFolder(root: folder.url, clock: clock)
        await #expect(throws: CocoaError.self) { try await invitations.write(Data("x".utf8)) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: elsewhere.url.path).isEmpty)
    }

    @Test func aFileIsDeletedAfterAnHour() async throws {
        let file = try await InvitationFolder(root: folder.url, clock: clock).write(Data("x".utf8))
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(3599))
        #expect(clock.sleeperCount == 1)
        #expect(exists(file))
        clock.advance(by: .seconds(1))
        await pollUntil("the folder is gone") { !exists(file.deletingLastPathComponent()) }
    }

    @Test func filesOfAnEarlierRunAreDeletedWhenTheirHourIsOver() async throws {
        let old = folder.url.appending(path: "old")
        let recent = folder.url.appending(path: "recent")
        let now = Date()
        for (url, age) in [(old, 7200.0), (recent, 600.0)] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try FileManager.default.setAttributes([.creationDate: now - age], ofItemAtPath: url.path)
        }
        await InvitationFolder(root: folder.url, clock: clock, now: { now }).resumeDeletions()
        await pollUntil("the old folder is gone") { !exists(old) }
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(2999))
        #expect(clock.sleeperCount == 1)
        #expect(exists(recent))
        clock.advance(by: .seconds(2))
        await pollUntil("the recent folder is gone") { !exists(recent) }
    }
}
