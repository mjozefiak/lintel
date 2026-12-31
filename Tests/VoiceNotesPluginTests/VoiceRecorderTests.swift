import Foundation
import LintelAudio
import LintelKit
import LintelSpeech
import LintelTestSupport
import Testing

@testable import VoiceNotesPlugin

/// The recorder: what is on disk when it ends every way it can, and who may record meanwhile.
@MainActor
@Suite(.timeLimit(.minutes(5))) struct VoiceRecorderTests {
    private let second = 16_000

    @Test func aRecordingIsSavedWithItsWaveformAndGivesTheClaimBack() async throws {
        let rig = try VoiceRig()
        let uuid = try await rig.record()
        #expect(rig.fakes.claim.holder == .voiceNote)
        #expect(rig.plugin.busyReason == .recording)
        // The row is there before the first sample.
        #expect(try await rig.note(uuid)?.state == .recording)
        for holder in [RecordingClaim.Holder.meeting, .dictation] {
            #expect(throws: RecordingClaim.Refusal(holder: .voiceNote)) { try rig.fakes.claim.take(holder) }
        }
        await rig.push(seconds: 2.45)
        let running = await rig.status()
        #expect(running.elapsedMs == 2_500 && running.level > 0.8)
        await rig.recorder.stop()
        #expect(await rig.ended() == .saved(.stopped))
        #expect(rig.fakes.claim.holder == nil)
        #expect(!rig.fakes.microphone.isOpen)
        let note = try #require(try await rig.note(uuid))
        #expect(note.audioState == .kept && note.durationMs == 2_500 && note.endReason == "stopped")
        #expect(try await rig.readableMs(uuid) == 2_500)
        let waveform = try #require(try (await rig.h.storeOf(rig.plugin.library)).waveform(of: uuid))
        #expect(waveform.peaks.count == 25 && waveform.peaks.allSatisfy { $0 > 200 })
    }

    @Test func theCommandStartsAndEnds() async throws {
        let rig = try VoiceRig()
        let command = try #require(rig.plugin.commands.first)
        #expect(command.id == "voicenotes.record")
        #expect(command.defaultShortcut == KeyShortcut(key: "n", modifiers: [.control, .option]))
        await command.run()
        await rig.push(seconds: 1)
        await command.run()
        #expect(await rig.ended() == .saved(.stopped))
    }

    /// The main path as Notes sees it: record, stop, list, open, and the words are there to read.
    @Test func theWordsOfARecordingAreReadInNotes() async throws {
        let rig = try VoiceRig()
        try await rig.plugin.activate()
        await rig.recorder.toggle()
        let uuid = try #require(await rig.status().note)
        let source = try #require(rig.plugin.noteSources.first)
        await rig.push(seconds: 3)
        #expect(try await source.list(matching: nil, after: nil, limit: 10).items.first?.state == .recording)

        await rig.recorder.toggle()
        await rig.plugin.transcriber.drain()

        let page = try await source.list(matching: nil, after: nil, limit: 10)
        #expect(page.total == 1 && page.items.first?.state == .ready)
        let key = try #require(page.items.first?.id)
        let content = try #require(try await source.content(for: key))
        let stored = try (await rig.h.storeOf(rig.plugin.library)).sentences(of: uuid).map(\.sentence.text)
        #expect(stored == ["Zdanie 1."])
        #expect(content.summary.title != nil)
        #expect(content.layers.map(\.markdown) == ["Zdanie 1."])
        await rig.plugin.deactivate()
    }

    /// Everything the microphone delivered before the stop is in the file, also when it comes in one burst that
    /// nothing has taken yet: the stop waits for it.
    @Test func aBurstRightBeforeTheStopIsSaved() async throws {
        let rig = try VoiceRig()
        let uuid = try await rig.record()
        await rig.push(seconds: 1)

        rig.fakes.microphone.push(seconds: 30)
        await rig.recorder.stop()

        #expect(await rig.ended() == .saved(.stopped))
        #expect(try await rig.readableMs(uuid) == 31_000)
        #expect(try await rig.note(uuid)?.durationMs == 31_000)
    }

    /// The app is killed after `frames` frames of 2 s reached the disk: the next launch keeps all of them.
    @Test(arguments: [1, 3, 7])
    func aKilledProcessKeepsEveryFrameThatReachedTheDisk(frames: Int) async throws {
        let rig = try VoiceRig()
        let uuid = try await rig.record()
        await rig.push(seconds: Double(frames) * 2 + 0.5)
        #expect(await pollUntil("the writes") { rig.fakes.writer.written == (frames * 2) * second + 8_000 })

        // Nothing of the first process runs any more: a new library over the same folder.
        let relaunched = rig.h.library()
        #expect(try await relaunched.recover() == [uuid])
        let note = try #require(try (await rig.h.storeOf(relaunched)).note(uuid))
        #expect(note.state == .waiting && note.endReason == "recovered")
        #expect(note.durationMs == frames * 2_000)
        await rig.recorder.stop()
    }

    @Test func aShortStallOfTheDiskChangesNothing() async throws {
        let rig = try VoiceRig()
        let uuid = try await rig.record()
        await rig.push(seconds: 1)
        rig.fakes.writer.stall()
        rig.clock.advance(by: .milliseconds(500))
        await rig.push(seconds: 0.5)
        rig.fakes.writer.resume()
        await rig.push(seconds: 1)
        #expect(await rig.status().phase == .recording)
        await rig.recorder.stop()
        #expect(await rig.ended() == .saved(.stopped))
        #expect(try await rig.readableMs(uuid) == 2_500)
    }

    @Test(arguments: [10, 45])
    func aSlowDiskDoesNotEndTheRecording(seconds: Int) async throws {
        let rig = try VoiceRig()
        let uuid = try await rig.record()
        await rig.push(seconds: 1)
        rig.fakes.writer.stall()
        await stall(rig, seconds: seconds)
        #expect(await rig.status().phase == .recording)
        rig.fakes.writer.resume()
        await rig.recorder.stop()
        #expect(await rig.ended() == .saved(.stopped))
        let note = try #require(try await rig.note(uuid))
        #expect(note.durationMs == (seconds + 1) * 1_000 && note.endReason == "stopped")
        #expect(try await rig.readableMs(uuid) == note.durationMs)
        // While it was behind, frames were not synced one by one; it went back to syncing when it caught up.
        #expect(rig.fakes.writer.deferred > 0 && rig.fakes.writer.syncs > 0)
    }

    @Test func aDiskThatTakesNothingForAMinuteEndsTheRecordingAndKeepsWhatItTook() async throws {
        let rig = try VoiceRig()
        let uuid = try await rig.record()
        await rig.push(seconds: 1)
        rig.fakes.writer.stall()
        #expect(await stall(rig, seconds: 70) == 60)
        // The capture is over while the disk still hangs: others may record.
        #expect(await pollUntil("the claim") { rig.fakes.claim.holder == nil })
        #expect(!rig.fakes.microphone.isOpen)
        #expect(await rig.status().phase == .saving)
        #expect(rig.plugin.busyReason == .processing)
        rig.fakes.writer.resume()
        #expect(await rig.ended() == .saved(.diskSlow))
        let note = try #require(try await rig.note(uuid))
        #expect(note.durationMs == 61_000 && note.endReason == "disk_slow")
        #expect(try await rig.readableMs(uuid) == 61_000)
    }

    /// Audio that arrives while the writer hangs, a second at a time, the clock with it: the seconds delivered
    /// before the recording was over.
    @discardableResult
    private func stall(_ rig: VoiceRig, seconds: Int) async -> Int {
        for delivered in 0..<seconds {
            guard await rig.status().phase == .recording else { return delivered }
            rig.clock.advance(by: .seconds(1))
            await rig.push(seconds: 1)
        }
        return seconds
    }

    @Test(arguments: [(ENOSPC, VoiceEndReason.diskFull), (EIO, .writeFailed)])
    func aFailedWriteKeepsWhatWasWritten(errno: Int32, reason: VoiceEndReason) async throws {
        let rig = try VoiceRig()
        let uuid = try await rig.record()
        rig.fakes.writer.fail(after: 5 * second, with: SpoolError.ioFailure(errno: errno))
        // The microphone goes on delivering until the recorder has seen the failed write.
        #expect(
            await pollUntil("the failed write to be seen") {
                rig.fakes.microphone.push(seconds: 0.1)
                return await rig.status().phase != .recording
            })
        #expect(await rig.ended() == .saved(reason))
        let note = try #require(try await rig.note(uuid))
        // Two full frames: the third had not been written when the write failed.
        #expect(note.durationMs == 4_000 && note.endReason == reason.rawValue && note.audioState == .kept)
        #expect(rig.fakes.claim.holder == nil)
    }

    @Test func aLostMicrophoneSavesTheRecording() async throws {
        let rig = try VoiceRig()
        let uuid = try await rig.record()
        await rig.push(seconds: 3)
        rig.fakes.microphone.lose()
        #expect(await rig.ended() == .saved(.microphoneLost))
        #expect(try await rig.note(uuid)?.durationMs == 3_000)
        #expect(rig.fakes.claim.holder == nil)
    }

    @Test func theLimitEndsAndSaves() async throws {
        #expect(VoiceRecorder.Limits().longestSamples == 20 * 60 * second)
        var limits = VoiceRecorder.Limits()
        limits.longestSamples = 2 * second
        let rig = try VoiceRig(limits: limits)
        let uuid = try await rig.record()
        rig.fakes.microphone.push(seconds: 3)
        #expect(await rig.ended() == .saved(.limit))
        #expect(try await rig.note(uuid)?.durationMs == 2_000)
        #expect(try await rig.readableMs(uuid) == 2_000)
    }

    @Test func switchingOffOrQuittingClosesTheRecordingFirst() async throws {
        let rig = try VoiceRig()
        try await rig.plugin.activate()
        let uuid = try await rig.record()
        await rig.push(seconds: 3)
        await rig.plugin.deactivate()
        #expect(!rig.fakes.microphone.isOpen)
        #expect(rig.fakes.claim.holder == nil)
        #expect(rig.plugin.busyReason == nil)
        let note = try #require(try (await rig.h.storeOf(rig.h.library())).note(uuid))
        #expect(note.endReason == "closed" && note.durationMs == 3_000 && note.audioState == .kept)
        // Nothing starts in a plugin that is off.
        await rig.recorder.toggle()
        #expect(rig.fakes.microphone.starts == 1)
        // The way out recognises nothing: the words come after the next start.
        #expect(rig.fakes.engine.lengths.isEmpty && note.state == .waiting)
    }

    @Test func switchingOffDuringThePermissionPromptDoesNotWaitForIt() async throws {
        let rig = try VoiceRig()
        rig.fakes.authorizer.set(.notDetermined)
        let start = Task { await rig.recorder.start() }
        #expect(await pollUntil("the prompt") { rig.fakes.authorizer.asked == 1 })
        await rig.plugin.deactivate()
        #expect(rig.fakes.claim.holder == nil)
        rig.fakes.authorizer.prompt.open()
        await start.value
        #expect(rig.fakes.microphone.starts == 0)
        #expect(rig.h.files().isEmpty)
    }

    @Test(arguments: [RecordingClaim.Holder.meeting, .dictation])
    func nothingStartsWhileSomebodyElseRecords(holder: RecordingClaim.Holder) async throws {
        let rig = try VoiceRig()
        let token = try rig.fakes.claim.take(holder)
        await rig.recorder.start()
        #expect(await rig.status().outcome == .refused(.busy(holder)))
        #expect(rig.fakes.microphone.starts == 0)
        #expect(rig.h.files().isEmpty)
        token.release()
        _ = try await rig.record()
        await rig.recorder.stop()
    }

    enum Obstacle: CaseIterable, Sendable {
        case microphoneDenied, noModel, lowDisk, noFile, noMicrophone
    }

    /// A start that fails leaves no row, no audio and no claim.
    @Test(arguments: Obstacle.allCases)
    func aStartThatFailsLeavesNothing(obstacle: Obstacle) async throws {
        let rig = try VoiceRig()
        let refusal: VoiceRecordingRefusal
        switch obstacle {
        case .microphoneDenied:
            rig.fakes.authorizer.set(.denied)
            refusal = .microphoneDenied
        case .noModel:
            rig.fakes.installModel(false)
            refusal = .noSpeechModel
        case .lowDisk:
            rig.fakes.setFreeSpace(199_999_999)
            refusal = .lowDisk
        case .noFile:
            rig.fakes.writer.failCreation(with: SpoolError.ioFailure(errno: EIO))
            refusal = .libraryUnavailable
        case .noMicrophone:
            rig.fakes.microphone.failNextStart(with: CaptureError.noInputDevice)
            refusal = .microphoneUnavailable
        }
        await rig.recorder.start()
        #expect(await rig.status().outcome == .refused(refusal))
        #expect(await rig.status().phase == .idle)
        #expect(rig.fakes.claim.holder == nil)
        #expect(rig.plugin.busyReason == nil)
        if let opened = try await rig.plugin.library.existing() {
            #expect(try opened.store.count("voice_note") == 0)
        }
        #expect(rig.h.spool.spoolFolderNames().isEmpty)
    }

    @Test func discardRemovesTheRecording() async throws {
        let rig = try VoiceRig()
        let uuid = try await rig.record()
        await rig.push(seconds: 3)
        await rig.recorder.discard()
        #expect(await rig.ended() == .discarded)
        #expect(try await rig.note(uuid) == nil)
        #expect(!rig.h.hasAudio(uuid))
        #expect(rig.fakes.claim.holder == nil)
    }

    @Test func aWaveformThatCannotBeSavedChangesNothing() async throws {
        let rig = try VoiceRig()
        let uuid = try await rig.record()
        try (try await rig.h.storeOf(rig.plugin.library)).write { db in
            try db.execute(
                sql: """
                    CREATE TRIGGER no_waveform BEFORE INSERT ON voice_waveform
                    BEGIN SELECT RAISE(ABORT, 'no'); END
                    """)
        }
        await rig.push(seconds: 2)
        await rig.recorder.stop()
        #expect(await rig.ended() == .saved(.stopped))
        #expect(try await rig.note(uuid)?.audioState == .kept)
        #expect(try await rig.readableMs(uuid) == 2_000)
    }

    /// The row could not be written at the end: the audio is whole and the next maintenance pass closes the note.
    @Test func aRecordingThatCouldNotBeMarkedSavedIsClosedByTheNextPass() async throws {
        let rig = try VoiceRig()
        let passes = CountLatch()
        rig.plugin.maintenancePassFinished = { passes.increment() }
        try await rig.plugin.activate()
        #expect(await passes.wait(atLeast: 1))
        let uuid = try await rig.record()
        let store = try await rig.h.storeOf(rig.plugin.library)
        try store.write { db in
            try db.execute(sql: "CREATE TRIGGER stuck BEFORE UPDATE ON voice_note BEGIN SELECT RAISE(ABORT, 'no'); END")
        }
        await rig.push(seconds: 3)
        await rig.recorder.stop()
        #expect(await rig.ended() == .saved(.stopped))
        #expect(try await rig.note(uuid)?.state == .recording)
        try store.write { db in try db.execute(sql: "DROP TRIGGER stuck") }
        // Its own limits are not the hourly pass the clock is moved to.
        await rig.plugin.transcriber.drain()
        #expect(await rig.clock.waitForSleepers(1))
        rig.clock.advance(by: .seconds(3600))
        #expect(await passes.wait(atLeast: 2))
        let note = try #require(try await rig.note(uuid))
        #expect(note.state != .recording && note.endReason == "recovered" && note.durationMs == 3_000)
        await rig.plugin.deactivate()
    }

    /// A device's name often carries a person's name, and a system error's text can carry it: the recorder takes no
    /// text from an error at all.
    @Test func noLogLineOfThePluginTakesTextFromAnError() throws {
        let sources = URL(filePath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources/VoiceNotesPlugin", directoryHint: .isDirectory)
        let enumerator = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        let files = enumerator.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        #expect(files.count > 5)
        for file in files {
            // The one place a device's name is handed on: to the capture, which shows it and logs none of it.
            let text = try String(contentsOf: file, encoding: .utf8)
                .replacingOccurrences(of: "MicrophoneCapture(deviceUID: $0, deviceName: $1)", with: "")
            for forbidden in [
                "localizedDescription", "String(describing: error)", "\\(error)", "\\(error,", "deviceName",
            ] {
                #expect(!text.contains(forbidden), "\(file.lastPathComponent) holds \(forbidden)")
            }
        }
    }
}
