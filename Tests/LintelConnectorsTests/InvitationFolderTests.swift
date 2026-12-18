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

    /// A folder under `root` with the given files, made `age` seconds before `now`. As `write` leaves it, unless the
    /// test says otherwise.
    private func earlier(
        _ name: String = UUID().uuidString, files: [String] = [InvitationFolder.fileName], in root: URL? = nil,
        age: TimeInterval, now: Date
    ) throws -> URL {
        let url = (root ?? folder.url).appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        for file in files { try Data("x".utf8).write(to: url.appending(path: file)) }
        try FileManager.default.setAttributes([.creationDate: now - age], ofItemAtPath: url.path)
        return url
    }

    @Test func filesOfAnEarlierRunAreDeletedWhenTheirHourIsOver() async throws {
        let now = Date()
        let old = try earlier(age: 7200, now: now)
        let recent = try earlier(age: 600, now: now)
        await InvitationFolder(root: folder.url, clock: clock, now: { now }).resumeDeletions()
        #expect(!exists(old), "an overdue file does not wait")
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(2999))
        #expect(clock.sleeperCount == 1)
        #expect(exists(recent.appending(path: InvitationFolder.fileName)))
        clock.advance(by: .seconds(2))
        await pollUntil("the recent folder is gone") { !exists(recent) }
    }

    /// Browsing the temporary folder in Finder leaves a `.DS_Store`; it must not keep the invitation for good.
    @Test func afterARestartTheInvitationGoesWhateverLiesBesideIt() async throws {
        let now = Date()
        let file = InvitationFolder.fileName
        let overdue = try earlier(files: [file, ".DS_Store"], age: 7200, now: now)
        let recent = try earlier(files: [file, "report.pdf"], age: 600, now: now)
        await InvitationFolder(root: folder.url, clock: clock, now: { now }).resumeDeletions()
        #expect(!exists(overdue.appending(path: file)))
        #expect(exists(overdue.appending(path: ".DS_Store")))
        await clock.waitForSleepers(1)
        #expect(exists(recent.appending(path: file)))
        clock.advance(by: .seconds(3000))
        await pollUntil("the recent invitation is gone") { !exists(recent.appending(path: file)) }
        #expect(exists(recent.appending(path: "report.pdf")))
    }

    /// Every folder here is long overdue, and an overdue invitation of Lintel's is removed before `resumeDeletions`
    /// returns.
    @Test func whatLintelDidNotMakeSurvivesTheCleanup() async throws {
        let now = Date()
        let file = InvitationFolder.fileName
        let own = try earlier(age: 7200, now: now)
        var foreign = [
            try earlier(files: ["report.pdf"], age: 7200, now: now),
            // Lintel writes the name in small letters.
            try earlier(files: ["Invite.ics"], age: 7200, now: now),
            try earlier(files: [], age: 7200, now: now),
            try earlier("notes", age: 7200, now: now),
            try earlier("old", files: ["report.pdf"], age: 7200, now: now),
            // Lintel writes a UUID in capitals.
            try earlier(UUID().uuidString.lowercased(), age: 7200, now: now),
        ]
        let directory = try earlier(files: [], age: 7200, now: now)
        try FileManager.default.createDirectory(at: directory.appending(path: file), withIntermediateDirectories: false)
        let elsewhere = TemporaryFolder()
        let target = try earlier(in: elsewhere.url, age: 7200, now: now)
        let link = folder.url.appending(path: UUID().uuidString)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let linkedFile = try earlier(files: [], age: 7200, now: now)
        try FileManager.default.createSymbolicLink(
            at: linkedFile.appending(path: file), withDestinationURL: target.appending(path: file))
        foreign += [directory, directory.appending(path: file), target.appending(path: file), link, linkedFile]
        let loose = folder.url.appending(path: UUID().uuidString)
        try Data("x".utf8).write(to: loose)
        foreign.append(loose)
        let contents = try FileManager.default.subpathsOfDirectory(atPath: folder.url.path).sorted()

        await InvitationFolder(root: folder.url, clock: clock, now: { now }).resumeDeletions()

        #expect(!exists(own), "the cleanup did run")
        for url in foreign { #expect(exists(url), "\(url.lastPathComponent)") }
        let left = try FileManager.default.subpathsOfDirectory(atPath: folder.url.path).sorted()
        #expect(left == contents.filter { !$0.hasPrefix(own.lastPathComponent) })
        #expect(clock.sleeperCount == 0, "nothing of it is due later either")
    }

    @Test func theCleanupDoesNotFollowALinkInThePlaceOfTheFolder() async throws {
        let now = Date()
        let elsewhere = TemporaryFolder()
        let target = try earlier(in: elsewhere.url, age: 7200, now: now)
        try FileManager.default.createSymbolicLink(at: folder.url, withDestinationURL: elsewhere.url)
        await InvitationFolder(root: folder.url, clock: clock, now: { now }).resumeDeletions()
        #expect(exists(target.appending(path: InvitationFolder.fileName)))
    }

    /// What appears in a folder after it was written is not Lintel's: the invitation goes, the rest stays.
    @Test func aDeletionTakesOnlyTheInvitation() async throws {
        let invitations = InvitationFolder(root: folder.url, clock: clock)
        let file = try await invitations.write(Data("x".utf8))
        let other = file.deletingLastPathComponent().appending(path: "report.pdf")
        try Data("y".utf8).write(to: other)
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(3600))
        await pollUntil("the invitation is gone") { !exists(file) }
        #expect(exists(other))
    }
}
