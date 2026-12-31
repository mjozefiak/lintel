import Foundation

/// The release flag of the Start screen (spec `2026-12-23-start-screen`), on since the owner's decision of 2026-12-28:
/// it comes with the post-meeting actions. Off, `PluginContext.releasedFeatures` has no `start`: no dictation is
/// counted, no `activity.sqlite` is made and Settings has no new rows. In DEBUG `--qa-start` turns it on too.
enum StartScreenFlag {
    static let isReleased = true
    static let qaArgument = "--qa-start"
    /// The name in `PluginContext.releasedFeatures`.
    static let feature = "start"
    /// The id of the Start screen's workspace section, which the first opening of the window picks. The plugin that
    /// draws it uses the same word (`FirstOpeningTests` pins them together).
    static let sectionID = "start"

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
