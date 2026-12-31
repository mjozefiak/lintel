import Foundation

/// The try-out switch of post-meeting actions (spec `2026-12-09-post-meeting-actions`): in DEBUG `--qa-actions` hands
/// `MeetingsPlugin` the feature that opens its actions. It releases nothing: `ActionsReleaseGate.enabled` is the one
/// switch of a release.
enum MeetingActionsFlag {
    static let qaArgument = "--qa-actions"
    /// With `qaArgument` only: the real Mail and Calendar instead of the fakes of QA mode (`QAOptions`).
    static let liveArgument = "--qa-actions-live"
    /// The name in `PluginContext.releasedFeatures`.
    static let feature = "meetingactions"

    static let isOn = isOn(arguments: CommandLine.arguments)

    static func isOn(arguments: [String]) -> Bool {
        #if DEBUG
        return arguments.contains(qaArgument)
        #else
        return false
        #endif
    }

    static func releasedFeatures(isOn: Bool = isOn) -> Set<String> {
        isOn ? [feature] : []
    }
}
