import Foundation
import LintelSpeech

/// Which provider a request goes to. Open set like `ModelKind`; v1 knows only the Claude Code CLI.
public struct ProviderID: RawRepresentable, Hashable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let claudeCode = ProviderID(rawValue: "claude-code")
}

/// The feature that wants to send something. Consent is per feature id, so a future consumer needs its own consent.
public struct ProviderFeatureID: RawRepresentable, Hashable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let meetingsNotes = ProviderFeatureID(rawValue: "meetings.notes")
    /// Finding the follow-ups of a meeting (spec `2026-12-09-post-meeting-actions`, step 1.5): a second request with
    /// the transcript, after the notes.
    public static let meetingsActions = ProviderFeatureID(rawValue: "meetings.actions")
    /// The tidying of a dictated chunk (spec `2026-11-25-dictation-cleanup-levels`, Phase 5).
    public static let dictationCleanup = ProviderFeatureID(rawValue: "dictation.cleanup")
}

/// Why the consumer refused. A closed set: the reason is logged, so it never carries text.
public enum ProviderDenial: String, Sendable, Equatable {
    case noConsent
    case outdatedConsent
    case otherProvider
    case otherModel
    case withdrawn
    case featureOff
}

public enum ProviderDecision: Sendable, Equatable {
    case allowed
    case denied(ProviderDenial)
}

/// Supplied by the consumer with every request and asked by `ProviderRunner` for every process with content: when the
/// request leaves the queue and again directly before the start. The runner has no way to start a content process without asking.
public typealias ProviderAuthorization = @Sendable () async -> ProviderDecision

/// The closed set a failure of the provider is sorted into. Stdout, stderr and API error text are classified and then
/// dropped: they are never logged, stored or put in an error.
public enum ProviderFailure: String, Sendable, Equatable {
    case incompatibleVersion
    /// A limit of the user's plan or account that renews by itself.
    case rateLimited
    /// A spend limit or a shared budget: it stays until somebody raises it, so no screen may say "try again later".
    case spendLimited
    /// The account's plan does not include the model ("Claude Opus is not available with the Claude Pro plan").
    case modelNotAvailable
    case notSignedIn
    case network
    case other
}

public enum ProviderStatus: String, Sendable, Equatable {
    case notInstalled
    case notSignedIn
    /// Older than the range the descriptor was measured with (or a version line nobody can read).
    case incompatibleVersion
    /// Newer than the range: Lintel has not been checked against it ("update Lintel").
    case newerVersion
    case ready
}

/// The result of the two availability probes: the status and the CLI's version number when it could be read.
public struct ProviderStatusReport: Sendable, Equatable {
    public let status: ProviderStatus
    public let version: String?

    public init(status: ProviderStatus, version: String?) {
        self.status = status
        self.version = version
    }
}

/// Errors of this target. No case carries user text, provider output or a path.
public enum ProviderError: Error, Sendable, Equatable {
    case notAuthorized(ProviderDenial)
    /// The descriptor has not passed the isolation canary (`isolationVerified == false`).
    case isolationNotVerified
    /// The argv misses an isolation requirement or has a forbidden flag. The names are constants of this target.
    case isolationProblem([String])
    case unsupportedProvider
    case invalidModel
    case invalidRequest
    case notInstalled
    case timedOut
    case cancelled
    case outputTooLarge
    case failed(ProviderFailure)
    /// The working directory or a pipe could not be made, or the process did not start.
    case launchFailed
}

/// One request with content. `messages` with the role `system` are the static Lintel prompt (it goes to argv, so it is
/// our text only); every other message is the user's content and goes to stdin only.
public struct ProviderRequest: Sendable {
    public let provider: ProviderID
    public let feature: ProviderFeatureID
    public let model: String
    public let messages: [ChatMessage]
    public let timeout: Duration
    /// The queue the request waits in; `background` unless the consumer is something the user waits for.
    public let lane: ProviderLane
    /// For a consumer that takes an answer of `model` only, a full model id (the actions of a meeting). When the CLI
    /// names the models that worked (`modelUsage`) and `model` is not one of them, the run fails as
    /// `modelNotAvailable`; an answer that names none is taken and noted in the log.
    public let requiresModelInAnswer: Bool

    public init(
        provider: ProviderID = .claudeCode,
        feature: ProviderFeatureID,
        model: String,
        messages: [ChatMessage],
        timeout: Duration = .seconds(600),
        lane: ProviderLane = .background,
        requiresModelInAnswer: Bool = false
    ) {
        self.provider = provider
        self.feature = feature
        self.model = model
        self.messages = messages
        self.timeout = timeout
        self.lane = lane
        self.requiresModelInAnswer = requiresModelInAnswer
    }
}

/// What a content-free "Try it" run reports. Never the answer text.
public enum TryOutResult: Sendable, Equatable {
    case worked
    case failed(ProviderFailure)
    case unavailable
}
