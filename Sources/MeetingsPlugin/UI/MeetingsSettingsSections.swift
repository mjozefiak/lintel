import LintelKit
import SwiftUI

/// The settings of each section, as search names them.
enum MeetingsSettingsRows {
    static var shortcut: [SettingsRowInfo] {
        [
            row(
                "shortcut",
                LocalizedStringResource(
                    "Record meeting (settings)", defaultValue: "Record meeting",
                    comment: "Meetings settings label of the record shortcut"))
        ]
    }
    static var suggest: [SettingsRowInfo] {
        [
            row(
                "suggest",
                LocalizedStringResource(
                    "Suggest recording (settings)", defaultValue: "Suggest recording when a meeting starts",
                    comment: "Meetings settings toggle of suggestions"))
        ]
    }
    static var yourName: [SettingsRowInfo] {
        [
            row(
                "yourName",
                LocalizedStringResource("Your name", comment: "Meetings settings: label of the owner's name field"))
        ]
    }
    static var writeNotes: [SettingsRowInfo] {
        [
            row(
                "writeNotes",
                LocalizedStringResource(
                    "Write notes after each meeting", comment: "Meetings settings toggle of automatic notes"))
        ]
    }
    static var retention: [SettingsRowInfo] {
        [
            row(
                "retention",
                LocalizedStringResource(
                    "Keep meetings for", comment: "Meetings settings label of the retention choice"))
        ]
    }
    static var keepRecordings: [SettingsRowInfo] {
        [
            row(
                "keepRecordings",
                LocalizedStringResource(
                    "Keep recordings", comment: "Settings → Meetings switch that keeps the encrypted audio"))
        ]
    }
    static var reminder: [SettingsRowInfo] {
        [
            row(
                "reminder",
                LocalizedStringResource(
                    "Remind me to say I am recording",
                    comment: "Settings → Meetings switch of the consent reminder"))
        ]
    }
    static var names: [SettingsRowInfo] {
        [
            row(
                "namesFromConversation",
                LocalizedStringResource(
                    "From the conversation", comment: "Settings → Meetings switch: names said in the meeting"))
        ]
    }
    static var suggestionApps: [SettingsRowInfo] {
        [
            row(
                "mutedApps",
                LocalizedStringResource(
                    "Apps you muted", comment: "Meetings settings: list of apps with suggestions turned off")),
            row(
                "addedApps",
                LocalizedStringResource(
                    "Other apps that count as meetings",
                    comment: "Meetings settings: list of apps added by the user")),
        ]
    }
    static var diagnostics: [SettingsRowInfo] {
        [
            row(
                "diagnostics",
                LocalizedStringResource(
                    "Capture diagnostics", comment: "Meetings setting: counters of what the recording dropped"))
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
        [
            row("speechModel", LocalizedStringResource("Speech model", comment: "Dictation settings section title")),
            row(
                "speakerModel",
                LocalizedStringResource(
                    "Speaker model", comment: "Settings → Meetings label of the model that tells the speakers apart")),
        ]
    }
    static var notesWriter: [SettingsRowInfo] {
        [
            row(
                "notesWriter",
                LocalizedStringResource("Notes are written by", comment: "Settings → Meetings: provider menu label")),
            row("notesModel", LocalizedStringResource("Model", comment: "Settings → Meetings: model menu label")),
            row("notesStatus", LocalizedStringResource("Status", comment: "Settings → Meetings: provider status row")),
            row("notesTry", LocalizedStringResource("Try it", comment: "Settings → Meetings: try the provider")),
        ]
    }
    static var erase: [SettingsRowInfo] {
        [
            row(
                "clearLibrary",
                LocalizedStringResource("Library", comment: "Settings → Meetings row of the meeting library")),
            row(
                "temporaryRecordings",
                LocalizedStringResource(
                    "Temporary recordings", comment: "Settings → Meetings row of the audio of interrupted meetings")),
            row(
                "keptRecordings",
                LocalizedStringResource(
                    "Kept recordings", comment: "Settings → Meetings row of the audio kept after a meeting")),
        ]
    }

    private static func row(_ name: String, _ title: LocalizedStringResource) -> SettingsRowInfo {
        SettingsRowInfo(id: "meetings.\(name)", title: title)
    }
}
