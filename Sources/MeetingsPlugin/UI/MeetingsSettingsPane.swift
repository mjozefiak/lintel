import LintelKit
import LintelSpeech
import LintelUI
import SwiftUI

/// Settings → Meetings: `MeetingsPaneContent` on the `SettingsPane` template (prototype `set-meetings`, spec step
/// 5.2). The banner is the host's, from `MeetingsPlugin.settingsStatus`.
struct MeetingsSettingsPane: View {
    @Bindable var model: MeetingsSettingsModel
    /// The shortcut recorder, or `nil` while the `meetings.record` command does not exist.
    let recorder: AnyView?
    /// `false` while the plugin is off (the main window shows the pane dimmed): the pane then reads no model
    /// folder or device list (`settingsPane()` must not start work while inactive).
    var isActive = true
    /// The actions card (post-meeting actions, step 2.9); `nil`, with the actions not released, draws nothing.
    var actions: MeetingActionsSettingsModel?
    /// The shell's "Connected apps" card (`PluginContext.makeConnectedApps`), under the actions card.
    var connectedApps: AnyView?
    /// `PluginContext.openModels`: the Models pane on the package's row.
    var openModels: (String?) -> Void = { _ in }

    var body: some View {
        MeetingsPaneContent(
            model: model, recorder: recorder, isActive: isActive, actions: actions, connectedApps: connectedApps,
            openModels: openModels)
    }

    static func retentionTitle(_ days: Int) -> String {
        days == 0
            ? String(localized: "Until I delete them", comment: "Meetings settings retention choice without a limit")
            : String(localized: "\(days) days", comment: "Meetings settings retention choice")
    }
}

/// The Meetings pane (prototype `set-meetings`): Basics (Record meeting, Write notes and, while it
/// is on, the notes model, Speech model with its one-line summary, Keep meetings for), a collapsed Advanced
/// (Input device, meeting suggestions, Test System Audio) and Privacy and data (the reminder, Clear
/// Library…, Delete Temporary Recordings…). The models live in Models, the microphone in Permissions; their
/// state is the host's banner.
///
/// Today's page, put together from the rows the settings sections draw (`MeetingsPlugin.settingsSections()`).
struct MeetingsPaneContent: View {
    let model: MeetingsSettingsModel
    let recorder: AnyView?
    var isActive = true
    var actions: MeetingActionsSettingsModel?
    var connectedApps: AnyView?
    var openModels: (String?) -> Void = { _ in }

    var body: some View {
        SettingsPane(
            dataTitle: LocalizedStringResource(
                "Privacy and data", comment: "Settings → Meetings section title: the reminder and the library")
        ) {
            Section {
                MeetingsShortcutRow(recorder: recorder)
                MeetingsWriteNotesRow(model: model)
            } header: {
                Text("Basics", comment: "Settings pane section title: the main settings of a pane")
                    .settingsSectionHeader()
            }
            NotesWrittenBySections(provider: model.provider, notes: model.notes, openModels: openModels)
            if let actions { MeetingActionsSection(actions: actions.card) }
            // The apps an approved action goes to: with the actions card or not at all.
            if actions != nil, let connectedApps { connectedApps }
            // Speech model, language and retention: their own card under the notes section (mockup v2).
            Section {
                MeetingsSpeechModelRows(model: model, openModels: openModels)
                MeetingsLanguagesRow(model: model, openModels: openModels)
                MeetingsRetentionRow(model: model)
            }
            SpeakerNamesSection(model: model)
        } advanced: {
            MeetingsInputDeviceRow(model: model)
            MeetingsSuggestRows(model: model)
            MeetingsSuggestionAppsRows(model: model)
            SystemAudioTestRow(test: model.systemAudioTest, openSettings: { model.openSystemAudioSettings() })
            MeetingsDiagnosticsRow(model: model)
        } data: {
            MeetingsReminderRow(model: model)
            MeetingsClearLibraryRow(model: model)
            MeetingsTemporaryRecordingsRow(model: model)
            MeetingsKeepRecordingsRow(model: model)
            MeetingsKeptRecordingsRows(model: model)
        }
        .task(id: isActive) {
            guard isActive else { return }
            await actions?.refresh()
            await model.refresh()
        }
        .task(id: isActive) {
            guard isActive else { return }
            await actions?.followApps()
        }
    }
}

