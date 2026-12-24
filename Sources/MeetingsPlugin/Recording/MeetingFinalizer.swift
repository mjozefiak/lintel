import Foundation
import LintelAudio
import LintelSpeech
import OSLog

/// What the finalizer did for one meeting. Carries no text and no audio, so it can be logged and shown.
enum DiarizationOutcome: Equatable, Sendable {
    /// Speakers were recognised (`speaker_mode = diarized`).
    case diarized(speakers: Int)
    /// The recognition did not run or did not finish; the transcript got "Ja / Inni" by track, or the one
    /// neutral "Mówca 1" when only the microphone spoke (`speaker_mode = channels` either way; the meeting
    /// window shows the banner for that mode). `reason` says why. One exception: a meeting that already has speakers
    /// outside `channels` mode keeps them and its `speaker_mode`.
    case fallback(Reason)
    /// Diarization is off in Settings (`speaker_mode = none`; speakers an earlier run left stay as they are).
    case disabled
    /// The task was cancelled (the app is quitting). Nothing was written; the meeting stays `processing` and
    /// its spool is kept so that a later run can finish the job.
    case cancelled
    /// Nothing to label (no segments).
    case nothingToLabel

    enum Reason: Equatable, Sendable {
        case modelMissing
        case overBudget
        case insufficientMemory
        case timedOut
        case failed
        case spoolUnavailable
    }
}

/// Runs after the transcript is complete and before the meeting becomes `ready` (the `beforeReady` hook of
/// `MeetingSession`): diarize each track from its spool, assign speakers, write them, then run the language
/// repair (`LanguageRepair`) on every path that leaves a transcript. Whatever happens, the
/// transcript stays: a failure, a missing model, a track over the memory budget, a machine without enough free
/// memory for the track's length or a track over the time limit end in a fallback plan, never
/// in an error that would stop the meeting from becoming `ready`. The session deletes the spool afterwards, so
/// the spool goes only after a success or a deliberate fallback. A later run that recognises nobody (a fallback, or
/// diarization off) never costs a meeting the speakers it has; see `writeUnrecognised`. A
/// cancelled task is neither: it returns `.cancelled`, writes nothing, and the session leaves the meeting
/// `processing`/`incomplete` with its spool.
/// A track that fails with `failed` is retried once (a transient Core ML error) before the fallback; the time
/// limit covers the whole path, both attempts included.
struct MeetingFinalizer: Sendable {
    let store: MeetingsStore
    let keys: MeetingKeys
    let spool: SpoolStorage
    /// `plugins.meetings.diarization`, read when the finalizer runs.
    let isEnabled: @Sendable () -> Bool
    /// The folder `ModelManager` installed the diarization package in; `nil` when it is not installed.
    let modelFolder: @Sendable () async -> URL?
    let makeDiarizer: @Sendable (URL) -> any Diarizer
    let budget: DiarizationBudget
    /// Free memory reported by the machine before any model is loaded; the app passes
    /// `DiarizationMemory.availableBytes`, tests pass `.max` unless they check the memory fallback.
    let availableMemory: @Sendable () -> UInt64
    /// The sleep behind the per-track time limit. The default waits on `Clock.suspending`, whose time does not
    /// advance while the Mac sleeps, so a limit does not expire after the lid was closed; tests inject
    /// `TestClock.sleeper`.
    let sleep: @Sendable (Duration) async throws -> Void
    let onOutcome: @Sendable (Int64, DiarizationOutcome) -> Void
    /// The language repair that runs after the speaker step (spec `2026-11-23-automatic-language-detection`,
    /// step 2.4); `nil` runs none.
    let languageRepair: LanguageRepair?
    let logger: Logger

