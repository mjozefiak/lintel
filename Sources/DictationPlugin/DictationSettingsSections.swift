import LintelKit
import SwiftUI

/// The settings of each section, as search names them.
enum DictationSettingsRows {
    static var shortcut: [SettingsRowInfo] {
        [row("shortcut", LocalizedStringResource("Dictate", comment: "Menu item and command that starts dictation"))]
    }
    static var tidyUp: [SettingsRowInfo] {
        [
            row(
                "tidyUp",
                LocalizedStringResource(
                    "Tidy up my text",
                    comment: "Settings → Dictation: the popup that says how much Lintel tidies the text"))
        ]
    }
    static var vocabulary: [SettingsRowInfo] {
        [
            row(
                "vocabulary",
                LocalizedStringResource(
                    "Use vocabulary", comment: "Settings → Dictation: switch that turns the user's vocabulary on"))
        ]
    }
    static var history: [SettingsRowInfo] {
        [
            row(
                "keepHistory",
                LocalizedStringResource(
                    "Keep a history", comment: "Settings → Dictation: switch that keeps finished dictations")),
            row(
                "retention",
                LocalizedStringResource("Keep for", comment: "Dictation settings label of the retention period")),
        ]
    }
    static var historyLimit: [SettingsRowInfo] {
        [
            row(
                "maximumEntries",
                LocalizedStringResource(
                    "At most (dictation)", defaultValue: "At most",
                    comment: "Dictation settings label of the entry limit"))
        ]
    }
    /// Only while Start is released: the section is not there otherwise.
    static var numbers: [SettingsRowInfo] {
        [
            row(
                "countsWords",
                LocalizedStringResource(
                    "Count words and minutes",
                    comment: "Settings → Dictation: switch that counts dictated words per day")),
            row(
                "clearNumbers",
                LocalizedStringResource(
                    "Clear Numbers…", comment: "Dictation settings button that deletes the dictation numbers")),
        ]
    }
    static var restoreClipboard: [SettingsRowInfo] {
        [
            row(
                "restoreClipboard",
                LocalizedStringResource("Restore the clipboard after pasting", comment: "Dictation settings toggle"))
        ]
    }
    static var inputDevice: [SettingsRowInfo] {
        [row("inputDevice", LocalizedStringResource("Input device", comment: "Dictation settings label"))]
    }
    static var languages: [SettingsRowInfo] {
        [
            row(
                "languages",
                LocalizedStringResource(
                    "Languages",
                    comment: "Settings row and sheet title: the languages the user speaks, shared by voice features"))
        ]
    }
    static var speechModel: [SettingsRowInfo] {
        [row("speechModel", LocalizedStringResource("Speech model", comment: "Dictation settings section title"))]
    }
    static var textModel: [SettingsRowInfo] {
        [
            row(
                "tidySource",
                LocalizedStringResource(
                    "Tidy up with", comment: "Settings → Dictation: the row that says where the tidying runs")),
            row(
                "textModel",
                LocalizedStringResource("Model", comment: "Dictation settings label of the formatting model")),
            row(
                "server",
                LocalizedStringResource("Server", comment: "Dictation settings label of the formatting server")),
            row(
                "serverAddress",
                LocalizedStringResource(
                    "Address", comment: "Dictation settings label of the formatting server address")),
            row(
                "tryIt",
                LocalizedStringResource("Try it", comment: "Dictation settings button that cleans up a sample text")),
        ]
    }
    static var clearHistory: [SettingsRowInfo] {
        [
            row(
                "clearHistory",
                LocalizedStringResource(
                    "Clear History…", comment: "Dictation settings button that deletes the history"))
        ]
    }

    private static func row(_ name: String, _ title: LocalizedStringResource) -> SettingsRowInfo {
        SettingsRowInfo(id: "dictation.\(name)", title: title)
    }
}