// The rows of Settings → Meetings, one view for each piece a page places on its own. They draw rows only: the card,
// its heading and the fold are the page's.

/// A row label with its one-line help under it, as the prototype's `R(label, help, control)`.
private struct HelpedLabel: View {
    let title: Text
    let help: Text
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            title.font(textSize.font(.body))
            help.settingsExplanation()
        }
    }
}

struct MeetingsShortcutRow: View {
    let recorder: AnyView?
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        LabeledContent {
            if let recorder {
                recorder
            } else {
                Text("Not available yet", comment: "Meetings settings: the shortcut row without a command")
                    .font(textSize.font(.body))
                    .foregroundStyle(LintelBrand.secondaryText)
            }
        } label: {
            HelpedLabel(
                title: Text(
                    LocalizedStringResource(
                        "Record meeting (settings)", defaultValue: "Record meeting",
                        comment: "Meetings settings label of the record shortcut")),
                help: Text(
                    "Press to start and again to stop.",
                    comment: "Settings → Meetings: help under the Record meeting shortcut"))
        }
        .disabled(recorder == nil)
    }
}

struct MeetingsWriteNotesRow: View {
    let model: MeetingsSettingsModel

    var body: some View {
        Toggle(isOn: Binding(get: { model.notes.enabled }, set: { model.notes.enabled = $0 })) {
            HelpedLabel(
                title: Text("Write notes after each meeting", comment: "Meetings settings toggle of automatic notes"),
                help: Text(
                    "Summary, decisions, tasks. Needs the notes model.",
                    comment: "Settings → Meetings: help under Write notes after each meeting"))
        }
        .accessibilityLabel(
            Text("Write notes after each meeting", comment: "Meetings settings toggle of automatic notes"))
    }
}

/// The speech model, and the speaker model while the user chose a folder for it.
struct MeetingsSpeechModelRows: View {
    let model: MeetingsSettingsModel
    let openModels: (String?) -> Void
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        LabeledContent {
            Picker(selection: Binding(get: { model.speechPackageID }, set: { model.selectSpeechModel($0) })) {
                ForEach(model.speechPackages) { package in
                    Text(package.title).font(textSize.font(.body)).tag(package.id)
                }
            } label: {
                Text("Speech model", comment: "Dictation settings section title")
            }
            .lintelSecondaryTint()
            .labelsHidden()
            .pickerStyle(.menu)
            .font(textSize.font(.body))
            .fixedSize()
        } label: {
            Text("Speech model", comment: "Dictation settings section title")
                .font(textSize.font(.body))
            ModelChoiceRow(title: model.speech.package.title, state: model.speech.choiceState, style: .help) {
                openModels(model.speech.package.id)
            }
            if model.speech.usesCustomFolder {
                UseDownloadedModelButton { Task { await model.speech.useDownloadedModel() } }
            }
        }
        if model.diarization.usesCustomFolder {
            speakerModelRow
        }
    }

    /// The speaker model has no row of its own (prototype `set-meetings`; Models manages it). Only a folder the
    /// user chose there brings this row, with the way back to the downloaded model.
    @ViewBuilder private var speakerModelRow: some View {
        let diarization = model.diarization
        LabeledContent {
            UseDownloadedModelButton { Task { await diarization.useDownloadedModel() } }
        } label: {
            Text("Speaker model", comment: "Settings → Meetings label of the model that tells the speakers apart")
                .font(textSize.font(.body))
            ModelChoiceRow(title: diarization.package.title, state: diarization.choiceState, style: .help) {
                openModels(diarization.package.id)
            }
        }
    }
}

