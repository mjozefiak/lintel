import Foundation
import LintelAudio
import LintelKit
import LintelTestSupport
import Testing

@testable import VoiceNotesPlugin

private func key(_ uuid: UUID) -> NoteKey { NoteKey(pluginID: "voicenotes", id: VoiceNotesStore.name(uuid)) }

/// What Notes is told about a note without words, and "Try Again".
@MainActor
@Suite(.timeLimit(.minutes(5))) struct VoiceRetryTests {
    private func source(_ rig: VoiceRig) throws -> VoiceNoteSource {
        try #require(rig.plugin.noteSources.first as? VoiceNoteSource)
    }

    private func summary(_ rig: VoiceRig, _ uuid: UUID) async throws -> NoteSummary {
        try #require(try await source(rig).content(for: key(uuid))?.summary)
    }

    private func words(_ rig: VoiceRig, _ uuid: UUID) async throws -> [String] {
        try (await rig.h.storeOf(rig.plugin.library)).sentences(of: uuid).map(\.sentence.text)
    }

    /// Records two seconds and lets the recognition run.
    private func record(_ rig: VoiceRig) async throws -> UUID {
        let uuid = try await rig.record()
        await rig.push(seconds: 2)
        await rig.recorder.stop()
        await rig.plugin.transcriber.drain()
        return uuid
    }

    /// A finished recording of `seconds` without going through the microphone, not handed to the transcriber.
    private func saved(_ rig: VoiceRig, seconds: Int = 2) async throws -> UUID {
        let library = rig.plugin.library
        let (uuid, keys) = try await library.beginRecording(autoArrange: false)
        // Loud enough for the fake detector to hear speech.
        try rig.h.writeAudio(uuid, keys: keys, seconds: seconds, closed: true, sample: 16_000)
        try await library.endRecording(uuid, durationMs: seconds * 1_000, reason: .stopped)
        return uuid
    }

    enum Trouble: CaseIterable, Sendable {
        case noModel, detector, decoding
    }

    /// Every wait says why and offers "Try Again", which makes the words from the same recording.
    @Test(arguments: Trouble.allCases)
    func aWaitingNoteSaysWhyAndCanBeTriedAgain(trouble: Trouble) async throws {
        let rig = try VoiceRig()
        switch trouble {
        case .noModel: rig.fakes.installModel(false)
        case .detector: rig.fakes.failDetector(FakeSpeechEngine.Failure())
        case .decoding: rig.fakes.engine.failNext(1)
        }
        let uuid = try await saved(rig)
        await rig.plugin.transcriber.enqueue(uuid)
        await rig.plugin.transcriber.drain()

        let waiting = try await summary(rig, uuid)
        let notice = try #require(waiting.notice)
        #expect(waiting.state == (trouble == .noModel ? .needsModel : .failed))
        #expect(notice.canRetry && notice.offersModels == (trouble == .noModel))
        let listed = try await source(rig).list(matching: nil, after: nil, limit: 5).items.first
        #expect(listed == waiting)

        rig.fakes.installModel(true)
        rig.fakes.failDetector(nil)
        try await source(rig).recognizeAgain(key(uuid))
        await rig.plugin.transcriber.drain()

        let done = try await summary(rig, uuid)
        #expect(done.state == .ready && done.notice == nil)
        #expect(try await words(rig, uuid) == ["Zdanie 1."])
    }

    @Test func aNoteWithoutWordsSaysSoAndCanBeTriedAgain() async throws {
        let rig = try VoiceRig()
        let uuid = try await saved(rig)
        try await rig.plugin.library.saveTranscript([], of: uuid, language: nil, speechModel: nil)
        let silent = try await summary(rig, uuid)
        #expect(silent.state == .ready && silent.notice?.canRetry == true)

        try await source(rig).recognizeAgain(key(uuid))
        await rig.plugin.transcriber.drain()

        #expect(try await summary(rig, uuid).notice == nil)
        #expect(try await words(rig, uuid) == ["Zdanie 1."])
    }

    /// Words that are there are never taken away: not by "Try Again", not by a recognition that hears nothing.
    @Test func wordsStayUntilNewOnesReplaceThem() async throws {
        let rig = try VoiceRig()
        let uuid = try await record(rig)
        rig.fakes.installModel(false)

        try await source(rig).recognizeAgain(key(uuid))
        await rig.plugin.transcriber.drain()

        #expect(try await words(rig, uuid) == ["Zdanie 1."])
        let summary = try await summary(rig, uuid)
        #expect(summary.state == .ready && summary.notice == nil && summary.title == "Zdanie 1.")
        #expect(try await source(rig).content(for: key(uuid))?.layers.map(\.markdown) == ["Zdanie 1."])

        try await rig.plugin.library.saveTranscript([], of: uuid, language: nil, speechModel: nil)
        #expect(try await words(rig, uuid) == ["Zdanie 1."])
        #expect(try await rig.note(uuid)?.state == .ready)
    }

    enum NoRecording: CaseIterable, Sendable {
        case noFile, emptyFile, notASpoolFile, anotherNotesFile
    }

    /// No file, or not this note's recording: it stops waiting, says so, and what is there is not deleted.
    @Test(arguments: NoRecording.allCases)
    func aRowWithoutARecordingStopsWaiting(what: NoRecording) async throws {
        let rig = try VoiceRig()
        let uuid = try await saved(rig)
        let file = rig.h.spool.file(for: uuid, track: .mic)
        switch what {
        case .noFile: try FileManager.default.removeItem(at: file)
        case .emptyFile: try Data().write(to: file)
        case .notASpoolFile: try Data(repeating: 0x41, count: 4_096).write(to: file)
        case .anotherNotesFile:
            let other = try await saved(rig)
            try Data(contentsOf: rig.h.spool.file(for: other, track: .mic)).write(to: file)
        }
        let before = try? Data(contentsOf: file)
        var results = rig.plugin.transcriber.results.stream().makeAsyncIterator()

        await rig.plugin.transcriber.enqueue(uuid)
        await rig.plugin.transcriber.drain()

        #expect(await results.next()?.outcome == .unreadable)
        let summary = try await summary(rig, uuid)
        #expect(summary.state == .failed)
        #expect(summary.notice != nil && summary.notice?.canRetry == false)
        try await rig.plugin.library.sweepFiles()
        #expect(try await rig.plugin.library.recover().isEmpty)
        #expect((try? Data(contentsOf: file)) == before)
        #expect(try await rig.note(uuid)?.audioState == .kept)
        await rig.plugin.transcriber.enqueueWaiting()
        await rig.plugin.transcriber.drain()
        #expect(try await rig.note(uuid)?.state == .unreadable)
    }

    /// A file that cannot be opened now is not a lost recording.
    @Test func aReadThatFailsKeepsTheNoteWaiting() async throws {
        let rig = try VoiceRig()
        let uuid = try await saved(rig)
        let path = rig.h.spool.file(for: uuid, track: .mic).path
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: path)

        await rig.plugin.transcriber.enqueue(uuid)
        await rig.plugin.transcriber.drain()

        #expect(try await rig.note(uuid)?.state == .waiting)
        #expect(try await summary(rig, uuid).notice?.canRetry == true)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        try await source(rig).recognizeAgain(key(uuid))
        await rig.plugin.transcriber.drain()
        #expect(try await rig.note(uuid)?.state == .ready)
    }

    /// A damaged frame: what could be read, and the note says it is not all.
    @Test func aDamagedRecordingSaysTheWordsAreNotComplete() async throws {
        let rig = try VoiceRig()
        let uuid = try await saved(rig, seconds: 10)
        let file = rig.h.spool.file(for: uuid, track: .mic)
        var bytes = try Data(contentsOf: file)
        bytes[bytes.count / 2] ^= 0xFF
        try bytes.write(to: file)

        await rig.plugin.transcriber.enqueue(uuid)
        await rig.plugin.transcriber.drain()

        let summary = try await summary(rig, uuid)
        #expect(summary.state == .partial)
        #expect(summary.notice != nil && summary.notice?.canRetry == false)
    }

    @Test func aNoteDeletedWhileItsWordsAreMadeStaysDeleted() async throws {
        let rig = try VoiceRig()
        let held = rig.fakes.engine.holdTranscription()
        let uuid = try await saved(rig)
        await rig.plugin.transcriber.enqueue(uuid)
        #expect(await held.entered.wait(atLeast: 1))

        try await source(rig).delete(key(uuid))
        held.release()
        await rig.plugin.transcriber.drain()

        #expect(try await source(rig).content(for: key(uuid)) == nil)
        #expect(try await source(rig).list(matching: nil, after: nil, limit: 5).total == 0)
        #expect(try (await rig.h.storeOf(rig.plugin.library)).count("voice_sentence") == 0)
        #expect(!rig.h.hasAudio(uuid))
        await #expect(throws: NoteSourceError.notFound) { try await source(rig).recognizeAgain(key(uuid)) }
    }
}
