import Foundation
import GRDB
import LintelKit
import Testing

@testable import VoiceNotesPlugin

@Suite(.timeLimit(.minutes(1))) struct VoiceNotesRemovalTests {
    private func key(_ uuid: UUID) -> NoteKey {
        NoteKey(pluginID: "voicenotes", id: VoiceNotesStore.name(uuid))
    }

    @Test func removingANoteDeletesEverythingAndLeavesOnlyATombstone() async throws {
        let h = try VoiceHarness()
        let library = h.library()
        let uuid = try await h.record(library)
        let other = try await h.record(library, text: "Zostaje.")
        let store = try await h.storeOf(library)
        try store.addVersionAndJob(of: uuid)

        try await library.remove(uuid)

        #expect(try store.note(uuid) == nil)
        for table in ["voice_note", "voice_waveform"] { #expect(try store.count(table) == 1) }
        for table in ["voice_version", "voice_job"] { #expect(try store.count(table) == 0) }
        #expect(try store.sentences(of: other).count == 1)
        #expect(try store.count("voice_sentence") == 1)
        #expect(try store.notes(match: VoiceFullText.match("mleko"), limit: 10).total == 0)
        #expect(try store.removed(among: [uuid, other]) == [uuid])
        #expect(!h.hasAudio(uuid) && h.hasAudio(other))
    }

    /// Step 1 is one transaction: when it fails, nothing is gone, the audio included.
    @Test func aRemovalThatFailsInTheDatabaseChangesNothing() async throws {
        let h = try VoiceHarness()
        let library = h.library()
        let uuid = try await h.record(library)
        let store = try await h.storeOf(library)
        try store.write { db in
            try db.execute(
                sql: "CREATE TRIGGER stop BEFORE INSERT ON voice_removed BEGIN SELECT RAISE(ABORT, 'full'); END")
        }
        await #expect(throws: (any Error).self) { try await library.remove(uuid) }
        #expect(try store.note(uuid) != nil)
        #expect(try store.sentences(of: uuid).count == 1)
        #expect(try store.waveform(of: uuid) != nil)
        #expect(h.hasAudio(uuid))
    }

    /// The app dies after the transaction, before the file is deleted: the next start finishes it.
    @Test func aCrashBeforeTheFileIsDeletedIsFinishedByTheNextSweep() async throws {
        let h = try VoiceHarness()
        let first = h.library()
        let uuid = try await h.record(first)
        try (try await h.storeOf(first)).remove([uuid], at: h.now)
        await first.close()
        #expect(h.hasAudio(uuid))

        let library = h.library()
        try await library.sweepFiles()
        #expect(!h.hasAudio(uuid))
        #expect(try await VoiceNoteSource(library: library).removedKeys([key(uuid)]) == [key(uuid)])
    }

    @Test func aFileThatCannotBeDeletedIsTriedAgain() async throws {
        let h = try VoiceHarness()
        let library = h.library()
        let uuid = try await h.record(library)
        let root = h.spool.root.path
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root)
        try await library.remove(uuid)
        #expect(try (await h.storeOf(library)).note(uuid) == nil)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root)
        #expect(FileManager.default.fileExists(atPath: h.spool.directory(for: uuid).path))
        try await library.sweepFiles()
        #expect(!FileManager.default.fileExists(atPath: h.spool.directory(for: uuid).path))
    }

    @Test func deletingTheAudioKeepsTheNoteAndItsWordsAndDropsTheWaveform() async throws {
        let h = try VoiceHarness()
        let library = h.library()
        let uuid = try await h.record(library)

        try await library.removeAudio(uuid)

        let store = try await h.storeOf(library)
        let note = try #require(try store.note(uuid))
        #expect(note.audioState == .deleted && note.audioDeletedAt == h.now && note.state == .ready)
        #expect(try store.sentences(of: uuid).count == 1)
        #expect(try store.waveform(of: uuid) == nil)
        #expect(try store.count("voice_waveform") == 0)
        #expect(!h.hasAudio(uuid))
        #expect(try store.removed(among: [uuid]).isEmpty, "not a removed note")
        // A late write from a recorder does not bring a waveform back.
        #expect(try store.saveWaveform(VoiceWaveform(peaks: Data([1])), of: uuid) == false)
        #expect(try store.count("voice_waveform") == 0)
    }

    @Test func aCrashBetweenTheAudioTransactionAndTheFileLosesNoWordsAndKeepsNoWaveform() async throws {
        let h = try VoiceHarness()
        let first = h.library()
        let uuid = try await h.record(first)
        try (try await h.storeOf(first)).removeAudio([uuid], at: h.now)
        await first.close()

        let library = h.library()
        let store = try await h.storeOf(library)
        #expect(h.hasAudio(uuid))
        #expect(try store.waveform(of: uuid) == nil)
        try await library.sweepFiles()
        #expect(!h.hasAudio(uuid))
        #expect(try store.sentences(of: uuid).count == 1)
    }

    /// Retention (a later step) deletes by age through the same operation: kept audio only, never a running one.
    @Test func audioRemovalTakesOnlyKeptAudio() async throws {
        let h = try VoiceHarness()
        let library = h.library()
        let kept = try await h.record(library)
        let (running, keys) = try await library.beginRecording(autoArrange: false)
        try h.writeAudio(running, keys: keys, seconds: 2, closed: false)
        let store = try await h.storeOf(library)

        #expect(try store.removeAudio([kept, running, UUID()], at: h.now) == [kept])
        #expect(try store.note(running)?.audioState == .recording)
        await #expect(throws: NoteSourceError.busy) { try await library.removeAudio(running) }
        await #expect(throws: NoteSourceError.busy) { try await library.remove(running) }
        #expect(h.hasAudio(running))
    }

    /// The waveform goes with the audio whatever statement marks it deleted.
    @Test func theDatabaseItselfDropsTheWaveformWithTheAudio() async throws {
        let h = try VoiceHarness()
        let library = h.library()
        _ = try await h.record(library)
        let store = try await h.storeOf(library)
        try store.write { db in try db.execute(sql: "UPDATE voice_note SET audio_state = 'deleted'") }
        #expect(try store.count("voice_waveform") == 0)
    }

    @Test func aDiscardedRecordingIsNeitherRecoveredNorSentToRecognition() async throws {
        let h = try VoiceHarness()
        let library = h.library()
        let (uuid, keys) = try await library.beginRecording(autoArrange: true)
        try h.writeAudio(uuid, keys: keys, seconds: 3, closed: false)

        try await library.discard(uuid)

        let relaunched = h.library()
        #expect(try await relaunched.recover() == [])
        let store = try await h.storeOf(relaunched)
        #expect(try store.waitingForWords().isEmpty)
        #expect(try store.note(uuid) == nil)
        #expect(try store.removed(among: [uuid]) == [uuid])
        #expect(!h.hasAudio(uuid))
    }
}