/// Shared with Dictation (spec 2026-11-23-automatic-language-detection): for every model, not only Whisper.
struct MeetingsLanguagesRow: View {
    let model: MeetingsSettingsModel
    let openModels: (String?) -> Void

    var body: some View {
        SpeechLanguagesSetting(
            settings: model.speechLanguages, options: MeetingsSettingsModel.speechLanguageOptions,
            whisperInstalled: model.whisperInstalled
        ) {
            openModels(ModelCatalog.whisperLargeV3Turbo.id)
        }
    }
}

/// "Keep meetings for", with the confirmation a shorter time asks for.
struct MeetingsRetentionRow: View {
    let model: MeetingsSettingsModel
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        MenuPicker(selection: Binding(get: { model.retentionDays }, set: { model.selectRetention($0) })) {
            ForEach(model.retentionChoices(), id: \.self) { days in
                Text(MeetingsSettingsPane.retentionTitle(days)).font(textSize.font(.body)).tag(days)
            }
        } label: {
            Text("Keep meetings for", comment: "Meetings settings label of the retention choice")
                .font(textSize.font(.body))
        }
        .destructiveConfirmation(
            isPresented: Binding(
                get: { model.pendingRetention != nil }, set: { if !$0 { model.cancelRetention() } }),
            MeetingsConfirmations.olderMeetings(count: model.pendingRetention?.affected ?? 0)
        ) {
            model.confirmRetention()
        }
    }
}

struct MeetingsInputDeviceRow: View {
    @Bindable var model: MeetingsSettingsModel
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        MenuPicker(selection: $model.inputDevice) {
            Text("System default", comment: "Dictation input device choice that follows the system")
                .font(textSize.font(.body)).tag(String?.none)
            ForEach(model.devices) { device in
                Text(device.name).font(textSize.font(.body)).tag(Optional(device.uid))
            }
        } label: {
            Text("Input device", comment: "Dictation settings label")
                .font(textSize.font(.body))
        }
    }
}

/// The suggestions' switch and, while it is on, whether they work on this Mac.
struct MeetingsSuggestRows: View {
    @Bindable var model: MeetingsSettingsModel
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        Toggle(isOn: $model.suggestMeetings) {
            Text(
                LocalizedStringResource(
                    "Suggest recording (settings)", defaultValue: "Suggest recording when a meeting starts",
                    comment: "Meetings settings toggle of suggestions")
            )
            .font(textSize.font(.body))
        }
        .accessibilityLabel(
            Text(
                LocalizedStringResource(
                    "Suggest recording (settings)", defaultValue: "Suggest recording when a meeting starts",
                    comment: "Meetings settings toggle of suggestions")))
        if model.suggestMeetings {
            status
        }
    }

    @ViewBuilder private var status: some View {
        if model.suggestionStatus == .unavailable {
            Text(
                "Not available on this Mac: macOS does not report which apps use the microphone here.",
                comment: "Meetings settings: the process audio API is unavailable"
            )
            .font(textSize.font(.callout))
            .foregroundStyle(LintelBrand.statusAttention)
        } else if model.suggestionStatus == .noData {
            Text(MeetingsSuggestionsSection.noDataMessage)
                .font(textSize.font(.callout))
                .foregroundStyle(LintelBrand.statusAttention)
        }
    }
}

/// While suggestions are on: the apps the user muted and the apps they added.
struct MeetingsSuggestionAppsRows: View {
    let model: MeetingsSettingsModel
    @Environment(\.lintelTextSize) private var textSize
    @State private var newApp = ""

    var body: some View {
        if model.suggestMeetings {
            rows
        }
    }

