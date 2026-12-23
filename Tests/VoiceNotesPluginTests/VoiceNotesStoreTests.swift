import Foundation
import GRDB
import LintelKit
import LintelPersistence
import Testing

@testable import VoiceNotesPlugin

@Suite(.timeLimit(.minutes(1))) struct VoiceNotesStoreTests {
    @Test func theRowIsThereBeforeTheFirstFrameAndTheFilesArePrivate() async throws {
        let h = try VoiceHarness()
        let library = h.library()
        let (uuid, _) = try await library.beginRecording(autoArrange: true)
        let store = try await h.storeOf(library)
        let note = try #require(try store.note(uuid))
        #expect(note.state == .recording && note.audioState == .recording && note.autoArrange)
        #expect(!h.hasAudio(uuid))
        #expect(h.keychain.itemNames == ["com.lintelapp.voicenotes/master-key"])
        let mode =
            try FileManager.default.attributesOfItem(atPath: library.databaseURL.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        // Encrypted: not a plain SQLite file.
        #expect(try Data(contentsOf: library.databaseURL).prefix(15) != Data("SQLite format 3".utf8))
    }

    @Test func wordsWaveformAndTitleComeBack() async throws {
        let h = try VoiceHarness()
        let library = h.library()
        let uuid = try await h.record(library, text: "Trzeba kupić mleko. I jeszcze chleb oraz masło.")
        let store = try await h.storeOf(library)
        let note = try #require(try store.note(uuid))
        #expect(note.title == "Trzeba kupić mleko. I jeszcze chleb")
        #expect(note.state == .ready && note.audioState == .kept && note.durationMs == 3_000)
        #expect(note.language == "pl" && note.endReason == "stopped" && note.transcriptRevision == 1)
        let sentences = try store.sentences(of: uuid)
        #expect(sentences.map(\.sentence) == h.sentences("Trzeba kupić mleko. I jeszcze chleb oraz masło."))
        #expect(try store.waveform(of: uuid) == VoiceWaveform(peaks: Data([0, 128, 255]), format: 1, bucketMs: 100))
    }

    @Test func aNewRecognitionKeepsTheOldSentencesAndNeverReusesAnID() async throws {
        let h = try VoiceHarness()
        let library = h.library()
        let uuid = try await h.record(library, text: "Raz. Dwa.")
        let store = try await h.storeOf(library)
        let first = try store.sentences(of: uuid).map(\.id)

        try store.saveTranscript(h.sentences("Trzy. Cztery."), of: uuid, language: "pl", speechModel: "other")
        #expect(try store.sentences(of: uuid).map(\.sentence.text) == ["Trzy.", "Cztery."])
        #expect(try store.sentences(of: uuid, revision: 1).map(\.id) == first)
        let second = try store.sentences(of: uuid).map(\.id)
        try store.remove([uuid], at: h.now)
        let next = try await h.record(library, text: "Pięć.")
        #expect(try store.sentences(of: next).map(\.id).allSatisfy { $0 > second.max() ?? 0 })
    }

    @Test func aRecognitionWithNoWordsNeverReplacesWords() async throws {
        let h = try VoiceHarness()
        let library = h.library()
        let (silent, _) = try await library.beginRecording(autoArrange: false)
        try await library.endRecording(silent, durationMs: 60_000, reason: .stopped)
        let store = try await h.storeOf(library)
        try store.saveTranscript([], of: silent, language: nil, speechModel: "test")
        #expect(try store.note(silent)?.state == .noWords)

        let spoken = try await h.record(library, text: "Słowa.")
        try store.saveTranscript([], of: spoken, language: nil, speechModel: "test")
        #expect(try store.note(spoken)?.state == .ready)
        #expect(try store.sentences(of: spoken).map(\.sentence.text) == ["Słowa."])
    }

    @Test func aTitleOfTheUserStays() async throws {
        let h = try VoiceHarness()
        let library = h.library()
        let uuid = try await h.record(library)
        let store = try await h.storeOf(library)
        try store.write { db in try db.execute(sql: "UPDATE voice_note SET title = 'Moje', title_by_user = 1") }
        try store.saveTranscript(h.sentences("Zupełnie inne słowa."), of: uuid, language: "pl", speechModel: nil)
        #expect(try store.note(uuid)?.title == "Moje")
    }

    @Test func searchFoldsPolishLettersAndPagesAreNewestFirst() async throws {
        let h = try VoiceHarness()
        let library = h.library()
        let first = try await h.record(library, text: "Zażółć gęślą jaźń.")
        h.advance(60)
        let second = try await h.record(library, text: "Faktura dla Łukasza.")
        h.advance(60)
        let third = try await h.record(library, text: "Mleko.")
        let store = try await h.storeOf(library)

        #expect(try store.notes(limit: 10).notes.map(\.uuid) == [third, second, first])
        #expect(try store.notes(match: VoiceFullText.match("zazolc gesla"), limit: 10).notes.map(\.uuid) == [first])
        #expect(try store.notes(match: VoiceFullText.match("łukasz"), limit: 10).notes.map(\.uuid) == [second])
        #expect(try store.notes(match: VoiceFullText.match("lukasz"), limit: 10).total == 1)
        #expect(VoiceFullText.match("  .\"* ") == nil)

        let source = VoiceNoteSource(library: library)
        let page = try await source.list(matching: nil, after: nil, limit: 2)
        #expect(page.items.map(\.id.id) == [third, second].map(VoiceNotesStore.name))
        #expect(page.total == 3)
        let rest = try await source.list(matching: nil, after: page.next, limit: 2)
        #expect(rest.items.map(\.id.id) == [VoiceNotesStore.name(first)])
        #expect(rest.next == nil)
    }

    @Test func aDatabaseOfANewerLintelIsReadOnly() async throws {
        let h = try VoiceHarness()
        let first = h.library()
        let uuid = try await h.record(first)
        let store = try await h.storeOf(first)
        try store.write { db in
            try db.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES ('v9-from-the-future')")
        }
        // A note the newer build removed, with its file still there, and a folder this build does not know.
        try store.write { db in
            try db.execute(
                sql: "INSERT INTO voice_removed (uuid, removed_at) VALUES (?, 1)",
                arguments: [VoiceNotesStore.name(UUID())])
        }
        await first.close()
        let stray = try h.strayFolder(ageSeconds: 100_000)

        let library = h.library()
        let opened = try await h.storeOf(library)
        #expect(opened.hasNewerSchema)
        #expect(try opened.note(uuid) != nil)
        #expect(throws: VoiceNotesError.newerSchema) { try opened.remove([uuid], at: h.now) }
        await #expect(throws: VoiceNotesError.newerSchema) { try await library.remove(uuid) }
        await #expect(throws: VoiceNotesError.newerSchema) { try await library.removeAudio(uuid) }
        await #expect(throws: VoiceNotesError.newerSchema) { try await library.beginRecording(autoArrange: false) }
        try await library.recover()
        try await library.sweepFiles()
        #expect(h.hasAudio(uuid) && h.hasAudio(stray))
        #expect(h.aside.entries().isEmpty, "nothing is set aside either")
    }
}
