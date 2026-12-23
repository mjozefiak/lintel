import Foundation

/// The release flag of the Start screen (spec `2026-12-23-start-screen`), `false` until the owner turns it on. While
/// it is off, `PluginContext.releasedFeatures` has no `start`: no dictation is counted, no `activity.sqlite` is made
/// and Settings has no new rows. In DEBUG `--qa-start` turns it on.
enum StartScreenFlag {
    static let isReleased = false
    static let qaArgument = "--qa-start"
    /// The name in `PluginContext.releasedFeatures`.
    static let feature = "start"

    static let isOn = isOn(arguments: CommandLine.arguments)

    static func isOn(arguments: [String]) -> Bool {
        #if DEBUG
        if arguments.contains(qaArgument) { return true }
        #endif
        return isReleased
    }

    static func releasedFeatures(isOn: Bool = isOn) -> Set<String> {
        isOn ? [feature] : []
    }
}