    @ViewBuilder private var rows: some View {
        if !model.mutedApps.isEmpty {
            secondary(Text("Apps you muted", comment: "Meetings settings: list of apps with suggestions turned off"))
            ForEach(model.mutedApps) { app in
                appRow(app) {
                    Button {
                        model.unmute(app.id)
                    } label: {
                        Text("Ask again", comment: "Button that unmutes an app").font(textSize.font(.body))
                    }
                }
            }
        }
        secondary(
            Text("Other apps that count as meetings", comment: "Meetings settings: list of apps added by the user"))
        ForEach(model.extraApps) { app in
            appRow(app) {
                Button {
                    model.removeExtraApp(app.id)
                } label: {
                    Text("Remove", comment: "Button that removes an added app").font(textSize.font(.body))
                }
            }
        }
        LabeledContent {
            Button(action: addApp) {
                Text("Add", comment: "Button that adds an app to the meeting suggestions")
                    .font(textSize.font(.body))
            }
            .disabled(newApp.trimmingCharacters(in: .whitespaces).isEmpty)
        } label: {
            TextField(
                text: $newApp,
                prompt: Text("e.g. com.google.Chrome", comment: "Placeholder of the bundle ID field")
            ) {
                Text("Bundle ID", comment: "Label of the field that adds an app to the meeting suggestions")
            }
            .labelsHidden()
            .font(textSize.font(.body))
            .onSubmit(addApp)
            if let error = model.extraAppError {
                Text(MeetingsSuggestionsSection.message(error))
                    .font(textSize.font(.callout))
                    .foregroundStyle(LintelBrand.statusError)
            }
        }
    }

    private func addApp() {
        if model.addExtraApp(newApp) { newApp = "" }
    }

    private func appRow<Action: View>(_ app: SuggestionApp, @ViewBuilder action: () -> Action) -> some View {
        LabeledContent {
            action()
        } label: {
            Text(app.name).font(textSize.font(.body))
            if app.name != app.id {
                Text(verbatim: app.id).font(textSize.font(.callout)).foregroundStyle(LintelBrand.secondaryText)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func secondary(_ text: Text) -> some View {
        text.font(textSize.font(.callout)).foregroundStyle(LintelBrand.secondaryText)
    }
}

struct MeetingsDiagnosticsRow: View {
    let model: MeetingsSettingsModel
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        LabeledContent {
            Button {
                model.copyDiagnostics()
            } label: {
                Text(
                    model.copiedDiagnostics
                        ? String(localized: "Copied", comment: "Meetings: the diagnostics were copied")
                        : String(localized: "Copy diagnostics", comment: "Meetings setting: counters for a bug report"))
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text("Capture diagnostics", comment: "Meetings setting: counters of what the recording dropped")
                    .font(textSize.font(.body))
                Text(
                    "Numbers about the last recordings: segments, silence and dropped audio. No text, names or titles.",
                    comment: "Meetings setting: what the diagnostics contain"
                )
                .settingsExplanation()
            }
        }
    }
}

struct MeetingsReminderRow: View {
    @Bindable var model: MeetingsSettingsModel
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        Toggle(isOn: $model.consentReminder) {
            Text("Remind me to say I am recording", comment: "Settings → Meetings switch of the consent reminder")
                .font(textSize.font(.body))
        }
        .accessibilityLabel(
            Text("Remind me to say I am recording", comment: "Settings → Meetings switch of the consent reminder"))
    }
}

/// "Clear Library…" with its confirmation. It also speaks the result of the deletions of this page, which stands
/// under them (`MeetingsKeptRecordingsRows`): this row is always there.
struct MeetingsClearLibraryRow: View {
    let model: MeetingsSettingsModel
    @Environment(\.lintelTextSize) private var textSize
    @State private var confirms = false

