import Foundation
import LintelProviders

/// Who looks for the actions of one meeting. Chosen when the job is queued and never changed for it: the job ends
/// when the settings name another writer. The writers on this Mac and on the user's server come with step 1.6.
enum ActionsWriter: Equatable, Sendable {
    /// The provider that wrote the notes, with the model alias the user chose.
    case provider(NotesProviderSelection)

    /// `meeting.actions_writer`.
    var mark: String {
        switch self {
        case .provider(let selection): "cli:\(selection.provider.rawValue)/\(selection.model)"
        }
    }

    var selection: NotesProviderSelection {
        switch self {
        case .provider(let selection): selection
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
    /// The writer cannot work however often it is asked (no CLI, no isolation proof, a bad model id).
    case writerUnavailable
    case timedOut
    /// The writer answered with an error.
    case writerFailed
    /// The answer held no usable action list.
    case unusableAnswer
}

/// The detection itself: the prompt, the request, the parser, the guard and the merger. **No type of the app
/// implements it yet** (part 2 of step 1.5 does), and `MeetingsPlugin` gives `ActionsService` none, so nothing can
/// run even with `ActionsReleaseGate` on.
///
/// An implementation starts a process only through `ActionsProviderCall`, which asks `authorization` first.
protocol ActionsDetecting: Sendable {
    func detect(
        _ material: ActionsMaterial, authorization: ActionsAuthorization
    ) async throws(ActionsDetectionFailure) -> ActionsDetection
}
