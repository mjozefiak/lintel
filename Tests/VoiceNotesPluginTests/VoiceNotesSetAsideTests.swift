import Foundation
import GRDB
import LintelAudio
import Testing

@testable import VoiceNotesPlugin

/// Audio folders with neither a row nor a tombstone: aside for thirty days, then deleted (owner decision
/// 2026-12-23).
@Suite struct VoiceNotesSetAsideTests {
    private let day: TimeInterval = 24 * 60 * 60

    /// A harness with one note (so there is a database) and one stray folder, `age` seconds without a write.
    private func setUp(age: TimeInterval = 10 * 24 * 60 * 60) async throws -> (
        h: VoiceHarness, library: VoiceNotesLibrary, stray: String
    ) {
        let h = try VoiceHarness()
        let library = h.library()
        _ = try await h.record(library)
        let stray = SpoolStorage.name(of: try h.strayFolder(ageSeconds: age))
        return (h, library, stray)
    }

    private func audio(_ h: VoiceHarness, _ entry: SetAsideAudio.Entry) -> Bool {
        FileManager.default.fileExists(atPath: h.aside.root.appending(path: "\(entry.folder)/mic.spool").path)
    }

    @Test func aStrayFolderIsSetAsideAsItIsAndDeletedOnlyAfterThirtyDays() async throws {
        let (h, library, stray) = try await setUp()

        try await library.sweepFiles()

        let entry = try #require(h.aside.entries().first)
        #expect(entry.uuid == stray && entry.setAsideAt == h.now)
        #expect(h.spool.spoolFolderNames().count == 1, "the note's folder only")
        let file = h.aside.root.appending(path: "\(entry.folder)/mic.spool")
        #expect(try Data(contentsOf: file) == Data([1, 2, 3]), "not decrypted, not rewritten")
        #expect(h.files().contains(SetAsideAudio.folderName), "inside the plugin's folder, which Erase Data removes")
        let mode = try FileManager.default.attributesOfItem(atPath: h.aside.root.path)[.posixPermissions] as? Int
        #expect(mode == 0o700)

        h.advance(29 * day)
        try await library.sweepFiles()
        #expect(audio(h, entry), "29 days, whatever the dates of the files")

        h.advance(2 * day)
        try await library.sweepFiles()
        #expect(h.aside.entries().isEmpty, "31 days")
    }

    @Test func aClockThatWentBackOrADateThatCannotBeReadDeletesNothing() async throws {
        let (h, library, stray) = try await setUp()
        try await library.sweepFiles()
        let dated = try #require(h.aside.entries().first)
        // A date in the future, no date, and one that is not a number.
        let others = ["~\(Int64(h.now.timeIntervalSince1970) + 90 * 86_400)", "", "~soon"].map { suffix in
            SpoolStorage.name(of: UUID()) + suffix
        }
        for name in others {
            let folder = h.aside.root.appending(path: name, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data([9]).write(to: folder.appending(path: "mic.spool"))
        }

        h.advance(-400 * day)
        try await library.sweepFiles()
        #expect(h.aside.entries().count == 4, "the clock went back")

        h.advance(460 * day)
        try await library.sweepFiles()
        #expect(Set(h.aside.entries().map(\.folder)) == Set(others), "only the dated, expired one went")
        #expect(dated.uuid == stray)
    }

    @Test func aRemovedNoteIsDeletedAtOnceAndNeverSetAside() async throws {
        let (h, library, stray) = try await setUp()
        let store = try await h.storeOf(library)
        try store.write { db in
            try db.execute(sql: "INSERT INTO voice_removed (uuid, removed_at) VALUES (?, 1)", arguments: [stray])
        }

        try await library.sweepFiles()

        #expect(h.aside.entries().isEmpty)
        #expect(h.spool.spoolFolderNames().count == 1)

        // Set aside first, removed afterwards: deleted without waiting.
        let later = SpoolStorage.name(of: try h.strayFolder(ageSeconds: 7_200))
        try await library.sweepFiles()
        #expect(h.aside.entries().map(\.uuid) == [later])
        try store.write { db in
            try db.execute(sql: "INSERT INTO voice_removed (uuid, removed_at) VALUES (?, 1)", arguments: [later])
        }
        try await library.sweepFiles()
        #expect(h.aside.entries().isEmpty)
    }

    @Test func aRunningRecordingIsNeverSetAside() async throws {
        let h = try VoiceHarness()
        let library = h.library()
        let (uuid, keys) = try await library.beginRecording(autoArrange: false)
        try h.writeAudio(uuid, keys: keys, seconds: 1, closed: false)
        try h.age(SpoolStorage.name(of: uuid), seconds: 100 * day)
        // Even without its row.
        let store = try await h.storeOf(library)
        try store.write { db in try db.execute(sql: "DELETE FROM voice_note") }

        try await library.sweepFiles()

        #expect(h.hasAudio(uuid))
        #expect(h.aside.entries().isEmpty)
    }

    @Test func aMoveThatFailsLosesNothingAndIsDoneByALaterPass() async throws {
        let (h, library, stray) = try await setUp()
        // A file where the folder belongs: nothing can be moved in.
        try Data([0]).write(to: h.directory.appending(path: SetAsideAudio.folderName))

        try await library.sweepFiles()
        #expect(h.spool.spoolFolderNames().contains(stray))

        try FileManager.default.removeItem(at: h.directory.appending(path: SetAsideAudio.folderName))
        try await library.sweepFiles()
        #expect(h.aside.entries().map(\.uuid) == [stray])
    }

    @Test func twoFoldersOfOneRecordingAreBothKept() async throws {
        let (h, library, stray) = try await setUp()
        try await library.sweepFiles()
        try h.strayFolder(try #require(UUID(uuidString: stray)), ageSeconds: 7_200)

        try await library.sweepFiles()

        let entries = h.aside.entries()
        #expect(entries.map(\.uuid) == [stray, stray])
        #expect(entries.allSatisfy { audio(h, $0) })
        #expect(entries.allSatisfy { $0.setAsideAt == h.now })
    }

    @Test func aRecordingTheDatabaseKnowsAgainGoesBack() async throws {
        let (h, library, stray) = try await setUp()
        let uuid = try #require(UUID(uuidString: stray))
        try await library.sweepFiles()
        let store = try await h.storeOf(library)
        try store.beginRecording(uuid, createdAt: h.now, autoArrange: false)
        try store.endRecording(uuid, durationMs: 1, reason: .stopped)

        h.advance(40 * day)
        try await library.sweepFiles()

        #expect(h.hasAudio(uuid))
        #expect(h.aside.entries().isEmpty)
    }

    @Test func nothingAsideIsTouchedWhileTheDatabaseCannotSayWhatItKnows() async throws {
        let (h, library, _) = try await setUp()
        try await library.sweepFiles()
        let entry = try #require(h.aside.entries().first)
        await library.close()
        h.advance(40 * day)

        h.keychain.failReads(with: .interactionNotAllowed)
        await #expect(throws: (any Error).self) { try await h.library().sweepFiles() }
        h.keychain.failReads(with: nil)
        let database = h.library().databaseURL
        let bytes = try Data(contentsOf: database)
        try FileManager.default.removeItem(at: database)
        try await h.library().sweepFiles()
        #expect(audio(h, entry), "no database")

        try bytes.write(to: database)
        h.keychain.loseItems()
        await #expect(throws: (any Error).self) { try await h.library().sweepFiles() }
        #expect(audio(h, entry), "no key")
    }
}
