import Foundation
import LintelProviders
import LintelSpeech

/// Whether the job of one meeting may start a process now, for `ProviderFeatureID.meetingsActions`. Like the notes'
/// authorization (`ProviderNotesGenerator`) it keeps no answer: the settings and the meeting are read again at every
/// question of `ProviderRunner.run`, the last one directly before the process. Choosing the provider is the consent, so
/// without a chosen provider, or with another one or another model than the job was made for, the answer is no.
struct ActionsAuthorization: Sendable {
    let writer: ActionsWriter
    /// The release gate and `plugins.meetings.actionsEnabled`.
    let isOn: @Sendable () -> Bool
    let currentSelection: @Sendable () -> NotesProviderSelection?
    /// The meeting exists and is not in Recently deleted; `false` also when the library cannot say. It may wait for
    /// the database.
    let isMeetingLive: @Sendable () async -> Bool

    /// The meeting is asked first, because the database may be busy: the consent is read after that wait, so it is
    /// the user's answer at the moment the decision returns.
    func decision() async -> ProviderDecision {
        let isLive = await isMeetingLive()
        guard isOn() else { return .denied(.featureOff) }
        guard let chosen = currentSelection() else { return .denied(.noConsent) }
        guard chosen.provider == writer.selection.provider else { return .denied(.otherProvider) }
        guard chosen.model == writer.selection.model else { return .denied(.otherModel) }
        return isLive ? .allowed : .denied(.withdrawn)
    }
}

/// The only way an actions job sends anything: one request through `ProviderRunner.run` with the job's own
/// authorization, in the `background` lane.
struct ActionsProviderCall: Sendable {
    let runner: ProviderRunner
    let authorization: ActionsAuthorization
    var timeout: Duration = .seconds(600)

    func run(_ messages: [ChatMessage]) async throws(ActionsDetectionFailure) -> GenerationResult {
        let authorization = authorization
        do {
            return try await runner.run(request(messages), authorization: { await authorization.decision() })
        } catch {
            throw Self.failure(of: error)
        }
    }

    func request(_ messages: [ChatMessage]) -> ProviderRequest {
        let selection = authorization.writer.selection
        return ProviderRequest(
            provider: selection.provider, feature: .meetingsActions, model: selection.model, messages: messages,
            timeout: timeout, lane: .background)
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
        case .outputTooLarge, .failed, .launchFailed: .writerFailed
        }
    }
}
