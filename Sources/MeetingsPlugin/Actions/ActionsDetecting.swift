import Foundation
import LintelProviders
import LintelSpeech

/// Who looks for the actions of one meeting, as `ActionsWriterPolicy` named it when the job was queued. It never
/// changes for the job: the job ends when the policy names another writer.
enum ActionsWriter: Equatable, Sendable {
    /// Claude through the provider runner, with the model of the actions (`ActionsWriterPolicy.claudeSelection`).
    case provider(NotesProviderSelection)
    /// The actions model on this Mac.
    case localModel(LLMModel)
    /// The user's own server on this Mac, at an address that passed the loopback check, with the model the user
    /// chose there; `nil` while none is chosen.
    case server(URL, model: ActionsServerModel? = nil)

    /// **The one place that says whose name in the quote is believed** (`ActionGuard.Meeting.trustsNameInQuote`).
    /// Claude passed the sets of traps; the model on this Mac and the user's server have not been run on them.
    var trustsNameInQuote: Bool {
        if case .provider(let selection) = self { selection.provider == .claudeCode } else { false }
    }

    /// `meeting.actions_writer`. `served` is the model the user's server answered with.
    func mark(served: String? = nil) -> String {
        switch self {
        case .provider(let selection): "cli:\(selection.provider.rawValue)/\(selection.model)"
        case .localModel(let model): "thisMac:\(model.id)"
        case .server: "server:\(served ?? "")"
        }
    }
}

/// Who wrote the answer a card was made from, as the card keeps it (`ActionFlags.writtenBy`). Only Claude's cards may
/// stand ready after detection (decision of 2026-12-25): the other writers miss many withdrawals, so
/// their cards ask the user first.
enum ActionCardWriter: String, Sendable {
    case claude
    case thisMac
    case server

    /// What a card keeps for a mark that names none of the three; it is no writer, so the card asks.
    static let unknown = "unknown"

    /// Read from `ActionsWriter.mark`; `nil` for a mark that names none of the three.
    init?(mark: String) {
        if mark.hasPrefix("cli:\(ProviderID.claudeCode.rawValue)/") {
            self = .claude
        } else if mark.hasPrefix("thisMac:") {
            self = .thisMac
        } else if mark.hasPrefix("server:") {
            self = .server
        } else {
            return nil
        }
    }
}

/// What a detection reads: the meeting as it was when the job started.
struct ActionsMaterial: Sendable {
    var document: MeetingDocument
    /// "Your name" of the Meetings settings.
    var selfName: String?
}

/// What a detection found, already guarded and merged. No action is a result too (`actions_status = 'empty'`).
struct ActionsDetection: Equatable, Sendable {
    var actions: [DetectedAction]
    var promptVersion: String
    /// The token limit cut an answer, so actions may be missing. The database and `ActionDetectionStatus` have no
    /// place for it: `ActionsService` logs it, and never stores "no actions" for an answer that was cut.
    var isPartial = false
    /// The model the user's own server answered with, for `meeting.actions_writer`; `nil` for the other writers.
    var servedModel: String?
}

/// Why a detection has no result. A closed set that is logged as its code: it never carries an answer, a title, a
/// name or a path.
enum ActionsDetectionFailure: String, Error, Sendable {
    /// There was nothing to ask the writer: no connected app takes an action, or nothing was said
    /// (`ActionsPipeline.isEmpty`). Nobody looked, so this is neither a failure nor "no actions": the meeting goes back
    /// to `none`.
    case nothingToAsk
    /// The job was cancelled; the meeting goes back to where it was.
    case cancelled
    /// The authorization said no before a process started; treated like a cancellation.
    case notAuthorized
    /// The writer is missing (the model is gone, or the server has no model that may be asked without the user's
    /// choice): the meeting goes to `needsWriter`, and no other writer takes over.
    case writerMissing
    /// The user's server did not answer when asked which models it has and where they run; nothing of the meeting
    /// was sent.
    case serverSilent
    /// The writer cannot work however often it is asked (no CLI, no isolation proof, a bad model id).
    case writerUnavailable
    case timedOut
    /// The writer answered with an error.
    case writerFailed
    /// The writer answered that the limit of the user's plan is reached; it renews by itself.
    case writerLimitReached
    /// The writer answered that the account cannot use the model it was asked for.
    case writerModelNotAvailable
    /// The answer held no usable action list.
    case unusableAnswer
}

/// The detection itself: the prompt, the request, the parser, the guard and the merger (`ActionsDetector` in the
/// app). Nothing runs while `ActionsReleaseGate` is off.
///
/// An implementation starts a process only through `ActionsProviderCall`, which asks `authorization` first, and
/// asks `authorization.isAllowed()` directly before every request to a server or generation on this Mac.
protocol ActionsDetecting: Sendable {
    func detect(
        _ material: ActionsMaterial, authorization: ActionsAuthorization
    ) async throws(ActionsDetectionFailure) -> ActionsDetection
}