    var body: some View {
        LabeledContent {
            Button(role: .destructive) {
                // The number of copies Notes keeps is read first, so the sheet can say it.
                Task {
                    await model.refreshKeptCopies()
                    confirms = true
                }
            } label: {
                Text("Clear Library…", comment: "Meetings settings button that deletes all meetings")
                    .font(textSize.font(.body))
            }
            .lintelDestructiveButton()
            .disabled(!model.canChangeLibrary)
        } label: {
            Text("Library", comment: "Settings → Meetings row of the meeting library")
                .font(textSize.font(.body))
        }
        .onChange(of: model.privacyMessage) { _, message in
            if let message { AccessibilityNotification.Announcement(message).post() }
        }
        .destructiveConfirmation(
            isPresented: $confirms,
            MeetingsConfirmations.clearLibraryInMainWindow(
                keptCopies: model.keptCopyCount, copiesUnreadable: model.keptCopiesUnreadable),
            onConfirmWithOption: { alsoDeleteKeptCopies in
                model.clearLibrary(alsoDeleteKeptCopies: alsoDeleteKeptCopies)
            }
        )
    }
}

struct MeetingsTemporaryRecordingsRow: View {
    let model: MeetingsSettingsModel
    @Environment(\.lintelTextSize) private var textSize
    @State private var confirms = false

    var body: some View {
        LabeledContent {
            Button(role: .destructive) {
                confirms = true
            } label: {
                Text(
                    "Delete Temporary Recordings…",
                    comment: "Meetings settings button that deletes the audio of interrupted meetings"
                )
                .font(textSize.font(.body))
            }
            .lintelDestructiveButton()
            .disabled(!model.canChangeLibrary)
        } label: {
            HelpedLabel(
                title: Text(
                    "Temporary recordings", comment: "Settings → Meetings row of the audio of interrupted meetings"),
                help: Text(
                    "Audio of interrupted meetings.",
                    comment: "Settings → Meetings: help under Temporary recordings"))
        }
        .destructiveConfirmation(isPresented: $confirms, MeetingsConfirmations.deleteRecordings) {
            model.deleteTemporaryRecordings()
        }
    }
}

struct MeetingsKeepRecordingsRow: View {
    @Bindable var model: MeetingsSettingsModel

    var body: some View {
        Toggle(isOn: $model.keepAudio) {
            HelpedLabel(
                title: Text("Keep recordings", comment: "Settings → Meetings switch that keeps the encrypted audio"),
                help: Text(
                    "Keeps the encrypted audio of the voices in your meetings for \(model.keptAudioDays) days, on this Mac only.",
                    comment: "Settings → Meetings: help under Keep recordings (days)"))
        }
        .accessibilityLabel(
            Text("Keep recordings", comment: "Settings → Meetings switch that keeps the encrypted audio"))
    }
}

/// The kept recordings with their confirmation, and the result of the last deletion.
struct MeetingsKeptRecordingsRows: View {
    let model: MeetingsSettingsModel
    @Environment(\.lintelTextSize) private var textSize
    @State private var confirms = false

    var body: some View {
        if model.keepAudio || model.keptAudioCount > 0 {
            LabeledContent {
                Button(role: .destructive) {
                    confirms = true
                } label: {
                    Text(
                        "Delete Kept Recordings…",
                        comment: "Meetings settings button that deletes the audio kept by Keep recordings"
                    )
                    .font(textSize.font(.body))
                }
                .lintelDestructiveButton()
                .disabled(!model.canChangeLibrary || model.keptAudioCount == 0)
            } label: {
                HelpedLabel(
                    title: Text(
                        "Kept recordings", comment: "Settings → Meetings row of the audio kept after a meeting"),
                    help: Text(
                        model.keepAudio
                            ? "\(model.keptAudioCount) kept."
                            : "\(model.keptAudioCount) kept. Switched off: they stay until they expire or you delete them.",
                        comment: "Settings → Meetings: help under Kept recordings (count)"))
            }
            .destructiveConfirmation(isPresented: $confirms, MeetingsConfirmations.deleteKeptRecordings) {
                model.deleteKeptRecordings()
            }
        }
        if let message = model.privacyMessage {
            Text(message)
                .font(textSize.font(.callout))
                .foregroundStyle(model.privacyFailed ? LintelBrand.statusError : LintelBrand.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .settingsNote()
        }
    }
}

/// "Test System Audio" as one settings row (prototype: the label and a Test button). The explicit "Play Test
/// Signal" step and the verdict follow under the label; nothing is played before that second click.
struct SystemAudioTestRow: View {
    @Bindable var test: SystemAudioTestModel
    let openSettings: () -> Void
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        LabeledContent {
            controls
        } label: {
            Text(
                LocalizedStringResource(
                    "Test System Audio (settings)", defaultValue: "Test System Audio",
                    comment: "Meetings button that starts the system audio test")
            )
            .font(textSize.font(.body))
            detail
        }
        .onChange(of: test.lastOutcome) { _, outcome in
            if let outcome { AccessibilityNotification.Announcement(outcome.message).post() }
        }
    }