    init(
        store: MeetingsStore, keys: MeetingKeys, spool: SpoolStorage, isEnabled: @escaping @Sendable () -> Bool,
        modelFolder: @escaping @Sendable () async -> URL?,
        makeDiarizer: @escaping @Sendable (URL) -> any Diarizer = { FluidDiarizer(modelFolder: $0) },
        budget: DiarizationBudget = DiarizationBudget(),
        availableMemory: @escaping @Sendable () -> UInt64,
        sleep: @escaping @Sendable (Duration) async throws -> Void = {
            try await Task.sleep(for: $0, clock: .suspending)
        },
        onOutcome: @escaping @Sendable (Int64, DiarizationOutcome) -> Void = { _, _ in },
        languageRepair: LanguageRepair? = nil,
        logger: Logger = Logger(subsystem: "com.lintelapp", category: "meetings")
    ) {
        self.store = store
        self.keys = keys
        self.spool = spool
        self.isEnabled = isEnabled
        self.modelFolder = modelFolder
        self.makeDiarizer = makeDiarizer
        self.budget = budget
        self.availableMemory = availableMemory
        self.sleep = sleep
        self.onOutcome = onOutcome
        self.languageRepair = languageRepair
        self.logger = logger
    }

    /// The closure for `MeetingSession(beforeReady:)`.
    var hook: @Sendable (Int64, UUID) async -> Void {
        { id, uuid in
            let outcome = await self.run(meetingID: id, uuid: uuid)
            // A cancelled diarization (also one reported as a `CancellationError` by the engine alone) must stop
            // the session from marking the meeting ready: the session reads this task's cancellation flag.
            if outcome == .cancelled { withUnsafeCurrentTask { $0?.cancel() } }
        }
    }

    @discardableResult
    func run(meetingID: Int64, uuid: UUID) async -> DiarizationOutcome {
        let outcome = await finalize(meetingID: meetingID, uuid: uuid)
        // After the speakers, before `ready`, while the spool still exists. Its own cancellation leaves the task
        // cancelled, so the session keeps the meeting `processing` with its spool, as for a cancelled diarization.
        if let languageRepair, outcome.leavesTranscriptToRepair, !Task.isCancelled {
            await languageRepair.run(meetingID: meetingID, uuid: uuid)
        }
        onOutcome(meetingID, outcome)
        return outcome
    }

