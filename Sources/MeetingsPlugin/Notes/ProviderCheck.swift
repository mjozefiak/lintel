import Foundation
import LintelKit
import LintelProviders

/// The one look at whether a provider's program can be used, for the notes and for the actions: is it on this Mac, of
/// a version Lintel knows and signed in. The two probes carry nothing of a meeting. DEBUG only:
/// `plugins.meetings.qaProviderStatus` replaces the processes.
enum ProviderCheck {
    static func report(
        of provider: ProviderID, runner: ProviderRunner?, settings: MeetingsSettings,
        lane: ProviderLane = .background
    ) async -> ProviderStatusReport {
        if let forced = settings.qaProviderStatus {
            return ProviderStatusReport(status: forced, version: forced == .ready ? "2.1.358" : nil)
        }
        guard let runner else { return ProviderStatusReport(status: .notInstalled, version: nil) }
        return await runner.report(of: provider, lane: lane)
    }

    /// `true` when a version was read and it is older than the model of the actions needs. A version nobody could read
    /// is not too old.
    static func isTooOldForActions(_ report: ProviderStatusReport) -> Bool {
        guard let version = report.version.flatMap({ ProviderVersion(parsing: $0) }) else { return false }
        return version < ActionsWriterPolicy.claudeMinimumVersion
    }

    /// What the report means for the actions: like `problem(of:)`, and also a program too old for their model, which
    /// the notes may still use.
    static func actionsProblem(of report: ProviderStatusReport) -> ActionAssistantProblem? {
        isTooOldForActions(report) ? .outdated : problem(of: report.status)
    }

    /// What the status means for the actions; `nil` when the program can be used.
    static func problem(of status: ProviderStatus) -> ActionAssistantProblem? {
        switch status {
        case .ready: nil
        case .notInstalled: .notInstalled
        case .notSignedIn: .notSignedIn
        case .incompatibleVersion: .outdated
        case .newerVersion: .tooNew
        }
    }
}
