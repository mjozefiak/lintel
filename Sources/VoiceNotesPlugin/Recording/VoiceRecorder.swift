import Foundation
import LintelAudio
import LintelCore
import LintelPersistence
import LintelSpeech
import os

/// Records one voice note at a time into an encrypted file (spec `2026-12-23-voice-notes`, "Recording").
///
/// The order is fixed: the claim before the microphone, the row before the first frame, the microphone closed before
/// the claim is given back. Audio goes to disk through `VoiceSpoolSink` and nothing here waits for a speech model.
///
/// **What removes a recording here:** a start that never captured anything (its empty row goes), also one ended by
/// hand or by a quit before the first sample, and `discard()`, also while the recording is being saved. Every other
/// ending keeps the audio, also a failed write: the file is readable up to its last full frame.
///
/// **What does not answer holds nothing up for long:** each step before the microphone, the microphone's start and
/// stop, the closing of the file and the database at the end each have a limit. A step that answers too late opens
/// nothing and what it made is removed. The claim comes back only when the microphone is really closed, and the row
/// of a file that is still being written stays "recording" until it is (or until the next start of the app recovers
/// it). The one wait with no limit is the permission prompt, which a person answers and a stop gives up.
///
/// Device names, words and titles never reach a log.
actor VoiceRecorder {
    struct Limits: Sendable {
        /// The longest note on the clock: 20 minutes, then it ends and saves itself (Q3).
        var longest: Duration = .seconds(20 * 60)
        /// The file never grows past this, whatever the clock says.
        var longestSamples = 20 * 60 * AudioFormat.sampleRate
        /// A microphone that gives no sample at all for this long is lost; one that gives only zeros for this long
        /// is reported.
        var silentAfter: Duration = .seconds(10)
        var startLimit: Duration = .seconds(10)
        var stopLimit: Duration = .seconds(2)
        var closeLimit: Duration = .seconds(5)
        /// Each step before the microphone (the model, the free space, the database and its key, the file) and the
        /// database at the end.
        var stepLimit: Duration = .seconds(10)
        /// More than this captured and not on disk ends the recording: the disk is taken for broken. Until then a
        /// slow disk only means that audio waits in memory (60 s are 2 MB).
        var backlogSamples = 60 * AudioFormat.sampleRate
        var minimumFreeBytes: Int64 = 200_000_000
        /// A silent recording shorter than this, ended by hand, may be discarded.
        var discardBelowMs = 30_000
        /// How far the audio may fall behind the clock and still count as all of it.
        var clockTolerance: Duration = .seconds(1)
    }

    struct Parts: Sendable {
        var claim: RecordingClaim
        var authorizer: any MicrophoneAuthorizer
        var hasSpeechModel: @Sendable () async -> Bool
        var makeInput: @Sendable () -> any AudioInput
        var freeSpace: @Sendable (URL) throws -> Int64
        var makeWriter: @Sendable (SpoolStorage, UUID, MasterKeys) throws -> any VoiceAudioWriter
        /// The row of a new recording (`VoiceNotesLibrary.beginRecording`); a seam for a database that is slow.
        var beginRecording: @Sendable (VoiceNotesLibrary) async throws -> (uuid: UUID, keys: MasterKeys) = {
            try await $0.beginRecording(autoArrange: false)
        }
        /// Runs when the end of a recording is in the database (a seam for tests).
        var stored: @Sendable () async -> Void = {}
        /// Shut while the plugin stops and for good once the app quits: nothing starts then.
        var gate = VoiceGate()
    }

    /// A recording that was saved, for the transcriber.
    struct Saved: Sendable, Equatable {
        var note: UUID
        /// Ended by hand, short, with all the audio the clock expects and never louder than the noise floor but not
        /// all zeros: discarded if the detector finds no speech.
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
        /// The microphone is still opening or closing: the claim is given back by whoever waits for it.
        var keepsClaim = false
        var note: UUID?
        var keys: MasterKeys?
        var input: (any AudioInput)?
        var fallback: InputFallback?
        var sink: VoiceSpoolSink?
        var meter = VoiceLevelMeter()
        var samples = 0
        /// Times on the injected clock: the microphone's start, the end that was asked for, the last chunk and the
        /// last chunk with any sound in it.
        var startedAt: Duration = .zero
        var endedAt: Duration?
        var audioAt: Duration = .zero
        var soundAt: Duration = .zero
        /// Ten seconds of zeros.
        var isSilent = false
        var watch: Task<Void, Never>?
        var consume: Task<Void, Never>?
        var finish: Task<Void, Never>?

        init(token: RecordingClaim.Token) {
            self.token = token
        }
    }

    /// What became of a recording whose audio is closed.
    private struct Stored: Sendable {
        var outcome: VoiceRecordingOutcome
        /// Set when the note is there and waits for its words.
        var saved: Saved?
    }

    nonisolated let statuses = VoiceBroadcast<VoiceRecordingStatus>()
    private let library: VoiceNotesLibrary
    private let parts: Parts
    private let limits: Limits
    private let activity: VoiceActivity
    private let clock: any Clock<Duration>
    /// Time since the recorder was made, on the injected clock.
    private let uptime: @Sendable () -> Duration
    private let logger: Logger
    /// Hands a saved note to the transcriber. It returns at once, so nothing comes between the last look at a
    /// discard and the end of the recording.
    private let onSaved: @Sendable (Saved) -> Void
    private var session: Session?
    private var isClosed = false
    /// Recordings that are over while their file is still being written, until their row is finished.
    private var closing: [UUID: Task<Void, Never>] = [:]
    /// `shutDown` waits for such a file (tests wait on it).
    private(set) var waitsForFiles = false
    private(set) var status = VoiceRecordingStatus()

    init(
        library: VoiceNotesLibrary, parts: Parts, limits: Limits = Limits(), activity: VoiceActivity,
        clock: any Clock<Duration>, logger: Logger, onSaved: @escaping @Sendable (Saved) -> Void
    ) {
        self.library = library
        self.parts = parts
        self.limits = limits
        self.activity = activity
        self.clock = clock
        uptime = Self.uptime(of: clock)
        self.logger = logger
        self.onSaved = onSaved
    }

    static func uptime(of clock: any Clock<Duration>) -> @Sendable () -> Duration {
        func since<C: Clock>(_ clock: C) -> @Sendable () -> Duration where C.Duration == Duration {
            let start = clock.now
            return { start.duration(to: clock.now) }
        }
        return since(clock)
    }

    /// Samples taken from the microphone by the running recording (tests wait on it).
    var capturedSamples: Int { session?.samples ?? 0 }
    /// A stop, or a discard, has reached the recording (tests wait on these).
    var stopAsked: Bool { session?.stopAsked != nil }
    var discards: Bool { session?.discards ?? false }

    // MARK: Commands

    /// The shortcut: starts, or ends and saves. Nothing while the last recording is being saved, and `false` then,
    /// so the pill can say it.
    @discardableResult
    func toggle() async -> Bool {
        if session == nil {
            await start()
        } else if session?.finish != nil {
            return false
        } else {
            await stop()
        }
        return true
    }

    /// Returns when the recording runs, or did not start (`status.outcome`).
    func start() async {
        guard session == nil, !isClosed, !parts.gate.isShut else { return }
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

    /// Removes the recording being made, also while it is being saved.
    func discard() async {
        guard let session else { return }
        guard session.touchesDisk else { return end(session, outcome: .discarded) }
        session.discards = true
        await ask(session, toStop: .stopped)
    }

    /// The plugin is switched off or the app quits: the file is closed and nothing new starts. What an earlier
    /// recording still has to write is waited for too, within the caller's limit.
    func shutDown() async {
        isClosed = true
        await stop(reason: .closed)
        for file in closing.values {
            waitsForFiles = true
            await file.value
        }
        waitsForFiles = false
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

    // MARK: Waiting

    /// What `task` gives within `limit`, or `nil`. An answer that comes later goes to `late`, which undoes what it
    /// did: a step that was given up on opens and leaves nothing.
    private func answer<Value: Sendable>(
        of task: Task<Value, Never>, within limit: Duration,
        late: @escaping @Sendable (Value) async -> Void = { _ in }
    ) async -> Value? {
        if let value = await withDeadline(limit, clock: clock, { await task.value }) { return value }
        Task.detached { await late(await task.value) }
        return nil
    }

    /// Blocking file work on a thread of its own: a disk that does not answer stops neither the recorder nor a
    /// thread that other tasks need.
    private static func onFileThread<Value: Sendable>(
        _ work: @escaping @Sendable () -> Value
    ) -> Task<Value, Never> {
        Task.detached {
            await withCheckedContinuation { (continuation: CheckedContinuation<Value, Never>) in
                DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: work()) }
            }
        }
    }

    /// Removes the note of a recording; `nil` when the database did not answer in time (it is removed when it does).
    private func remove(_ note: UUID) async -> DiscardOutcome? {
        let library = library
        let removing = Task { await library.discard(note) }
        return await answer(of: removing, within: limits.stepLimit)
    }

    // MARK: Starting

    private func open(_ session: Session) async {
        if parts.authorizer.status() == .notDetermined { _ = await parts.authorizer.requestAccess() }
        guard self.session === session else { return }
        guard parts.authorizer.status() == .granted else { return end(session, outcome: .refused(.microphoneDenied)) }

        let parts = parts
        let library = library
        let looking = Task { await parts.hasSpeechModel() }
        let hasModel = await answer(of: looking, within: limits.stepLimit)
        guard self.session === session else { return }
        guard let hasModel else { return giveUp(session, step: "model") }
        guard hasModel else { return end(session, outcome: .refused(.noSpeechModel)) }

        let root = library.spool.root
        let measuring = Self.onFileThread { try? parts.freeSpace(root) }
        let measured = await answer(of: measuring, within: limits.stepLimit)
        guard self.session === session else { return }
        guard let measured else { return giveUp(session, step: "disk") }
        guard let free = measured, free >= limits.minimumFreeBytes else {
            return end(session, outcome: .refused(.lowDisk))
        }

        session.touchesDisk = true
        let beginning = Task { () -> Result<(uuid: UUID, keys: MasterKeys), any Error> in
            do { return .success(try await parts.beginRecording(library)) } catch { return .failure(error) }
        }
        let begun = await answer(of: beginning, within: limits.stepLimit) { late in
            if case .success(let made) = late { _ = await library.discard(made.uuid) }
        }
        guard let begun else {
            // The library looks for this before and after it writes the row.
            beginning.cancel()
            return giveUp(session, step: "database")
        }
        let note: UUID
        let keys: MasterKeys
        switch begun {
        case .success(let made): (note, keys) = made
        case .failure(let error):
            logger.error("A voice note could not be started: \(String(describing: type(of: error)), privacy: .public)")
            return end(session, outcome: .refused(.libraryUnavailable))
        }
        session.note = note
        session.keys = keys
        guard session.stopAsked == nil else { return await abandon(session, refusal: nil) }

        let making = Self.onFileThread { Result { try parts.makeWriter(library.spool, note, keys) } }
        let made = await answer(of: making, within: limits.stepLimit) { late in
            guard case .success(let writer) = late else { return }
            try? writer.close()
            // The file may have appeared after its note was removed.
            library.removeUnusedAudio(of: note)
        }
        guard let made else {
            logger.error("The audio file of a voice note was not created in time")
            return await abandon(session, refusal: .timedOut)
        }
        let sink: VoiceSpoolSink
        switch made {
        case .success(let writer): sink = VoiceSpoolSink(writer: writer)
        case .failure(let error):
            logger.error("The audio file of a voice note could not be created")
            let full = VoiceWriteFailure(error) == .diskFull
            return await abandon(session, refusal: full ? .lowDisk : .libraryUnavailable)
        }
        guard session.stopAsked == nil else {
            _ = await close(sink)
            return await abandon(session, refusal: nil)
        }
        let input = parts.makeInput()
        // Weak: the capture keeps this handler and the session keeps the capture.
        (input as? any InputFallbackReporting)?.setFallbackHandler { [weak self, weak session] fallback in
            Task { if let session { await self?.fallbackChanged(fallback, session) } }
        }
        guard let stream = await start(input, of: session) else {
            _ = await close(sink)
            return await abandon(session, refusal: .microphoneUnavailable)
        }
        session.input = input
        session.sink = sink
        session.fallback = (input as? any InputFallbackReporting)?.fallback
        session.startedAt = uptime()
        session.audioAt = session.startedAt
        session.soundAt = session.startedAt
        session.consume = Task {
            for await chunk in stream { self.receive(chunk, session) }
            // Only a capture that ended by itself gets here first: a stop asks for the end before it closes it.
            self.requestEnd(session, .microphoneLost)
        }
        session.watch = Task { await self.watch(session) }
        publishRunning(session)
        if let reason = session.stopAsked { requestEnd(session, reason) }
    }

    /// The microphone's stream, or `nil` when it did not start in time or at all. One that opens too late is closed
    /// again and keeps its place in the claim until then.
    private func start(_ input: any AudioInput, of session: Session) async -> AsyncStream<[Float]>? {
        // Detached: a start that blocks must not block the recorder.
        let starting = Task.detached { () -> Result<AsyncStream<[Float]>, any Error> in
            do {
                return .success(try await input.start(onLevel: { _ in }))
            } catch {
                return .failure(error)
            }
        }
        switch await withDeadline(limits.startLimit, clock: clock, { await starting.value }) {
        case .success(let stream)?:
            return stream
        case .failure(let error)?:
            let code = (error as? CaptureError)?.description ?? "other"
            logger.error("The microphone did not start: \(code, privacy: .public)")
        case nil:
            logger.error("The microphone did not start in time")
            session.keepsClaim = true
            let token = session.token
            Task.detached {
                if case .success = await starting.value { await input.stop() }
                token.release()
            }
        }
        return nil
    }

    /// A step before the row existed did not answer: there is nothing to take back.
    private func giveUp(_ session: Session, step: StaticString) {
        logger.error("A voice note did not start in time: \(String(describing: step), privacy: .public)")
        end(session, outcome: session.discards ? .discarded : .refused(.timedOut))
    }

    /// A start that never captured anything: its empty row and file go.
    private func abandon(_ session: Session, refusal: VoiceRecordingRefusal?) async {
        if let note = session.note, await remove(note) == .kept {
            // The row stays and a later pass closes it as an empty note.
            logger.error("The row of a recording that did not start could not be removed")
        }
        end(session, outcome: session.discards ? .discarded : refusal.map(VoiceRecordingOutcome.refused))
    }

    private func end(_ session: Session, outcome: VoiceRecordingOutcome?) {
        session.watch?.cancel()
        if !session.keepsClaim { session.token.release() }
        guard self.session === session else { return }
        self.session = nil
        activity.recorder(recording: false, saving: false)
        publish(
            VoiceRecordingStatus(
                note: session.note, outcome: outcome, inputFallback: session.fallback,
                silentInput: outcome != nil && session.sink != nil && session.meter.loudest == 0))
    }

    // MARK: Recording

    private func receive(_ chunk: [Float], _ session: Session) {
        guard self.session === session, let sink = session.sink else { return }
        let room = limits.longestSamples - session.samples
        guard room > 0, !chunk.isEmpty else { return }
        let part = chunk.count > room ? Array(chunk.prefix(room)) : chunk
        // Refused once the file is being closed: what a slow microphone still delivers is not part of the recording.
        guard sink.append(part.map(Self.int16)) else { return }
        session.samples += part.count
        session.meter.add(part)
        session.audioAt = uptime()
        if part.contains(where: { $0 != 0 }) {
            session.soundAt = session.audioAt
            session.isSilent = false
        }
        publishRunning(session)

        if let failure = sink.failure {
            requestEnd(session, Self.reason(failure))
        } else if session.samples >= limits.longestSamples {
            requestEnd(session, .limit)
        } else if sink.unsavedSamples > limits.backlogSamples {
            requestEnd(session, .diskSlow)
        }
    }

    /// Once a second on the clock: what no arriving audio would say. The length limit, a microphone that gives
    /// nothing, and one that gives only zeros.
    private func watch(_ session: Session) async {
        while self.session === session, session.finish == nil {
            do { try await clock.sleep(for: .seconds(1)) } catch { return }
            guard self.session === session, session.finish == nil else { return }
            let now = uptime()
            if now - session.startedAt >= limits.longest {
                requestEnd(session, .limit)
            } else if now - session.audioAt >= limits.silentAfter {
                logger.error("The microphone delivers nothing: the recording is ended and saved")
                requestEnd(session, .microphoneLost)
            } else if !session.isSilent, now - session.soundAt >= limits.silentAfter {
                session.isSilent = true
                logger.notice("The microphone delivers only silence")
                publishRunning(session)
            }
        }
    }

    private func fallbackChanged(_ fallback: InputFallback?, _ session: Session) {
        guard self.session === session, session.sink != nil else { return }
        session.fallback = fallback
        publishRunning(session)
    }

    private func requestEnd(_ session: Session, _ reason: VoiceEndReason) {
        guard self.session === session, session.finish == nil else { return }
        session.endedAt = uptime()
        session.watch?.cancel()
        session.finish = Task { await self.finish(session, reason) }
    }

    // MARK: Saving

    private func finish(_ session: Session, _ requested: VoiceEndReason) async {
        guard let input = session.input, let sink = session.sink, let note = session.note, let keys = session.keys
        else { return }
        activity.recorder(recording: false, saving: true)
        publish(
            VoiceRecordingStatus(
                phase: .saving, note: note, elapsedMs: Self.milliseconds(session.samples),
                inputFallback: session.fallback, silentInput: session.isSilent))
        await closeMicrophone(input, of: session)
        let stillClosing = await close(sink)

        // The user's own discard goes before anything that waits for a file that is still being written.
        if session.discards {
            switch await remove(note) {
            case .removed, .pending: return end(session, outcome: .discarded)
            case .kept: logger.error("A discarded recording could not be removed; it is saved")
            case nil: return end(session, outcome: .discardFailed)
            }
        }
        // Ended by hand or by a quit before the first sample (two quick presses of the shortcut): no empty note.
        if session.samples == 0, requested == .stopped || requested == .closed {
            switch await remove(note) {
            case .removed, .pending: return end(session, outcome: session.discards ? .discarded : nil)
            case .kept, nil: break
            }
        }
        session.meter.finish()
        // A file that is still being written is no reason of its own: the recording ended for what was asked, and a
        // write that fails later replaces that (`store`).
        let storing = Task {
            // The row stays "recording" until the file is closed, so nothing reads a part of it as the whole.
            await stillClosing?.value
            return await self.store(session, requested, note: note, keys: keys, sink: sink)
        }
        var inTime: Stored?
        if stillClosing == nil {
            inTime = await answer(of: storing, within: limits.stepLimit)
            if inTime == nil { logger.error("The database did not take the end of a voice note in time") }
        } else {
            logger.error("The audio file of a voice note did not close in time")
        }
        guard let inTime else {
            // The note is finished when the file and the database answer, or recovered by the next start of the app.
            let late = Task { await self.handOver(await storing.value, of: session, note: note) }
            if stillClosing != nil { keepUntilWritten(late, of: note) }
            let reason = sink.failure.map(Self.reason) ?? requested
            return end(session, outcome: session.discards ? .discardFailed : .saved(reason))
        }
        let stored = await settle(inTime, of: session, note: note)
        // No await from here to the end of the recording: a discard that comes later finds none.
        if let saved = stored.saved { onSaved(saved) }
        end(session, outcome: stored.outcome)
    }

    /// Until then an update is held back and a quit or a switch-off waits (`shutDown`).
    private func keepUntilWritten(_ late: Task<Void, Never>, of note: UUID) {
        activity.writingFile(1)
        closing[note] = Task {
            await late.value
            self.closing[note] = nil
            self.activity.writingFile(-1)
        }
    }

    /// A recording whose end the recorder did not wait for.
    private func handOver(_ stored: Stored, of session: Session, note: UUID) async {
        if let saved = await settle(stored, of: session, note: note).saved { onSaved(saved) }
    }

    /// A discard that came while the recording was being saved.
    private func settle(_ stored: Stored, of session: Session, note: UUID) async -> Stored {
        guard session.discards, stored.saved != nil else { return stored }
        switch await remove(note) {
        case .removed, .pending: return Stored(outcome: .discarded)
        case .kept:
            logger.error("A discarded recording could not be removed; it is saved")
            return Stored(outcome: .discardFailed, saved: stored.saved)
        // Nothing of it goes to a model while its removal is still on the way.
        case nil: return Stored(outcome: .discardFailed)
        }
    }

    /// Returns when the microphone is closed and what it delivered is in the sink, or after `stopLimit`. Then the
    /// file takes what it has and the claim comes back when the microphone really closes.
    private func closeMicrophone(_ input: any AudioInput, of session: Session) async {
        let closing = Task.detached { await input.stop() }
        let consume = session.consume
        let drained: Void? = await withDeadline(limits.stopLimit, clock: clock) {
            await closing.value
            await consume?.value
        }
        guard drained == nil else { return session.token.release() }
        logger.error("The microphone did not close in time")
        session.keepsClaim = true
        consume?.cancel()
        let token = session.token
        Task.detached {
            await closing.value
            token.release()
        }
    }

    /// `nil` when the file closed within `closeLimit`; else the closing, which goes on.
    private func close(_ sink: VoiceSpoolSink) async -> Task<Void, Never>? {
        sink.seal()
        let closing = Task.detached { await sink.close() }
        let closed: Void? = await withDeadline(limits.closeLimit, clock: clock) { await closing.value }
        return closed == nil ? closing : nil
    }

    /// The end of the row and the waveform, for a file that is closed.
    private func store(
        _ session: Session, _ requested: VoiceEndReason, note: UUID, keys: MasterKeys, sink: VoiceSpoolSink
    ) async -> Stored {
        var reason = requested
        var durationMs = Self.milliseconds(session.samples)
        if let failure = sink.failure {
            reason = Self.reason(failure)
            durationMs = await library.readableDurationMs(of: note, keys: keys)
        }
        do {
            guard try await library.endRecording(note, durationMs: durationMs, reason: reason) else {
                // Removed elsewhere, or the database is gone. The audio is left to the sweep, which removes it for a
                // removed note and sets it aside for one it does not know.
                logger.error("A recording had no row left to finish")
                return Stored(outcome: session.discards ? .discardFailed : .notSaved)
            }
        } catch {
            // The row still says "recording": the next maintenance pass closes it from the file.
            logger.error("A recording could not be marked as saved")
        }
        let buckets = (durationMs + VoiceWaveform.bucketMs - 1) / VoiceWaveform.bucketMs
        do {
            try await library.saveWaveform(VoiceWaveform(peaks: Data(session.meter.peaks.prefix(buckets))), of: note)
        } catch {
            logger.error("The waveform of a voice note could not be saved")
        }
        logger.notice(
            "Voice note saved: \(durationMs / 1000, privacy: .public) s, \(reason.rawValue, privacy: .public)")
        await parts.stored()
        return Stored(
            outcome: .saved(reason),
            saved: Saved(note: note, discardIfNothingHeard: mayDiscard(session, reason, durationMs: durationMs)))
    }

    /// "Nothing heard" may only be said of a microphone that worked the whole time: all the audio the clock expects,
    /// not all of it zeros.
    private func mayDiscard(_ session: Session, _ reason: VoiceEndReason, durationMs: Int) -> Bool {
        guard reason == .stopped, durationMs < limits.discardBelowMs, let endedAt = session.endedAt else {
            return false
        }
        let missing = endedAt - session.startedAt - .milliseconds(durationMs)
        return missing <= limits.clockTolerance && session.meter.loudest > 0 && session.meter.stayedAtNoiseFloor
    }

    // MARK: Values

    private func publish(_ new: VoiceRecordingStatus) {
        status = new
        statuses.send(new)
    }

    private func publishRunning(_ session: Session) {
        publish(
            VoiceRecordingStatus(
                phase: session.finish == nil ? .recording : .saving, note: session.note,
                elapsedMs: Self.milliseconds(session.samples), level: session.meter.level,
                inputFallback: session.fallback, silentInput: session.isSilent))
    }

    private static func reason(_ failure: VoiceWriteFailure) -> VoiceEndReason {
        failure == .diskFull ? .diskFull : .writeFailed
    }

    private static func milliseconds(_ samples: Int) -> Int { samples * 1000 / AudioFormat.sampleRate }

    private static func int16(_ sample: Float) -> Int16 {
        sample.isFinite ? Int16(max(-1, min(1, sample)) * 32_767) : 0
    }
}
