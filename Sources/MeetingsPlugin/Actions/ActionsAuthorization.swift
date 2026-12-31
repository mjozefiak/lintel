import Foundation
import LintelProviders
import LintelSpeech

/// Whether the job of one meeting may start a process or send a request now. Like the notes' authorization
/// (`ProviderNotesGenerator`) it keeps no answer: the policy, the settings and the meeting are read again at every
/// question (of `ProviderRunner.run`, and before every request to a server or generation on this Mac), the last one
/// directly before. It allows only the writer the policy gives now, so a job never goes on with another writer,
/// another model or another address than the one it was made for.
struct ActionsAuthorization: Sendable {
    let writer: ActionsWriter
    /// The release gate, `plugins.meetings.actionsEnabled` and, for a provider and a search nobody asked for,
    /// `plugins.meetings.notesEnabled`.
    let isOn: @Sendable () -> Bool
    /// The writer `ActionsWriterPolicy` gives for this meeting's notes now; `nil` when it names none.
    let currentWriter: @Sendable () async -> ActionsWriter?
    /// The meeting exists and is not in Recently deleted; `false` also when the library cannot say. It may wait for
    /// the database.
    var isMeetingLive: @Sendable () async -> Bool
    /// `false` once the app begins to quit or the plugin is switched off: nothing starts from then on.
    var mayStart: @Sendable () -> Bool = { true }
    /// The meeting still has the notes the job read; `false` also when the library cannot say. It may wait for the
    /// database. Asked only of a question asked again (`askingAgain`).
    var hasSameNotes: @Sendable () async -> Bool = { true }

    /// The authorization of the question asked again: the meeting must also still have the notes the job read, so a
    /// transcript with other notes does not go a second time.
    func askingAgain() -> ActionsAuthorization {
        var again = self
        again.isMeetingLive = { [isMeetingLive, hasSameNotes] in
            guard await isMeetingLive() else { return false }
            return await hasSameNotes()
        }
        return again
    }

    /// The meeting is asked first, because the database may be busy: the choice is read after that wait, so it is
    /// the user's answer at the moment the decision returns.
    func decision() async -> ProviderDecision {
        let isLive = await isMeetingLive()
        let chosen = await currentWriter()
        guard isOn() else { return .denied(.featureOff) }
        guard let chosen else { return .denied(.noConsent) }
        guard chosen == writer else {
            guard case .provider(let now) = chosen, case .provider(let then) = writer, now.provider == then.provider
            else { return .denied(.otherProvider) }
            return .denied(.otherModel)
        }
        return isLive && mayStart() ? .allowed : .denied(.withdrawn)
    }

    /// Asked by the writers on this Mac directly before a request or a generation.
    func isAllowed() async -> Bool {
        if case .allowed = await decision() { true } else { false }
    }
}

/// The only way an actions job sends anything off this Mac: a request through `ProviderRunner.run` with the job's own
/// authorization, in the `background` lane for the meeting and in `followUp` for the short questions after it.
struct ActionsProviderCall: Sendable {
    let runner: ProviderRunner
    let authorization: ActionsAuthorization
    var timeout: Duration = .seconds(600)
    var lane: ProviderLane = .background

    func run(_ messages: [ChatMessage]) async throws(ActionsDetectionFailure) -> GenerationResult {
        guard let request = request(messages) else { throw .writerUnavailable }
        let authorization = authorization
        do {
            return try await runner.run(
                request, authorization: { await authorization.decision() }, mayStart: authorization.mayStart)
        } catch {
            throw Self.failure(of: error)
        }
    }

    /// `nil` for a job whose writer is on this Mac: it never reaches a provider.
    func request(_ messages: [ChatMessage]) -> ProviderRequest? {
        guard case .provider(let selection) = authorization.writer else { return nil }
        return ProviderRequest(
            provider: selection.provider, feature: .meetingsActions, model: selection.model, messages: messages,
            timeout: timeout, lane: lane, requiresModelInAnswer: true)
    }

    static func failure(of error: any Error) -> ActionsDetectionFailure {
        guard let error = error as? ProviderError else {
            return error is CancellationError ? .cancelled : .writerFailed
        }
        return switch error {
        case .cancelled: .cancelled
        case .notAuthorized: .notAuthorized
        case .notInstalled, .isolationNotVerified, .isolationProblem, .unsupportedProvider, .invalidModel,
            .invalidRequest:
            .writerUnavailable
        case .timedOut: .timedOut
        // A spend limit does not renew by itself, so it has no sentence of its own here.
        case .failed(.rateLimited): .writerLimitReached
        case .failed(.modelNotAvailable): .writerModelNotAvailable
        case .outputTooLarge, .failed, .launchFailed: .writerFailed
        }
    }
}