    private func finalize(meetingID: Int64, uuid: UUID) async -> DiarizationOutcome {
        let segments: [SegmentRef]
        do {
            segments = try store.segmentRefs(meetingID: meetingID)
        } catch {
            logger.error("Diarization: the segments could not be read")
            return .fallback(.failed)
        }
        guard !segments.isEmpty else { return .nothingToLabel }
        guard isEnabled() else {
            writeUnrecognised(SpeakerAssigner.none(), meetingID: meetingID)
            return .disabled
        }
        guard let folder = await modelFolder() else {
            logger.notice("Diarization skipped: the model is not installed")
            return fallback(.modelMissing, segments: segments, meetingID: meetingID)
        }
        let channels = [AudioChannel.mic, .system].filter { channel in
            segments.contains { $0.channel == channel }
        }
        let longestTrack = longestTrackDuration(of: channels, uuid: uuid)
        guard availableMemory() >= budget.requiredMemoryBytes(forTrackDuration: longestTrack) else {
            logger.notice("Diarization skipped: not enough available memory for the track length")
            return fallback(.insufficientMemory, segments: segments, meetingID: meetingID)
        }

        let diarizer = makeDiarizer(folder)
        var spans: [AudioChannel: [DiarizedSpan]] = [:]
        var failure: DiarizationOutcome.Reason?
        var cancelled = false
        for channel in channels {
            let limit = budget.requiredTimeLimit(forTrackDuration: trackDuration(of: channel, uuid: uuid))
            do {
                spans[channel] = try await Self.withTimeLimit(limit, sleep: sleep) {
                    try await self.diarizeWithRetry(channel, uuid: uuid, with: diarizer)
                }
            } catch is CancellationError {
                cancelled = true
            } catch let error as DiarizationError {
                logger.error("Diarization of the \(channel.rawValue, privacy: .public) track failed")
                switch error {
                case .modelsUnavailable: failure = .modelMissing
                case .overBudget: failure = .overBudget
                case .insufficientMemory: failure = .insufficientMemory
                case .timedOut: failure = .timedOut
                case .failed: failure = .failed
                }
            } catch is SpoolError {
                logger.error("Diarization: the \(channel.rawValue, privacy: .public) spool could not be read")
                failure = .spoolUnavailable
            } catch {
                logger.error("Diarization of the \(channel.rawValue, privacy: .public) track failed")
                failure = .failed
            }
            if failure != nil || cancelled || Task.isCancelled { break }
        }
        // Released right after use, on every path: the models are the large part of the memory.
        await diarizer.release()
        if cancelled || Task.isCancelled {
            logger.notice("Diarization cancelled; the meeting and its audio are left as they are")
            return .cancelled
        }
        if let failure { return fallback(failure, segments: segments, meetingID: meetingID) }

        let plan = SpeakerAssigner.diarized(segments: segments, spans: spans)
        guard apply(plan, meetingID: meetingID, modelID: diarizer.modelID) else {
            logger.error("Diarization: the new speakers could not be written")
            return fallback(.failed, segments: segments, meetingID: meetingID)
        }
        // Speaker names (spec `2026-11-25-meeting-speaker-names`, order of the finalization): the names the user gave,
        // confirmed or rejected survived the new plan (`applySpeakerPlan` carries them), and the owner's speaker is
        // named by `selfName` when the notes are written. The sources that exist only now go here, before the
        // meeting becomes ready: the platform's samples (F2) and the calendar (F3), through
        // `MeetingSpeakerNames.refresh(pass: nil)`. The conversation (F1) runs in the notes job, on the notes' own
        // writer, so a meeting never waits for a model here.
        logger.notice("Diarization finished: \(plan.speakers.count, privacy: .public) speakers")
        return .diarized(speakers: plan.speakers.count)
    }

    /// A track's length from the size of its spool file alone (the file is encrypted and not read yet). A
    /// missing file counts as zero; reading it fails afterwards with `spoolUnavailable`.
    private func trackDuration(of channel: AudioChannel, uuid: UUID) -> Duration {
        guard let track = SpoolTrack(rawValue: channel.rawValue) else { return .zero }
        var info = stat()
        guard lstat(spool.file(for: uuid, track: track).path, &info) == 0 else { return .zero }
        let samples = SpoolFormat.samples(fileSize: Int(info.st_size))
        return .seconds(Double(samples) / Double(SpoolFormat.sampleRate))
    }

    /// The longest track that has transcript segments; the free-memory requirement is sized for it, while the
    /// time limit applies to each track's own length.
    private func longestTrackDuration(of channels: [AudioChannel], uuid: UUID) -> Duration {
        channels.map { trackDuration(of: $0, uuid: uuid) }.max() ?? .zero
    }

    /// One retry of a `failed` run (a transient Core ML error); every other error is final.
    private func diarizeWithRetry(_ channel: AudioChannel, uuid: UUID, with diarizer: any Diarizer) async throws
        -> [DiarizedSpan]
    {
        do {
            return try await diarize(channel, uuid: uuid, with: diarizer)
        } catch DiarizationError.failed {
            try Task.checkCancellation()
            logger.notice("Diarization of the \(channel.rawValue, privacy: .public) track failed; trying once more")
            return try await diarize(channel, uuid: uuid, with: diarizer)
        }
    }

    private func diarize(_ channel: AudioChannel, uuid: UUID, with diarizer: any Diarizer) async throws
        -> [DiarizedSpan]
    {
        guard let track = SpoolTrack(rawValue: channel.rawValue) else { throw DiarizationError.failed }
        let reader = try SpoolReader(file: spool.file(for: uuid, track: track), meeting: uuid, track: track, keys: keys)
        return try await diarizer.diarize(reader, maximumSamples: budget.maximumSamplesPerTrack)
    }

