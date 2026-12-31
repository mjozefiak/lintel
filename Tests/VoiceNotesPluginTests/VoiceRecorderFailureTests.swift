import Foundation
import GRDB
import LintelAudio
import LintelKit
import LintelPersistence
import LintelSpeech
import LintelTestSupport
import Testing

@testable import VoiceNotesPlugin

/// What does not work, or does not answer: the microphone, the disk, the database, a second copy of the app. Nothing
/// is lost, the claim comes back and every limit is on the test clock.
@MainActor
@Suite(.timeLimit(.minutes(5))) struct VoiceRecorderFailureTests {
    private let second = 16_000

    private func state(_ rig: VoiceRig, _ uuid: UUID) async -> VoiceNoteState? {
        try? await rig.note(uuid)?.state
    }

    private func words(_ rig: VoiceRig, _ uuid: UUID) async throws -> String {
        try (await rig.h.storeOf(rig.plugin.library)).sentences(of: uuid).map(\.sentence.text).joined(separator: " ")
    }

    /// Moves the clock once the recorder's one-second tick sleeps on it.
    private func tick(_ rig: VoiceRig, _ time: Duration) async {
        #expect(await rig.clock.waitForSleepers(1, dueWithin: .seconds(1)))
        rig.clock.advance(by: time)
    }

    /// Lets the limit of `time` expire, once it is being waited for.
    private func expire(_ rig: VoiceRig, _ time: Duration) async {
        #expect(await rig.clock.waitForSleepers(1, dueWithin: time))
        rig.clock.advance(by: time)
    }

    // MARK: A microphone that gives nothing

    @Test func aMicrophoneThatGivesNoSampleIsEndedAfterTenSecondsAndTheNoteIsKept() async throws {
        let rig = try VoiceRig()
        let uuid = try await rig.record()
        await tick(rig, .seconds(9))
        #expect(await rig.clock.waitForSleepers(1, dueWithin: .seconds(1)))
        #expect(await rig.status().phase == .recording)
        rig.clock.advance(by: .seconds(1))

        #expect(await rig.ended() == .saved(.microphoneLost))
        #expect(await rig.status().silentInput)
        #expect(rig.fakes.claim.holder == nil)
        await rig.plugin.transcriber.drain()
        let note = try #require(try await rig.note(uuid))
        #expect(note.endReason == "microphone_lost" && note.durationMs == 0 && note.audioState == .kept)
        #expect(rig.h.hasAudio(uuid))
    }

    @Test func aMicrophoneThatGivesOnlyZerosIsReportedAndTheNoteIsKept() async throws {
        let rig = try VoiceRig()
        let uuid = try await rig.record()
        for elapsed in 1...10 {
            await rig.push(seconds: 1, value: 0)
            // The disk keeps up with the test clock, or the recording would rightly end as "disk slow".
            #expect(await pollUntil("the writes") { rig.fakes.writer.written == elapsed * second })
            await tick(rig, .seconds(1))
        }
        #expect(await rig.clock.waitForSleepers(1, dueWithin: .seconds(1)))
        #expect(await rig.status().silentInput)
        #expect(await rig.status().phase == .recording)

        // Sound takes the notice away.
        await rig.push(seconds: 1)
        #expect(await !rig.status().silentInput)
        await rig.recorder.stop()
        #expect(await rig.ended() == .saved(.stopped))
        #expect(try await rig.note(uuid)?.durationMs == 11_000)
        #expect(rig.fakes.claim.holder == nil)
    }

    @Test func aMicrophoneThatStopsDeliveringIsEndedAndItsWordsAreSaved() async throws {
        let rig = try VoiceRig()
        let uuid = try await rig.record()
        await rig.push(seconds: 5)
        await tick(rig, .seconds(10))

        #expect(await rig.ended() == .saved(.microphoneLost))
        #expect(await !rig.status().silentInput)
        #expect(rig.fakes.claim.holder == nil)
        await rig.plugin.transcriber.drain()
        let note = try #require(try await rig.note(uuid))
        #expect(note.durationMs == 5_000 && note.state == .ready)
    }

    @Test func theLimitIsCountedOnTheClockNotInSamples() async throws {
        let rig = try VoiceRig()
        let uuid = try await rig.record()
        await rig.push(seconds: 5)
        await tick(rig, .seconds(20 * 60))

        #expect(await rig.ended() == .saved(.limit))
        #expect(try await rig.note(uuid)?.durationMs == 5_000)
        #expect(try await rig.readableMs(uuid) == 5_000)
    }

    // MARK: What does not return

    @Test func aMicrophoneThatDoesNotStartIsGivenUpAndClosedWhenItOpens() async throws {
        let rig = try VoiceRig()
        rig.fakes.microphone.hangStart()
        let start = Task { await rig.recorder.start() }
        #expect(await pollUntil("the microphone to be asked") { rig.fakes.devices.count == 1 })
        let stop = Task { await rig.recorder.stop() }
        await expire(rig, .seconds(10))
        await start.value
        await stop.value

        #expect(await rig.ended() == .refused(.microphoneUnavailable))
        #expect(rig.h.spool.spoolFolderNames().isEmpty)
        // It may still open: nobody else records until it is closed.
        #expect(rig.fakes.claim.holder == .voiceNote)
        rig.fakes.microphone.release.open()
        #expect(await pollUntil("the claim") { rig.fakes.claim.holder == nil })
        #expect(!rig.fakes.microphone.isOpen && rig.fakes.microphone.stops == 1)
    }

    @Test func aMicrophoneThatDoesNotCloseHoldsTheClaimButNotTheNote() async throws {
        let rig = try VoiceRig()
        let uuid = try await rig.record()
        await rig.push(seconds: 3)
        rig.fakes.microphone.hangStop()
        let stop = Task { await rig.recorder.stop() }
        #expect(await pollUntil("the saving") { await rig.status().phase == .saving })
        await expire(rig, .seconds(2))
        await stop.value

        #expect(await rig.ended() == .saved(.stopped))
        #expect(rig.fakes.claim.holder == .voiceNote)
        // Nothing it still delivers reaches the file.
        rig.fakes.microphone.push(seconds: 1)
        #expect(try await rig.note(uuid)?.durationMs == 3_000)
        #expect(try await rig.readableMs(uuid) == 3_000)

        rig.fakes.microphone.release.open()
        #expect(await pollUntil("the claim") { rig.fakes.claim.holder == nil })
    }

    /// The row stays "recording" while the file is being written, so nothing takes a part of it for the whole.
    @Test func aDiskThatDoesNotAnswerDoesNotHoldTheStopAndLosesNothing() async throws {
        var limits = VoiceRecorder.Limits()
        limits.stopLimit = .seconds(3_600)
        let rig = try VoiceRig(limits: limits)
        let uuid = try await rig.record()
        await rig.push(seconds: 2.5)
        #expect(await pollUntil("the writes") { rig.fakes.writer.written == 40_000 })
        rig.fakes.writer.stall()
        await rig.push(seconds: 0.5)
        let stop = Task { await rig.recorder.stop() }
        #expect(await pollUntil("the microphone to close") { rig.fakes.claim.holder == nil })
        await expire(rig, .seconds(5))
        await stop.value

        // Ended by hand: the slow disk is not what ended it. An update waits for the file.
        #expect(await rig.ended() == .saved(.stopped))
        #expect(rig.plugin.busyReason == .processing)
        #expect(try await rig.note(uuid)?.state == .recording)
        // A pass of maintenance leaves a recording of this process alone.
        #expect(try await rig.plugin.library.recover().isEmpty)

        rig.fakes.writer.resume()
        #expect(await pollUntil("the words") { await state(rig, uuid) == .ready })
        let note = try #require(try await rig.note(uuid))
        #expect(note.durationMs == 3_000 && note.endReason == "stopped")
        #expect(try await rig.readableMs(uuid) == 3_000)
        #expect(await pollUntil("the file") { rig.plugin.busyReason == nil })
    }

    @Test func quittingWaitsForAFileThatIsStillBeingWritten() async throws {
        var limits = VoiceRecorder.Limits()
        limits.stopLimit = .seconds(3_600)
        let rig = try VoiceRig(limits: limits)
        let uuid = try await rig.record()
        rig.fakes.writer.stall()
        await rig.push(seconds: 3)
        let stop = Task { await rig.recorder.stop() }
        #expect(await pollUntil("the microphone to close") { rig.fakes.claim.holder == nil })
        await expire(rig, .seconds(5))
        await stop.value

        let quit = Task { await rig.plugin.stopCapture() }
        #expect(await pollUntil("the quit to wait") { await rig.recorder.waitsForFiles })
        rig.fakes.writer.resume()
        await quit.value
        #expect(rig.fakes.writer.closed == 1)
        #expect(try await rig.note(uuid)?.state != .recording)
        #expect(try await rig.readableMs(uuid) == 3_000)
    }

    /// The frames a slow disk left behind are written without a sync each. However many they are, the file is synced
    /// after its last write.
    @Test func theLastSyncOfARecordingComesAfterItsLastWrite() async throws {
        let rig = try VoiceRig()
        let uuid = try await rig.record()
        rig.fakes.writer.stall()
        await rig.push(seconds: 41)
        rig.fakes.writer.resume()
        await rig.recorder.stop()

        #expect(await rig.ended() == .saved(.stopped))
        #expect(try await rig.readableMs(uuid) == 41_000)
        let log = rig.fakes.writer.diskLog
        #expect(log.hasSuffix("ws"))
        // Most of the 20 frames waited for one sync.
        #expect(log.contains("wwwwwwww") && log.filter { $0 == "s" }.count < 10)
    }

    /// The one sync for what was left behind fails: the note says so, and has what the file gives.
    @Test func aSyncThatFailsAfterTheDiskCaughtUpIsReportedAndTheFileIsRead() async throws {
        let rig = try VoiceRig()
        let uuid = try await rig.record()
        rig.fakes.writer.stall()
        await rig.push(seconds: 41)
        rig.fakes.writer.refuseSync()
        rig.fakes.writer.resume()
        await rig.recorder.stop()

        #expect(await rig.ended() == .saved(.writeFailed))
        let note = try #require(try await rig.note(uuid))
        // The sync is asked for once the writer is 4 s behind: 18 frames of 2 s are in the file by then.
        #expect(note.endReason == "write_failed" && note.durationMs == 36_000 && note.audioState == .kept)
        #expect(try await rig.readableMs(uuid) == 36_000)
    }

    /// Quit and switch-off wait only to their limits. The next start reads what is on disk, and the note gets its
    /// whole length if the disk answers after all.
    @Test func aFileThatNeverClosesHoldsAQuitOnlyToItsLimits() async throws {
        var limits = VoiceRecorder.Limits()
        limits.stopLimit = .seconds(3_600)
        let rig = try VoiceRig(limits: limits)
        let uuid = try await rig.record()
        await rig.push(seconds: 4)
        #expect(await pollUntil("the writes") { rig.fakes.writer.written == 64_000 })
        rig.fakes.writer.stall()
        defer { rig.fakes.writer.resume() }
        await rig.push(seconds: 5)
        let stop = Task { await rig.recorder.stop() }
        #expect(await pollUntil("the microphone to close") { rig.fakes.claim.holder == nil })
        await expire(rig, .seconds(5))
        await stop.value

        let quit = Task { await rig.plugin.stopCapture() }
        #expect(await pollUntil("the quit to wait") { await rig.recorder.waitsForFiles })
        await expire(rig, VoiceNotesPlugin.stopLimit)
        await quit.value
        let off = Task { await rig.plugin.deactivate() }
        await expire(rig, VoiceNotesPlugin.stopLimit)
        await off.value
        #expect(rig.plugin.busyReason == .processing)

        let next = rig.h.library()
        #expect(try await next.recover() == [uuid])
        let recovered = try #require(try (await rig.h.storeOf(next)).note(uuid))
        #expect(recovered.durationMs == 4_000 && recovered.audioState == .kept)

        rig.fakes.writer.resume()
        #expect(await pollUntil("the file") { rig.plugin.busyReason == nil })
        #expect(try (await rig.h.storeOf(rig.h.library())).note(uuid)?.durationMs == 9_000)
    }

    @Test func switchingOffReturnsAtItsOwnLimit() async throws {
        var limits = VoiceRecorder.Limits()
        limits.stopLimit = .seconds(3_600)
        let rig = try VoiceRig(limits: limits)
        let uuid = try await rig.record()
        await rig.push(seconds: 3)
        rig.fakes.microphone.hangStop()
        let off = Task { await rig.plugin.deactivate() }
        #expect(await pollUntil("the saving") { await rig.status().phase == .saving })
        #expect(await rig.clock.waitForSleepers(2))
        rig.clock.advance(by: VoiceNotesPlugin.stopLimit)
        await off.value

        // What was left goes on, and the recording is saved when the microphone answers.
        rig.fakes.microphone.release.open()
        #expect(await rig.ended() == .saved(.closed))
        let reopened = rig.h.library()
        let opened = try #require(try await reopened.existing())
        #expect(await reopened.readableDurationMs(of: uuid, keys: opened.keys) == 3_000)
    }

    // MARK: Quitting

    @Test func stoppingTheCaptureSavesTheRecordingAndTakesNothingMore() async throws {
        let rig = try VoiceRig()
        let uuid = try await rig.record()
        await rig.push(seconds: 3)

        await rig.plugin.stopCapture()

        #expect(!rig.fakes.microphone.isOpen && rig.fakes.claim.holder == nil)
        rig.fakes.microphone.push(seconds: 1)
        await rig.recorder.toggle()
        #expect(rig.fakes.microphone.starts == 1)
        // The next start of the app.
        let note = try #require(try (await rig.h.storeOf(rig.h.library())).note(uuid))
        #expect(note.endReason == "closed" && note.durationMs == 3_000 && note.audioState == .kept)
        #expect(try await rig.readableMs(uuid) == 3_000)
        #expect(rig.fakes.engine.lengths.isEmpty)
    }

    // MARK: A process that is killed

    enum Step: CaseIterable, Sendable {
        case row, file, frames, closedFile, savedRow, words
    }

    @Test(arguments: Step.allCases)
    func aProcessKilledAfterAnyStepLeavesANoteThatIsFinishedAtTheNextStart(step: Step) async throws {
        let rig = try VoiceRig()
        rig.fakes.setDetectorThreshold(0.001)
        let killed = rig.h.library()
        let (uuid, keys) = try await killed.beginRecording(autoArrange: false)
        switch step {
        case .row: break
        case .file:
            _ = try SpoolWriter.create(in: rig.h.spool, meeting: uuid, track: .mic, keys: keys, minimumFreeBytes: 0)
        case .frames: try rig.h.writeAudio(uuid, keys: keys, seconds: 4, closed: false)
        case .closedFile, .savedRow, .words: try rig.h.writeAudio(uuid, keys: keys, seconds: 4, closed: true)
        }
        if step == .savedRow || step == .words {
            try await killed.endRecording(uuid, durationMs: 4_000, reason: .stopped)
        }
        if step == .words {
            try await killed.saveTranscript(
                rig.h.sentences("Już zapisane."), of: uuid, language: "pl", speechModel: "test")
        }
        await killed.close()

        let passes = CountLatch()
        rig.plugin.maintenancePassFinished = { passes.increment() }
        try await rig.plugin.activate()
        #expect(await passes.wait(atLeast: 1))
        await rig.plugin.transcriber.drain()

        let note = try #require(try await rig.note(uuid))
        switch step {
        // No file at all: it waits for nothing, and says so in Notes.
        case .row: #expect(note.state == .unreadable && note.durationMs == 0)
        case .file: #expect(note.state == .noWords && note.durationMs == 0)
        case .frames, .closedFile, .savedRow:
            #expect(note.state == .ready && note.durationMs == 4_000)
            #expect(try await words(rig, uuid) == "Zdanie 1.")
        case .words: #expect(try await words(rig, uuid) == "Już zapisane.")
        }
        await rig.plugin.deactivate()
    }

    // MARK: A second copy of the app

    /// It starts during the recording and "recovers" the part that is on disk, words and all. The end of the
    /// recording takes the note back: the whole length and the whole text.
    @Test func aSecondCopyThatRecoversARunningRecordingDoesNotCutIt() async throws {
        let rig = try VoiceRig()
        let uuid = try await rig.record()
        await rig.push(seconds: 3)
        #expect(await pollUntil("the writes") { rig.fakes.writer.written == 48_000 })
        let other = rig.h.library()
        #expect(try await other.recover() == [uuid])
        #expect(try await rig.note(uuid)?.durationMs == 2_000)
        let part = rig.h.sentences("Tylko początek.")
        #expect(try await other.saveTranscript(part, of: uuid, language: "pl", speechModel: "t", readDurationMs: 2_000))

        await rig.push(seconds: 2)
        await rig.recorder.stop()
        #expect(await rig.ended() == .saved(.stopped))
        await rig.plugin.transcriber.drain()

        let note = try #require(try await rig.note(uuid))
        #expect(note.durationMs == 5_000 && note.endReason == "stopped" && note.state == .ready)
        #expect(try await words(rig, uuid) == "Zdanie 1.")
        // The other copy finishes its recognition of the part only now.
        let late = try await other.saveTranscript(
            part, of: uuid, language: "pl", speechModel: "t", readDurationMs: 2_000)
        #expect(!late)
        #expect(try await words(rig, uuid) == "Zdanie 1.")
    }

    @Test func aNoteRemovedByASecondCopyIsNotReportedAsSaved() async throws {
        let rig = try VoiceRig()
        let uuid = try await rig.record()
        await rig.push(seconds: 3)
        try await rig.h.library().remove(uuid)

        await rig.recorder.stop()

        #expect(await rig.ended() == .notSaved)
        #expect(try await rig.note(uuid) == nil)
        #expect(rig.fakes.claim.holder == nil)
    }

    // MARK: Discard

    @Test(arguments: [DiscardOutcome.removed, .pending, .kept])
    func discardHasThreeEndsAndSaysWhichOneHappened(outcome: DiscardOutcome) async throws {
        let rig = try VoiceRig()
        let uuid = try await rig.record()
        await rig.push(seconds: 3)
        if outcome != .removed { await rig.failRemoval(andMark: outcome == .kept) }

        await rig.recorder.discard()

        switch outcome {
        case .removed:
            #expect(await rig.ended() == .discarded)
            #expect(try await rig.note(uuid) == nil)
            #expect(!rig.h.hasAudio(uuid))
        case .pending:
            #expect(await rig.ended() == .discarded)
            #expect(try await rig.note(uuid)?.state == .discarded)
        case .kept:
            #expect(await rig.ended() == .discardFailed)
            await rig.plugin.transcriber.drain()
            let note = try #require(try await rig.note(uuid))
            #expect(note.state == .ready && note.durationMs == 3_000 && note.audioState == .kept)
            #expect(rig.h.hasAudio(uuid))
        }
        #expect(rig.fakes.claim.holder == nil)
    }

    // MARK: Maintenance and deletion

    @Test func oneRecordingThatCannotBeClosedDoesNotHoldUpTheNext() async throws {
        let rig = try VoiceRig()
        let first = rig.h.library()
        let (stuck, stuckKeys) = try await first.beginRecording(autoArrange: false)
        try rig.h.writeAudio(stuck, keys: stuckKeys, seconds: 2, closed: false)
        let (next, nextKeys) = try await first.beginRecording(autoArrange: false)
        try rig.h.writeAudio(next, keys: nextKeys, seconds: 2, closed: false)
        let name = VoiceNotesStore.name(stuck)
        try (try await rig.h.storeOf(first)).write { db in
            try db.execute(
                sql: """
                    CREATE TRIGGER stuck BEFORE UPDATE ON voice_note WHEN OLD.uuid = '\(name)'
                    BEGIN SELECT RAISE(ABORT, 'no'); END
                    """)
        }
        await first.close()

        let passes = CountLatch()
        rig.plugin.maintenancePassFinished = { passes.increment() }
        try await rig.plugin.activate()
        #expect(await passes.wait(atLeast: 1))
        await rig.plugin.transcriber.drain()

        #expect(try await rig.note(stuck)?.state == .recording)
        #expect(try await rig.note(next)?.durationMs == 2_000)
        #expect(await state(rig, next) != .recording)
        await rig.plugin.deactivate()
    }

    @Test func aFolderSetAsideComesBackBeforeItsRecordingIsRecovered() async throws {
        let rig = try VoiceRig()
        let first = rig.h.library()
        let (uuid, keys) = try await first.beginRecording(autoArrange: false)
        try rig.h.writeAudio(uuid, keys: keys, seconds: 4, closed: false)
        await first.close()
        try rig.h.aside.take(VoiceNotesStore.name(uuid), at: rig.h.now)

        let passes = CountLatch()
        rig.plugin.maintenancePassFinished = { passes.increment() }
        try await rig.plugin.activate()
        #expect(await passes.wait(atLeast: 1))

        #expect(try await rig.note(uuid)?.durationMs == 4_000)
        #expect(rig.h.hasAudio(uuid) && rig.h.aside.entries().isEmpty)
        await rig.plugin.deactivate()
    }

    @Test func audioThatCannotBeDeletedIsNotRecordedAsDeleted() async throws {
        let h = try VoiceHarness()
        let library = h.library()
        let uuid = try await h.record(library)
        let folder = h.spool.directory(for: uuid).path
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)

        await #expect(throws: VoiceNotesError.audioNotDeleted) { try await library.removeAudio(uuid) }

        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
        let store = try await h.storeOf(library)
        #expect(try store.note(uuid)?.audioState == .kept)
        #expect(try store.waveform(of: uuid) != nil && h.hasAudio(uuid))
        try await library.removeAudio(uuid)
        #expect(try store.note(uuid)?.audioState == .deleted)
        #expect(!h.hasAudio(uuid))
    }

    @Test func aLinkInPlaceOfSetAsideIsRefusedAndNothingOutsideIsDeleted() async throws {
        let h = try VoiceHarness()
        let library = h.library()
        let removed = try await h.record(library)
        try await library.remove(removed)
        let manager = FileManager.default
        let elsewhere = manager.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? manager.removeItem(at: elsewhere) }
        // Looks like an entry that a sweep deletes at once: the folder of a removed note.
        let entry = elsewhere.appending(path: "\(VoiceNotesStore.name(removed))~1~1~0", directoryHint: .isDirectory)
        try manager.createDirectory(at: entry, withIntermediateDirectories: true)
        try Data([1]).write(to: entry.appending(path: "mic.spool"))
        try manager.createSymbolicLink(at: h.aside.root, withDestinationURL: elsewhere)
        let stray = try h.strayFolder(ageSeconds: 10 * 24 * 3_600)

        try await library.sweepFiles()

        #expect(manager.fileExists(atPath: entry.appending(path: "mic.spool").path))
        #expect(h.hasAudio(stray))
        #expect(try manager.contentsOfDirectory(atPath: elsewhere.path).count == 1)
    }

    /// Erase Data: the plugin removes its key, and the host then removes the folder it gave the plugin. What was set
    /// aside is inside that folder.
    @Test func eraseDataTakesWhatWasSetAsideWithIt() async throws {
        let rig = try VoiceRig()
        // A library on the harness date, which the age of the stray folder is counted from.
        let library = rig.h.library()
        _ = try await rig.h.record(library)
        try rig.h.strayFolder(ageSeconds: 10 * 24 * 3_600)
        try await library.sweepFiles()
        await library.close()
        #expect(rig.h.aside.entries().count == 1)
        #expect(rig.h.aside.root.path.hasPrefix(rig.plugin.context.storageDirectory.path + "/"))

        try await rig.plugin.eraseData()
        try FileManager.default.removeItem(at: rig.plugin.context.storageDirectory)

        #expect(!FileManager.default.fileExists(atPath: rig.h.aside.root.path))
        #expect(rig.h.keychain.itemNames.isEmpty)
    }
}