    @ViewBuilder private var controls: some View {
        switch test.state {
        case .idle:
            button(Text("Test (system audio)", comment: "Settings → Meetings button that starts the system audio test"))
            {
                test.begin()
            }
            .disabled(test.isBlocked)
        case .awaitingConfirmation:
            button(Text("Cancel", comment: "Button that cancels the model download")) { test.cancel() }
            button(Text("Play Test Signal", comment: "Meetings button that plays the system audio test tone")) {
                test.playSignal()
            }
            .disabled(test.isBlocked)
        case .running:
            ProgressView().controlSize(.small)
        case .finished(let outcome):
            if outcome != .works {
                button(
                    Text(
                        "Open System Audio Settings",
                        comment: "Meetings button that opens System Audio Recording privacy settings")
                ) { openSettings() }
            }
            button(Text("Test Again", comment: "Meetings button that repeats the system audio test")) {
                test.begin()
            }
            .disabled(test.isBlocked)
        }
    }

    @ViewBuilder private var detail: some View {
        switch test.state {
        case .idle:
            if test.isBlocked {
                secondary(
                    Text(
                        "Not available while a meeting is being recorded or processed.",
                        comment: "Meetings: why the system audio test is switched off during a meeting"))
            }
        case .awaitingConfirmation:
            secondary(
                Text(
                    "Lintel will play a short tone through your speakers and check that it can hear it. macOS may ask you to allow System Audio Recording first. Lower the volume if you like.",
                    comment: "Meetings: explanation before the system audio test plays its signal"))
        case .running:
            secondary(Text("Testing…", comment: "Meetings: the system audio test is running"))
        case .finished(let outcome):
            Text(outcome.message)
                .font(textSize.font(.callout))
                .foregroundStyle(outcome == .works ? LintelBrand.statusOk : LintelBrand.statusAttention)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func secondary(_ text: Text) -> some View {
        text.settingsExplanation()
    }

    private func button(_ title: Text, action: @escaping () -> Void) -> some View {
        Button(action: action) { title.font(textSize.font(.body)) }
    }
}

extension NotesSettingsModel {
    /// The notes model's state for the one-line summary.
    var choiceState: ModelChoiceRow.State {
        if progress != nil { return .downloading }
        return isInstalled ? .installed : .notInstalled
    }
}

extension MeetingsConfirmations {
    /// Clear Library: also says that copies edited or commented on in Notes stay, with the "Also delete kept
    /// copies" checkbox (owner decision L1-39), or that Notes is locked.
    static func clearLibraryInMainWindow(keptCopies: Int, copiesUnreadable: Bool = false) -> DestructiveConfirmation {
        if copiesUnreadable { return clearLibrary.with(note: DestructiveConfirmation.notesLocked) }
        return keptCopies > 0 ? clearLibrary.with(option: .keptNotesCopies(count: keptCopies)) : clearLibrary
    }
}

/// What the "Speaker names" group reads and changes: `MeetingsSettingsModel` in the app, a small fake in the gallery.
@MainActor protocol SpeakerNamesSettings: AnyObject, Observable {
    var selfName: String { get }
    var selfNameError: MeetingsSettings.SelfNameError? { get }
    var suggestedSelfName: String? { get }
    /// Saves the typed name; false when it was refused (`selfNameError` says why).
    func saveSelfName(_ text: String) -> Bool
    var namesFromConversation: Bool { get set }
    /// Whether the notes are on: names from the conversation need them.
    var notesEnabledForNames: Bool { get }
}

/// Settings → Meetings, "Speaker names" (spec `2026-11-25-meeting-speaker-names`, UI/UX): "Your name" and the
/// switch "From the conversation", which is off-limits (with one line saying why) while the notes are off.
struct SpeakerNamesSection<Model: SpeakerNamesSettings>: View {
    let model: Model

    var body: some View {
        Section {
            SelfNameRow(model: model)
            NamesFromConversationRow(model: model)
        } header: {
            Text(
                "Speaker names",
                comment: "Settings → Meetings section title: the owner's name and where names come from"
            )
            .settingsSectionHeader()
        }
    }
}

/// "Your name": a field that saves on Return or when it loses focus, and a button that fills it from the
/// macOS account only when clicked.
struct SelfNameRow<Model: SpeakerNamesSettings>: View {
    let model: Model

    @Environment(\.lintelTextSize) private var textSize
    @State private var selfNameDraft = ""
    @FocusState private var selfNameFocused: Bool

    var body: some View {
        LabeledContent {
            TextField(
                text: $selfNameDraft,
                prompt: Text("Your name", comment: "Meetings settings: placeholder of the owner's name field")
            ) {
                Text("Your name", comment: "Meetings settings: label of the owner's name field")
            }
            .labelsHidden()
            .font(textSize.font(.body))
            .multilineTextAlignment(.trailing)
            .focused($selfNameFocused)
            .onSubmit { commitSelfName() }
            .onChange(of: selfNameFocused) { _, focused in
                if !focused { commitSelfName() }
            }
            .onAppear { selfNameDraft = model.selfName }
            .settingsField()
        } label: {
            HelpedLabel(
                title: Text("Your name", comment: "Meetings settings: label of the owner's name field"),
                help: Text(
                    "Used in notes so tasks get an owner.",
                    comment: "Settings → Meetings: help under the Your name field"))
            if let error = model.selfNameError {
                Text(Self.selfNameMessage(error))
                    .font(textSize.font(.callout))
                    .foregroundStyle(LintelBrand.statusError)
            }
            if let suggestion = model.suggestedSelfName {
                Button {
                    selfNameDraft = suggestion
                    commitSelfName()
                } label: {
                    Text("Use: \(suggestion)", comment: "Meetings settings: button that fills Your name; the name")
                        .font(textSize.font(.callout))
                }
                .buttonStyle(.link)
            }
        }
    }

    private func commitSelfName() {
        if model.saveSelfName(selfNameDraft) { selfNameDraft = model.selfName }
    }

    private static func selfNameMessage(_ error: MeetingsSettings.SelfNameError) -> LocalizedStringKey {
        switch error {
        case .generic:
            "Use a real name, not a word like “I” or “Speaker 1”."
        case .tooLong:
            "The name is too long (60 characters at most)."
        }
    }
}

/// "From the conversation": on by default; inactive with one line while the notes are off.
struct NamesFromConversationRow<Model: SpeakerNamesSettings>: View {
    let model: Model

    var body: some View {
        Toggle(
            isOn: Binding(get: { model.namesFromConversation }, set: { model.namesFromConversation = $0 })
        ) {
            HelpedLabel(
                title: Text("From the conversation", comment: "Settings → Meetings switch: names said in the meeting"),
                help: model.notesEnabledForNames
                    ? Text(
                        "A name someone says in the meeting goes into the transcript and notes.",
                        comment: "Settings → Meetings: help under From the conversation")
                    : Text(
                        "Works when notes are on.",
                        comment: "Settings → Meetings: why From the conversation is inactive"))
        }
        .accessibilityLabel(
            Text("From the conversation", comment: "Settings → Meetings switch: names said in the meeting")
        )
        .disabled(!model.notesEnabledForNames)
    }
}