    /// Runs one track, all attempts of `diarizeWithRetry` included, under the budget's wall-clock limit (on the
    /// injected sleeper; the app's default suspends while the Mac sleeps). The limit bounds a slow run; it does
    /// not end a real hang. The timeout throws `timedOut` and cancels the work, and the task group waits for it
    /// to finish because the work still holds memory, so the fallback is written only then and the recording
    /// gate stays held until then. FluidAudio checks cancellation between chunks while reading and around the
    /// engine call, so a run that reacts to cancellation stops within the limit; its clustering stage (AHC and
    /// VBx) does not check cancellation and took about 32.5 s at 3 h, so the fallback can arrive that long after
    /// the limit. A diarizer that never checks cancellation blocks the next recording until it returns, as
    /// before LIN-119.
    private static func withTimeLimit<T: Sendable>(
        _ limit: Duration, sleep: @escaping @Sendable (Duration) async throws -> Void,
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await sleep(limit)
                throw DiarizationError.timedOut
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw DiarizationError.timedOut }
            return result
        }
    }

    private func fallback(_ reason: DiarizationOutcome.Reason, segments: [SegmentRef], meetingID: Int64)
        -> DiarizationOutcome
    {
        logger.notice("Diarization fallback: \(reason.logCode.rawValue, privacy: .public)")
        writeUnrecognised(SpeakerAssigner.channels(segments: segments), meetingID: meetingID)
        return .fallback(reason)
    }

    /// Writes a plan that recognised nobody: the track labels of a fallback, or no speakers with diarization off.
    /// An earlier finalization may have left speakers with the user's decisions, and this one would replace them
    /// (the audio goes afterwards). So it writes only where there are none, or track labels over track labels
    /// (`channels`), which carries the typed and refused names and labels the segments added since. When that cannot
    /// be read, nothing is written. A segment added since a kept run has no speaker.
    private func writeUnrecognised(_ plan: SpeakerPlan, meetingID: Int64) {
        guard
            let speakers = try? store.speakerCount(meetingID: meetingID),
            let mode = try? store.speakerMode(of: meetingID),
            speakers == 0 || (mode == .channels && plan.mode == .channels)
        else {
            logger.notice("Diarization: the speakers the meeting has are left as they are")
            return
        }
        if !apply(plan, meetingID: meetingID, modelID: nil) {
            logger.error("Diarization: the fallback labels could not be written")
        }
    }

    private func apply(_ plan: SpeakerPlan, meetingID: Int64, modelID: String?) -> Bool {
        do {
            try store.applySpeakerPlan(plan, meetingID: meetingID, diarizationModelID: modelID)
            return true
        } catch {
            return false
        }
    }
}

extension DiarizationOutcome {
    /// Every path that leaves a transcript gets the language repair: diarized, diarization off and the fallbacks.
    /// Not a cancelled run (the meeting stays `processing`), an empty transcript, or a spool that cannot be read.
    var leavesTranscriptToRepair: Bool {
        switch self {
        case .diarized, .disabled: true
        case .fallback(let reason): reason != .spoolUnavailable
        case .cancelled, .nothingToLabel: false
        }
    }
}

extension DiarizationOutcome.Reason {
    /// Closed codes for the logs (no meeting content): one per fallback reason, so a timeout can be told apart
    /// from a failed run.
    enum LogCode: String, Sendable {
        case modelMissing
        case overBudget
        case insufficientMemory
        case timedOut
        case failed
        case spoolUnavailable
    }

    var logCode: LogCode {
        switch self {
        case .modelMissing: .modelMissing
        case .overBudget: .overBudget
        case .insufficientMemory: .insufficientMemory
        case .timedOut: .timedOut
        case .failed: .failed
        case .spoolUnavailable: .spoolUnavailable
        }
    }
}
