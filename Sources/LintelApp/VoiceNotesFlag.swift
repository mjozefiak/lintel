import Foundation

/// The release flag of voice notes (spec `2026-12-23-voice-notes`, "Phasing"), `false` until its phase 12. While it
/// is off, `VoiceNotesPlugin` is not registered, `PluginContext.releasedFeatures` is empty and nothing new is created
/// on disk. In DEBUG `--qa-voice-notes` turns it on.
enum VoiceNotesFlag {
    static let isReleased = false
    static let qaArgument = "--qa-voice-notes"
    /// The name in `PluginContext.releasedFeatures`.
    static let feature = "voicenotes"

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
