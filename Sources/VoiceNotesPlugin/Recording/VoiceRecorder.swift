import Foundation
import LintelAudio
import LintelPersistence
import LintelSpeech
import os

/// Records one voice note at a time into an encrypted file (spec `2026-12-23-voice-notes`, "Recording").
///
/// The order is fixed: the claim before the microphone, the row before the first frame, the microphone closed before
/// the claim is given back. Audio goes to disk through `VoiceSpoolSink` and nothing here waits for a speech model.
///
/// **What removes a recording here:** a start that never captured anything (its empty row goes), and `discard()`.
/// Every other ending keeps the audio, also a failed write: the file is readable up to its last full frame.
/// Device names, words and titles never reach a log.
actor VoiceRecorder {
    struct Limits: Sendable {
        /// The longest note: 20 minutes, then it ends and saves itself (Q3).
        var longestSamples = 20 * 60 * AudioFormat.sampleRate
        /// More than this captured and not on disk, for longer than `backlogGrace`, ends the recording.
        var backlogSamples = 4 * AudioFormat.sampleRate
        var backlogGrace: Duration = .seconds(1)
        var minimumFreeBytes: Int64 = 200_000_000
        /// A silent recording shorter than this, ended by hand, may be discarded.
        var discardBelowMs = 30_000
    }

    struct Parts: Sendable {
        var claim: RecordingClaim
        var authorizer: any MicrophoneAuthorizer
        var hasSpeechModel: @Sendable () async -> Bool
        var makeInput: @Sendable () -> any AudioInput
        var freeSpace: @Sendable (URL) throws -> Int64
        var makeWriter: @Sendable (SpoolStorage, UUID, MasterKeys) throws -> any VoiceAudioWriter
    }

    /// A recording that was saved, for the transcriber.
    struct Saved: Sendable, Equatable {
        var note: UUID
        /// Ended by hand, short and never louder than the noise floor: discarded if the detector finds no speech.
        var discardIfNothingHeard: Bool
    }

    /// Only the actor touches it.
    private final class Session: @unchecked Sendable {
        let token: RecordingClaim.Token
        var opening: Task<Void, Never>?
        /// Set before the row is written: from here on a stop waits for the start to end.
        var touchesDisk = false
        /// A stop that came while the recording was starting.
        var stopAsked: VoiceEndReason?
        var discards = false
        var note: UUID?
        var keys: MasterKeys?
        var input: (any AudioInput)?
        var sink: VoiceSpoolSink?
        var meter = VoiceLevelMeter()
        var samples = 0
        var overSince: Duration?
        var consume: Task<Void, Never>?
        var finish: Task<Void, Never>?

        init(token: RecordingClaim.Token) {
            self.token = token
        }
    }

    nonisolated let statuses = VoiceBroadcast<VoiceRecordingStatus>()
    private let library: VoiceNotesLibrary
    private let parts: Parts
    private let limits: Limits
    private let activity: VoiceActivity
    /// Time since any fixed moment, on the injected clock.
    private let uptime: @Sendable () -> Duration
    private let logger: Logger
    private let onSaved: @Sendable (Saved) async -> Void
    private var session: Session?
    private var isClosed = false
    private(set) var status = VoiceRecordingStatus()

    init(
        library: VoiceNotesLibrary, parts: Parts, limits: Limits = Limits(), activity: VoiceActivity,
        uptime: @escaping @Sendable () -> Duration, logger: Logger,
        onSaved: @escaping @Sendable (Saved) async -> Void
    ) {
        self.library = library
        self.parts = parts
        self.limits = limits
        self.activity = activity
        self.uptime = uptime
        self.logger = logger
        self.onSaved = onSaved
    }

    /// Samples taken from the microphone by the running recording (tests wait on it).
    var capturedSamples: Int { session?.samples ?? 0 }

    // MARK: Commands

    /// The shortcut: starts, or ends and saves. Nothing while the last recording is being saved.
    func toggle() async {
        if session == nil {
            await start()
        } else {
            await stop()
        }
    }

    /// Returns when the recording runs, or did not start (`status.outcome`).
    func start() async {
        guard session == nil, !isClosed else { return }
        let token: RecordingClaim.Token
        do {
            token = try parts.claim.take(.voiceNote)
        } catch {
            publish(VoiceRecordingStatus(outcome: .refused(.busy(error.holder))))
            return
        }
        let session = Session(token: token)
        self.session = session
        activity.recorder(recording: true, saving: false)
        publish(VoiceRecordingStatus(phase: .starting))
        let opening = Task { await self.open(session) }
        session.opening = opening
        await opening.value
    }

    /// Ends the recording and saves it. A start that has not reached the disk yet is simply given up.
    func stop(reason: VoiceEndReason = .stopped) async {
        guard let session else { return }
        guard session.touchesDisk else { return end(session, outcome: nil) }
        await ask(session, toStop: reason)
    }

    /// Removes the recording being made.
    func discard() async {
        guard let session else { return }
        guard session.touchesDisk else { return end(session, outcome: .discarded) }
        session.discards = true
        await ask(session, toStop: .stopped)
    }

    /// The plugin is switched off or the app quits: the file is closed and nothing new starts.
    func shutDown() async {
        isClosed = true
        await stop(reason: .closed)
    }

    func reopen() {
        isClosed = false
    }

    private func ask(_ session: Session, toStop reason: VoiceEndReason) async {
        if session.stopAsked == nil { session.stopAsked = reason }
        // Without a stream the start is still running: it reads `stopAsked` when the microphone answers.
        if session.consume != nil { requestEnd(session, reason) }
        await session.opening?.value
        await session.finish?.value
    }

    // MARK: Starting

    private func open(_ session: Session) async {
        if parts.authorizer.status() == .notDetermined { _ = await parts.authorizer.requestAccess() }
        guard self.session === session else { return }
        guard parts.authorizer.status() == .granted else { return end(session, outcome: .refused(.microphoneDenied)) }
        let hasModel = await parts.hasSpeechModel()
        guard self.session === session else { return }
        guard hasModel else { return end(session, outcome: .refused(.noSpeechModel)) }
        guard let free = try? parts.freeSpace(library.spool.root), free >= limits.minimumFreeBytes else {
            return end(session, outcome: .refused(.lowDisk))
        }

        session.touchesDisk = true
        let note: UUID
        let keys: MasterKeys
        do {
            (note, keys) = try await library.beginRecording(autoArrange: false)
        } catch {
            logger.error("A voice note could not be started: \(String(describing: type(of: error)), privacy: .public)")
            return end(session, outcome: .refused(.libraryUnavailable))
        }
        session.note = note
        session.keys = keys
        guard session.stopAsked == nil else { return await abandon(session, refusal: nil) }

        let sink: VoiceSpoolSink
        do {
            sink = VoiceSpoolSink(writer: try parts.makeWriter(library.spool, note, keys))
        } catch {
            logger.error("The audio file of a voice note could not be created")
            let full = VoiceWriteFailure(error) == .diskFull
            return await abandon(session, refusal: full ? .lowDisk : .libraryUnavailable)
        }
        let input = parts.makeInput()
        let stream: AsyncStream<[Float]>
        do {
            stream = try await input.start(onLevel: { _ in })
        } catch {
            let code = (error as? CaptureError)?.description ?? "other"
            logger.error("The microphone did not start: \(code, privacy: .public)")
            await sink.close()
            return await abandon(session, refusal: .microphoneUnavailable)
        }
        session.input = input
        session.sink = sink
        session.consume = Task {
            for await chunk in stream { self.receive(chunk, session) }
            // Only a capture that ended by itself gets here first: a stop asks for the end before it closes it.
            self.requestEnd(session, .microphoneLost)
        }
        publish(VoiceRecordingStatus(phase: .recording, note: note))
        if let reason = session.stopAsked { requestEnd(session, reason) }
    }

    /// A start that never captured anything: its empty row and file go.
    private func abandon(_ session: Session, refusal: VoiceRecordingRefusal?) async {
        if let note = session.note {
            do {
                try await library.discard(note)
            } catch {
                // The row stays and a later start of the app closes it as an empty note.
                logger.error("The row of a recording that did not start could not be removed")
            }
        }
        end(session, outcome: refusal.map(VoiceRecordingOutcome.refused))
    }

    private func end(_ session: Session, outcome: VoiceRecordingOutcome?) {
        session.token.release()
        guard self.session === session else { return }
        self.session = nil
        activity.recorder(recording: false, saving: false)
        publish(VoiceRecordingStatus(outcome: outcome))
    }

    // MARK: Recording

    private func receive(_ chunk: [Float], _ session: Session) {
        guard self.session === session, let sink = session.sink else { return }
        let room = limits.longestSamples - session.samples
        guard room > 0, !chunk.isEmpty else { return }
        let part = chunk.count > room ? Array(chunk.prefix(room)) : chunk
        sink.append(part.map(Self.int16))
        session.samples += part.count
        session.meter.add(part)
        publish(
            VoiceRecordingStatus(
                phase: session.finish == nil ? .recording : .saving, note: session.note,
                elapsedMs: Self.milliseconds(session.samples), level: session.meter.level))

        if let failure = sink.failure {
            requestEnd(session, Self.reason(failure))
        } else if session.samples >= limits.longestSamples {
            requestEnd(session, .limit)
        } else if sink.unsavedSamples <= limits.backlogSamples {
            session.overSince = nil
        } else if let since = session.overSince {
            if uptime() - since > limits.backlogGrace { requestEnd(session, .diskSlow) }
        } else {
            session.overSince = uptime()
        }
    }

    private func requestEnd(_ session: Session, _ reason: VoiceEndReason) {
        guard self.session === session, session.finish == nil else { return }
        session.finish = Task { await self.finish(session, reason) }
    }

    private func finish(_ session: Session, _ requested: VoiceEndReason) async {
        guard let input = session.input, let sink = session.sink, let note = session.note, let keys = session.keys
        else { return }
        activity.recorder(recording: false, saving: true)
        publish(
            VoiceRecordingStatus(
                phase: .saving, note: note, elapsedMs: Self.milliseconds(session.samples)))
        await input.stop()
        // Everything the microphone delivered is in the sink when this returns.
        await session.consume?.value
        // The capture is over: a meeting or a dictation may start while the rest is written.
        session.token.release()
        await sink.close()

        if session.discards {
            do {
                try await library.discard(note)
                return end(session, outcome: .discarded)
            } catch {
                logger.error("A discarded recording could not be removed; it is kept")
            }
        }
        var reason = requested
        var durationMs = Self.milliseconds(session.samples)
        if let failure = sink.failure {
            reason = Self.reason(failure)
            durationMs = await library.readableDurationMs(of: note, keys: keys)
        }
        do {
            try await library.endRecording(note, durationMs: durationMs, reason: reason)
        } catch {
            // The row still says "recording": the next maintenance pass closes it from the file.
            logger.error("A recording could not be marked as saved")
        }
        session.meter.finish()
        let buckets = (durationMs + VoiceWaveform.bucketMs - 1) / VoiceWaveform.bucketMs
        do {
            try await library.saveWaveform(VoiceWaveform(peaks: Data(session.meter.peaks.prefix(buckets))), of: note)
        } catch {
            logger.error("The waveform of a voice note could not be saved")
        }
        logger.notice(
            "Voice note saved: \(durationMs / 1000, privacy: .public) s, \(reason.rawValue, privacy: .public)")
        let saved = Saved(
            note: note,
            discardIfNothingHeard: reason == .stopped && durationMs < limits.discardBelowMs
                && session.meter.stayedAtNoiseFloor)
        // Queued before the recorder is free again, so `busyReason` does not drop between the two.
        await onSaved(saved)
        end(session, outcome: .saved(reason))
    }

    // MARK: Values

    private func publish(_ new: VoiceRecordingStatus) {
        status = new
        statuses.send(new)
    }

    private static func reason(_ failure: VoiceWriteFailure) -> VoiceEndReason {
        failure == .diskFull ? .diskFull : .writeFailed
    }

    private static func milliseconds(_ samples: Int) -> Int { samples * 1000 / AudioFormat.sampleRate }

    private static func int16(_ sample: Float) -> Int16 {
        sample.isFinite ? Int16(max(-1, min(1, sample)) * 32_767) : 0
    }
}
