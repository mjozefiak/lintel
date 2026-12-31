import Foundation

/// Whether this build offers the connected apps that are on trial (spec `2026-12-09-post-meeting-actions`). A release
/// does not: only a bundle built with `TRIAL_CONNECTIONS=1 scripts/make-app.sh` carries the key in its Info.plist. In
/// DEBUG `--qa-trial-connections` turns it on, over an app that is admitted nowhere.
nonisolated enum TrialConnectionsFlag {
    static let infoKey = "LintelTrialConnections"
    static let qaArgument = "--qa-trial-connections"

    static let isOn = isOn(info: Bundle.main.infoDictionary ?? [:], arguments: CommandLine.arguments)

    static func isOn(info: [String: Any], arguments: [String]) -> Bool {
        #if DEBUG
        if arguments.contains(qaArgument) { return true }
        #endif
        return info[infoKey] as? Bool == true
    }
}
