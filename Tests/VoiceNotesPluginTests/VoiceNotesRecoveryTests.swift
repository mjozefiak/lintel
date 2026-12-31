import Foundation
import GRDB
import LintelAudio
import LintelKit
import LintelPersistence
import Testing

@testable import VoiceNotesPlugin

@Suite(.timeLimit(.minutes(5))) struct VoiceNotesRecoveryTests {
    /// Records without ending, as a crash leaves it, and returns the note of the next launch.
    private func crashed(_ h: VoiceHarness, seconds: Int = 5) async throws -> UUID {
        let library = h.library()
        let (uuid, keys) = try await library.beginRecording(autoArrange: false)
        try h.writeAudio(uuid, keys: keys, seconds: seconds, closed: false)
        await library.close()
        return uuid
    }

    @Test func aCrashKeepsEverythingUpToTheLastAuthenticFrame() async throws {
        let h = try VoiceHarness()
        // 5 s written: two full frames of 2 s reached the disk.
        let uuid = try await crashed(h)
        let library = h.library()
        #expect(try await library.recover() == [uuid])
        let store = try await h.storeOf(library)
        let note = try #require(try store.note(uuid))
        #expect(note.state == .waiting && note.audioState == .kept && note.endReason == "recovered")
        #expect(note.durationMs == 4_000)
        #expect(try store.waitingForWords() == [uuid])
        #expect(try store.waveform(of: uuid) == nil, "no waveform is a normal state")
        #expect(try await library.recover() == [], "once")
    }

    @Test func aDamagedTailIsNotReadAndTheFileIsNotTouched() async throws {
        let h = try VoiceHarness()
        let uuid = try await crashed(h)
        let file = h.spool.file(for: uuid, track: .mic)
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(repeating: 7, count: 100))
        try handle.close()
        let before = try Data(contentsOf: file)

        let library = h.library()
        try await library.recover()
        #expect(try (await h.storeOf(library)).note(uuid)?.durationMs == 4_000)
        #expect(try Data(contentsOf: file) == before)
    }

    @Test func aRecoveredRecordingIsNeverDeletedAutomatically() async throws {
        let h = try VoiceHarness()
        let readable = try await crashed(h)
        // Nothing of this one can be read, and this one has no file at all.
        let garbage = try await crashed(h)
        try Data(repeating: 1, count: 40).write(to: h.spool.file(for: garbage, track: .mic))
        let empty = try await { () async throws -> UUID in
            let library = h.library()
            let (uuid, _) = try await library.beginRecording(autoArrange: false)
            await library.close()
            return uuid
        }()

        let library = h.library()
        #expect(Set(try await library.recover()) == [readable, garbage, empty])
        h.advance(365 * 24 * 3600)
        for uuid in [readable, garbage] { try h.age(SpoolStorage.name(of: uuid), seconds: 365 * 24 * 3600) }
        try await library.sweepFiles()

        #expect(h.hasAudio(readable) && h.hasAudio(garbage))
        let store = try await h.storeOf(library)
        #expect(try store.note(garbage)?.durationMs == 0)
        #expect(try store.note(empty)?.state == .waiting)
        #expect(try store.count("voice_removed") == 0)
    }

    @Test func aRunningRecordingIsLeftAlone() async throws {
        let h = try VoiceHarness()
        let library = h.library()
        let (uuid, keys) = try await library.beginRecording(autoArrange: false)
        try h.writeAudio(uuid, keys: keys, seconds: 3, closed: false)
        #expect(try await library.recover() == [])
        try await library.sweepFiles()
        #expect(try (await h.storeOf(library)).note(uuid)?.state == .recording)
        #expect(h.hasAudio(uuid))
    }

    // MARK: Folders without a row

    @Test func aFolderWithoutARowOrATombstoneIsSetAsideOnlyAfterAnHour() async throws {
        let h = try VoiceHarness()
        let library = h.library()
        let kept = try await h.record(library)
        try h.age(SpoolStorage.name(of: kept), seconds: 100_000)
        let young = try h.strayFolder(ageSeconds: 59 * 60)
        let old = try h.strayFolder(ageSeconds: 61 * 60)
        let other = h.spool.root.appending(path: "not-a-uuid", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)

        try await library.sweepFiles()

        #expect(h.hasAudio(kept) && h.hasAudio(young))
        #expect(!h.hasAudio(old))
        #expect(h.aside.entries().map(\.uuid) == [SpoolStorage.name(of: old)], "set aside, not deleted")
        #expect(FileManager.default.fileExists(atPath: other.path))
    }

    // MARK: The key

    @Test(arguments: [KeychainError.interactionNotAllowed, .accessDenied, .unexpected(status: -1)])
    func aKeychainThatCannotAnswerDeletesAndArchivesNothing(error: KeychainError) async throws {
        let h = try VoiceHarness()
        let first = h.library()
        let uuid = try await h.record(first)
        await first.close()
        let stray = try h.strayFolder(ageSeconds: 100_000)
        let database = try Data(contentsOf: first.databaseURL)
        let files = h.files()
        let writes = h.keychain.writes
        h.keychain.failReads(with: error)

        let library = h.library()
        await #expect(throws: (any Error).self) { try await library.recover() }
        await #expect(throws: (any Error).self) { try await library.sweepFiles() }
        await #expect(throws: (any Error).self) { try await library.remove(uuid) }
        await #expect(throws: (any Error).self) { try await library.beginRecording(autoArrange: false) }
        await #expect(throws: (any Error).self) { try await VoiceNoteSource(library: library).removedKeys([]) }

        #expect(try Data(contentsOf: library.databaseURL) == database)
        #expect(h.files() == files)
        #expect(h.hasAudio(uuid) && h.hasAudio(stray))
        #expect(h.keychain.writes == writes)
    }

    @Test func aKeychainThatCannotAnswerMovesNoAudioEvenWithoutADatabase() async throws {
        let h = try VoiceHarness()
        let first = h.library()
        let uuid = try await h.record(first)
        await first.close()
        try FileManager.default.removeItem(at: first.databaseURL)
        let files = h.files()
        h.keychain.failReads(with: .interactionNotAllowed)

        await #expect(throws: (any Error).self) { try await h.library().beginRecording(autoArrange: false) }

        #expect(h.files() == files)
        #expect(h.hasAudio(uuid))
    }

    @Test func aMissingKeyArchivesOnlyWhenARecordingStartsAndKeepsTheOldAudio() async throws {
        let h = try VoiceHarness()
        let first = h.library()
        let uuid = try await h.record(first)
        await first.close()
        h.keychain.loseItems()

        let library = h.library()
        await #expect(throws: VoiceNotesError.keyMissing) { try await library.sweepFiles() }
        await #expect(throws: VoiceNotesError.keyMissing) { try await library.recover() }
        #expect(h.keychain.itemNames.isEmpty && h.hasAudio(uuid), "maintenance never resets")

        _ = try await library.beginRecording(autoArrange: false)
        let stamp = EncryptedDatabaseOpener.stamp(h.now)
        #expect(h.files().contains("voicenotes.sqlite.unreadable-\(stamp)"))
        let old = h.directory.appending(path: "Spool.unreadable-\(stamp)")
            .appending(path: SpoolStorage.name(of: uuid)).appending(path: "mic.spool")
        #expect(FileManager.default.fileExists(atPath: old.path))
        // The new database knows nothing of the old notes and does not call them removed.
        #expect(try (await h.storeOf(library)).removed(among: [uuid]).isEmpty)
    }

    /// The archive of a lost key goes after 30 days, its audio with it; audio that was set aside never does.
    @Test func anArchiveOfALostKeyIsKeptForThirtyDays() async throws {
        let h = try VoiceHarness()
        let first = h.library()
        _ = try await h.record(first)
        await first.close()
        h.keychain.loseItems()
        let library = h.library()
        _ = try await library.beginRecording(autoArrange: false)
        let stamp = EncryptedDatabaseOpener.stamp(h.now)
        let archived = ["voicenotes.sqlite.unreadable-\(stamp)", "Spool.unreadable-\(stamp)"]
        let aside = "Spool.orphaned-\(stamp)"
        try FileManager.default.createDirectory(
            at: h.directory.appending(path: aside), withIntermediateDirectories: false)

        h.advance(29 * 24 * 3600)
        await library.purgeOldArchives()
        #expect(h.files().isSuperset(of: archived + [aside]))

        h.advance(2 * 24 * 3600)
        await library.purgeOldArchives()
        #expect(h.files().isDisjoint(with: archived))
        #expect(h.files().contains(aside))
    }

    @Test func audioWithoutADatabaseIsSetAsideNeverSwept() async throws {
        let h = try VoiceHarness()
        let first = h.library()
        let uuid = try await h.record(first)
        await first.close()
        try FileManager.default.removeItem(at: first.databaseURL)

        let library = h.library()
        try await library.sweepFiles()
        #expect(h.hasAudio(uuid), "without a database nothing is swept")
        _ = try await library.beginRecording(autoArrange: false)
        h.advance(100_000)
        try await library.sweepFiles()
        let aside = try #require(h.files().first { $0.hasPrefix("Spool.orphaned-") })
        let old = h.directory.appending(path: aside)
            .appending(path: SpoolStorage.name(of: uuid)).appending(path: "mic.spool")
        #expect(FileManager.default.fileExists(atPath: old.path))
    }

    @Test func anEmptyDatabaseFileIsNoDatabaseAndItsAudioIsSetAside() async throws {
        let h = try VoiceHarness()
        let first = h.library()
        let uuid = try await h.record(first)
        await first.close()
        try Data().write(to: first.databaseURL)
        try h.age(SpoolStorage.name(of: uuid), seconds: 7_200)

        let library = h.library()
        try await library.recover()
        try await library.sweepFiles()
        #expect(h.hasAudio(uuid), "nothing is swept")

        _ = try await library.beginRecording(autoArrange: false)
        h.advance(100_000)
        try await library.sweepFiles()
        let aside = try #require(h.files().first { $0.hasPrefix("Spool.orphaned-") })
        let old = h.directory.appending(path: aside)
            .appending(path: SpoolStorage.name(of: uuid)).appending(path: "mic.spool")
        #expect(FileManager.default.fileExists(atPath: old.path))
    }

    /// An empty file and a lost key: the audio is set aside for good, not archived for thirty days with the file.
    @Test func anEmptyDatabaseFileWithALostKeyKeepsTheAudioForGood() async throws {
        let h = try VoiceHarness()
        let first = h.library()
        _ = try await h.record(first)
        await first.close()
        try Data().write(to: first.databaseURL)
        h.keychain.loseItems()

        _ = try await h.library().beginRecording(autoArrange: false)

        #expect(h.files().contains { $0.hasPrefix("Spool.orphaned-") })
        #expect(!h.files().contains { $0.hasPrefix("Spool.unreadable-") })
    }

    /// A database file that cannot be examined is "unknown", never "there is none": nothing is moved and no note
    /// is reported absent, which would turn the user's edits in Notes into copies of removed recordings.
    @Test func aDatabaseThatCannotBeExaminedIsUnknown() async throws {
        let h = try VoiceHarness()
        let first = h.library()
        let uuid = try await h.record(first)
        await first.close()
        let library = h.library()
        let source = VoiceNoteSource(library: library)
        let key = NoteKey(pluginID: "voicenotes", id: VoiceNotesStore.name(uuid))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: h.directory.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: h.directory.path) }

        #expect(library.databaseExists)
        await #expect(throws: (any Error).self) { try await source.exists([key]) }
        await #expect(throws: (any Error).self) { try await source.removedKeys([key]) }
        await #expect(throws: (any Error).self) { try await library.beginRecording(autoArrange: false) }

        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: h.directory.path)
        #expect(h.hasAudio(uuid))
        #expect(!h.files().contains { $0.hasPrefix("Spool.") })
        #expect(try await source.exists([key]) == [key])
    }

    @Test func readingCreatesNoKeyAndNoFile() async throws {
        let h = try VoiceHarness()
        let library = h.library()
        let source = VoiceNoteSource(library: library)
        #expect(try await source.list(matching: nil, after: nil, limit: 10).items.isEmpty)
        let key = NoteKey(pluginID: "voicenotes", id: VoiceNotesStore.name(UUID()))
        // Without a database no note exists, as the list says, and nothing is recorded as removed.
        #expect(try await source.exists([key]).isEmpty)
        #expect(try await source.content(for: key) == nil)
        #expect(try await source.removedKeys([key]).isEmpty)
        // Switched off, the source says nothing.
        await library.close()
        await #expect(throws: VoiceNotesError.closed) { try await source.exists([key]) }
        await #expect(throws: VoiceNotesError.closed) { try await source.removedKeys([key]) }
        await library.activate()
        try await library.recover()
        try await library.sweepFiles()
        #expect(h.files().isEmpty)
        #expect(h.keychain.reads == 0 && h.keychain.writes == 0)
    }

    @Test func theSourceAnswersForItsNotesOnly() async throws {
        let h = try VoiceHarness()
        let library = h.library()
        let kept = try await h.record(library)
        let removed = try await h.record(library)
        let source = VoiceNoteSource(library: library)
        try await source.delete(NoteKey(pluginID: "voicenotes", id: VoiceNotesStore.name(removed)))
        let keys = [kept, removed, UUID()].map { NoteKey(pluginID: "voicenotes", id: VoiceNotesStore.name($0)) }
        let foreign = NoteKey(pluginID: "meetings", id: VoiceNotesStore.name(removed))

        #expect(try await source.exists(keys + [foreign]) == [keys[0]])
        #expect(try await source.removedKeys(keys + [foreign]) == [keys[1]])
        let content = try #require(try await source.content(for: keys[0]))
        #expect(content.summary.kind == .voice && content.summary.state == .ready)
        #expect(content.layers.map(\.isEditable) == [false])
        #expect(try await source.content(for: keys[1]) == nil)
        #expect(source.actions(for: keys[0]).isEmpty)
    }
}
