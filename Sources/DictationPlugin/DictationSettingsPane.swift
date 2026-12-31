import LintelKit
import LintelSpeech
import LintelUI
import SwiftUI

/// Settings → Dictation: `DictationPaneContent` on the `SettingsPane` template (prototype `set-dictation`, spec
/// step 5.1). The banner is the host's, from `DictationPlugin.settingsStatus`.
struct DictationSettingsPane: View {
    @Bindable var model: DictationSettingsModel
    @Bindable var formatting: FormattingSettingsModel
    @Bindable var history: HistorySettingsModel
    @Bindable var vocabulary: VocabularyPanelModel
    let recorder: AnyView
    /// `false` while the plugin is off (the main window shows the pane dimmed): the pane then probes no
    /// server and reads no model folder (`settingsPane()` must not start work while inactive).
    var isActive = true
    /// `PluginContext.openModels`: the Models pane on the package's row.
    var openModels: (String?) -> Void = { _ in }
    /// The rows of the dictation numbers; `nil` while Start is not released.
    var numbers: DictationNumbersModel?

    var body: some View {
        DictationPaneContent(
            model: model, formatting: formatting, history: history, vocabulary: vocabulary, recorder: recorder,
            isActive: isActive,
            openModels: openModels, numbers: numbers)
    }
}

/// The Dictation pane (prototype `set-dictation`): Basics (Dictate, Speech model with its
/// one-line summary, Tidy up my text and, at Standard, where it runs), a collapsed Advanced (Input device,
/// restore the clipboard) and History (Keep a history, Keep for, At most, Clear History…). The model, the
/// microphone and the history's state are the host's banner; downloads live in Models, the microphone in
/// Permissions.
///
/// Today's page, put together from the rows the settings sections draw (`DictationPlugin.settingsSections()`).
struct DictationPaneContent: View {
    let model: DictationSettingsModel
    let formatting: FormattingSettingsModel
    let history: HistorySettingsModel
    let vocabulary: VocabularyPanelModel
    let recorder: AnyView
    var isActive = true
    var openModels: (String?) -> Void = { _ in }
    var numbers: DictationNumbersModel?

    var body: some View {
        SettingsPane(
            dataTitle: LocalizedStringResource("History", comment: "Dictation settings section title")
        ) {
            Section {
                DictationShortcutRow(recorder: recorder)
                DictationSpeechModelRow(model: model, openModels: openModels)
                DictationLanguagesRow(model: model, openModels: openModels)
                DictationTidyUpRow(formatting: formatting)
                DictationTextModelRows(formatting: formatting, openModels: openModels)
            } header: {
                Text("Basics", comment: "Settings pane section title: the main settings of a pane")
                    .settingsSectionHeader()
            }
            VocabularySection(model: vocabulary, isActive: isActive)
        } advanced: {
            DictationInputDeviceRow(model: model)
            DictationRestoreClipboardRows(model: model)
        } data: {
            DictationHistoryRows(history: history)
            DictationHistoryLimitRow(history: history)
            DictationClearHistoryRows(history: history)
            if let numbers { DictationNumbersRows(model: numbers) }
        }
        .task(id: isActive) {
            guard isActive else { return }
            vocabulary.reload()
            await model.refresh()
            await formatting.refresh()
        }
    }
}

// The rows of Settings → Dictation, one view for each piece a page places on its own. They draw rows only: the card,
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

struct DictationShortcutRow: View {
    let recorder: AnyView

    var body: some View {
        LabeledContent {
            recorder
        } label: {
            HelpedLabel(
                title: Text("Dictate", comment: "Menu item and command that starts dictation"),
                help: Text(
                    "Press to start and again to stop, or hold.",
                    comment: "Settings → Dictation: help under the Dictate shortcut"))
        }
    }
}

struct DictationSpeechModelRow: View {
    let model: DictationSettingsModel
    let openModels: (String?) -> Void
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        LabeledContent {
            Picker(selection: Binding(get: { model.speechModelID }, set: { model.selectSpeechModel($0) })) {
                ForEach(model.packages) { package in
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
            ModelChoiceRow(title: model.package.title, state: model.choiceState, style: .help) {
                openModels(model.package.id)
            }
            if model.usesCustomFolder {
                UseDownloadedModelButton { model.useDownloadedModel() }
            }
        }
    }
}

/// Shared with Meetings (spec 2026-11-23-automatic-language-detection): for every model, not only Whisper.
struct DictationLanguagesRow: View {
    let model: DictationSettingsModel
    let openModels: (String?) -> Void

    var body: some View {
        SpeechLanguagesSetting(
            settings: model.speechLanguages, options: DictationSettingsModel.speechLanguageOptions,
            whisperInstalled: model.whisperInstalled
        ) {
            openModels(ModelCatalog.whisperLargeV3Turbo.id)
        }
    }
}

struct DictationTidyUpRow: View {
    @Bindable var formatting: FormattingSettingsModel

    var body: some View {
        TidyUpRow(
            choice: $formatting.choice, choices: formatting.choices, showsSmallModelHint: formatting.showsSmallModelHint
        )
    }
}

/// Where the tidying runs, its model and "Try it". They belong to Standard; Light runs on rules and needs none of
/// them, so this draws nothing then.
struct DictationTextModelRows: View {
    let formatting: FormattingSettingsModel
    let openModels: (String?) -> Void
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        if formatting.usesModel {
            cleanupRows
        }
    }

    @ViewBuilder private var cleanupRows: some View {
        TidySourceRows(formatting: formatting)
        if formatting.isProvider {
            // Claude has its own rows (the model, what is sent, the status), drawn by `TidySourceRows`.
        } else if formatting.isBuiltIn {
            MenuPicker(
                selection: Binding(
                    get: { formatting.builtInModel.id }, set: { formatting.chooseBuiltInModel($0) }),
                title: Text("Model", comment: "Dictation settings label of the formatting model")
            ) {
                ForEach(formatting.builtInModels) { entry in
                    Text(entry.package.title).font(textSize.font(.body)).tag(entry.id)
                }
            } label: {
                Text("Model", comment: "Dictation settings label of the formatting model")
                    .font(textSize.font(.body))
                ModelChoiceRow(
                    title: formatting.builtInModel.package.title, state: formatting.builtInChoiceState, style: .help
                ) {
                    openModels(formatting.builtInModel.id)
                }
            }
        } else {
            ServerModelRows(formatting: formatting)
        }
        if formatting.hasTarget {
            tryRows
        }
    }

    @ViewBuilder private var tryRows: some View {
        LabeledContent {
            Button {
                formatting.tryIt()
            } label: {
                Text("Try it", comment: "Dictation settings button that cleans up a sample text")
                    .font(textSize.font(.body))
            }
            .disabled(formatting.tryState == .running)
        } label: {
            Text(FormattingSettingsModel.sample)
                .font(textSize.font(.callout))
                .foregroundStyle(LintelBrand.secondaryText)
        }
        switch formatting.tryState {
        case .idle: EmptyView()
        case .running: ProgressView().controlSize(.small)
        case .result(_, let text, let cleaned):
            VStack(alignment: .leading, spacing: 4) {
                Text(text)
                    .font(textSize.font(.body))
                    .textSelection(.enabled)
                if !cleaned {
                    Text(
                        "The server did not give a usable answer, so this is the raw text.",
                        comment: "Dictation settings note when Try it fell back to the raw text"
                    )
                    .font(textSize.font(.callout))
                    .foregroundStyle(LintelBrand.statusAttention)
                }
            }
        }
    }
}

struct DictationInputDeviceRow: View {
    @Bindable var model: DictationSettingsModel
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        MenuPicker(selection: $model.inputDevice) {
            Text("System default", comment: "Dictation input device choice that follows the system").font(
                textSize.font(.body)
            ).tag(String?.none)
            ForEach(model.devices) { device in
                Text(device.name).font(textSize.font(.body)).tag(Optional(device.uid))
            }
        } label: {
            Text("Input device", comment: "Dictation settings label")
                .font(textSize.font(.body))
        }
    }
}

struct DictationRestoreClipboardRows: View {
    @Bindable var model: DictationSettingsModel
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        Toggle(isOn: $model.restoresClipboard) {
            Text("Restore the clipboard after pasting", comment: "Dictation settings toggle")
                .font(textSize.font(.body))
        }
        SettingsFooter(
            LocalizedStringResource(
                "Lintel pastes through the clipboard and puts back what was there a second later.",
                comment: "Settings → Dictation: footer under the clipboard restore switch"))
    }
}

/// "Keep a history" and "Keep for".
struct DictationHistoryRows: View {
    @Bindable var history: HistorySettingsModel
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        Toggle(isOn: $history.isEnabled) {
            HelpedLabel(
                title: Text("Keep a history", comment: "Settings → Dictation: switch that keeps finished dictations"),
                help: Text(
                    "Encrypted on this Mac.", comment: "Settings → Clipboard: help under History in Data"))
        }
        // On the row that is always there, as every question of a settings row.
        .sheet(isPresented: $history.asksAboutOldEntries) {
            TurnOffHistorySheet(
                entries: history.history.entryCount, days: history.retentionDays,
                keptCopies: history.keptCopyCount, copiesUnreadable: history.keptCopiesUnreadable,
                keep: { history.keepOldEntries() }, delete: { history.deleteOldEntries() },
                cancel: { history.keepHistoryOn() })
        }
        MenuPicker(selection: $history.retentionDays) {
            ForEach(history.dayChoices(), id: \.self) { days in
                Text("\(days) days", comment: "Dictation settings retention choice").font(textSize.font(.body)).tag(
                    days)
            }
        } label: {
            Text("Keep for", comment: "Dictation settings label of the retention period")
                .font(textSize.font(.body))
        }
    }
}

/// "At most".
struct DictationHistoryLimitRow: View {
    @Bindable var history: HistorySettingsModel
    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        MenuPicker(selection: $history.maximumEntries) {
            ForEach(history.entryChoices(), id: \.self) { count in
                Text("\(count) entries", comment: "Dictation settings entry limit choice").font(textSize.font(.body))
                    .tag(count)
            }
        } label: {
            Text(
                LocalizedStringResource(
                    "At most (dictation)", defaultValue: "At most",
                    comment: "Dictation settings label of the entry limit")
            )
            .font(textSize.font(.body))
        }
        .disabled(!history.limitApplies)
    }
}

/// "Clear History…" with its confirmation, and why the history failed.
struct DictationClearHistoryRows: View {
    let history: HistorySettingsModel
    @Environment(\.lintelTextSize) private var textSize
    @State private var confirmsClear = false

    var body: some View {
        // The confirmation hangs on the row that is always there: on the group of the two rows it would be attached
        // twice.
        LabeledContent {
            Button(role: .destructive) {
                // The number of copies Notes keeps is read first, so the sheet can say it.
                Task {
                    await history.refreshKeptCopies()
                    confirmsClear = true
                }
            } label: {
                Text("Clear History…", comment: "Dictation settings button that deletes the history")
                    .font(textSize.font(.body))
            }
            .lintelDestructiveButton()
            // Also with the history off, while entries from before are still there.
            .disabled(!history.canClear)
        } label: {
            Text("History", comment: "Dictation settings section title")
                .font(textSize.font(.body))
        }
        .destructiveConfirmation(
            isPresented: $confirmsClear,
            HistorySection.confirmationInMainWindow(
                keptCopies: history.keptCopyCount, copiesUnreadable: history.keptCopiesUnreadable),
            onConfirmWithOption: { alsoDeleteKeptCopies in
                history.clear(alsoDeleteKeptCopies: alsoDeleteKeptCopies)
            }
        )
        if let message = history.errorMessage {
            Text(message)
                .font(textSize.font(.callout))
                .foregroundStyle(LintelBrand.statusError)
                .settingsNote()
        }
        if history.deletionFailed {
            VStack(alignment: .leading, spacing: LintelSpacing.s) {
                Text(
                    "History is off, but the old entries couldn’t be deleted.",
                    comment: "Settings → Dictation: deleting after switching the history off failed"
                )
                .font(textSize.font(.callout))
                .foregroundStyle(LintelBrand.statusError)
                .fixedSize(horizontal: false, vertical: true)
                Button {
                    history.retryDeletingOldEntries()
                } label: {
                    Text("Try Again", comment: "Settings banner button that retries what failed")
                        .font(textSize.font(.body))
                }
                .buttonStyle(LintelSecondaryButtonStyle())
            }
            .settingsNote()
        }
    }
}

/// The rows of the user's own server in "Tidy up with": the server, its model, where that model runs and the
/// address. A view of its own so the design gallery draws the real rows.
struct ServerModelRows: View {
    @Bindable var formatting: FormattingSettingsModel

    @Environment(\.lintelTextSize) private var textSize

    var body: some View {
        if formatting.endpoints.isEmpty {
            LabeledContent {
                if formatting.isProbing {
                    ProgressView().controlSize(.small)
                }
            } label: {
                Text(
                    formatting.isProbing ? "Looking for a server…" : "No server found on this Mac",
                    comment: "Dictation settings status of the formatting server"
                )
                .font(textSize.font(.body))
            }
        } else {
            MenuPicker(
                selection: Binding(
                    get: { formatting.selectedEndpoint },
                    set: { if let url = $0 { formatting.chooseEndpoint(url) } })
            ) {
                ForEach(formatting.endpoints) { endpoint in
                    Text(endpoint.name).font(textSize.font(.body)).tag(Optional(endpoint.baseURL))
                }
            } label: {
                Text("Server", comment: "Dictation settings label of the formatting server")
                    .font(textSize.font(.body))
            }
            MenuPicker(selection: Binding(get: { formatting.selectedModel }, set: { formatting.chooseModel($0) })) {
                ForEach(formatting.models, id: \.self) { name in
                    Text(name).font(textSize.font(.body)).tag(Optional(name))
                }
            } label: {
                Text("Model", comment: "Dictation settings label of the formatting model")
                    .font(textSize.font(.body))
            }
            if formatting.selectedModel == nil {
                TidySourceText.noModel
                    .settingsExplanation()
                    .settingsNote()
            }
            if let line = TidySourceText.modelLocality(formatting.selectedLocality) {
                line.font(textSize.font(.callout))
                    .foregroundStyle(
                        formatting.selectedLocality == .elsewhere
                            ? LintelBrand.statusAttention : LintelBrand.secondaryText
                    )
                    .fixedSize(horizontal: false, vertical: true)
                    .settingsNote()
            }
        }
        LabeledContent {
            TextField(text: $formatting.address, prompt: Text(verbatim: "http://127.0.0.1:11434")) {
                Text("Address", comment: "Dictation settings label of the formatting server address")
            }
            .labelsHidden()
            .font(textSize.font(.body))
            .onSubmit { formatting.checkAddress() }
            .settingsField()
        } label: {
            Text("Address", comment: "Dictation settings label of the formatting server address")
                .font(textSize.font(.body))
        }
        if formatting.addressError {
            Text(
                "Only addresses on this Mac are allowed: localhost, 127.x.x.x or [::1].",
                comment: "Dictation settings error for a server address that is not on this Mac"
            )
            .font(textSize.font(.callout))
            .foregroundStyle(LintelBrand.statusError)
            .settingsNote()
        }
        SettingsFooter(
            LocalizedStringResource(
                "Recommended: Qwen3.6-35B-A3B (4-bit). Best Polish: Bielik-11B-v3.0-Instruct. Light: Qwen3-4B-Instruct-2507.",
                comment: "Dictation settings recommendation of formatting models"))
    }
}

extension HistorySection {
    /// Clear History: also says that copies edited or commented on in Notes stay, with the "Also delete kept
    /// copies" checkbox (owner decision L1-39), or that Notes is locked.
    static func confirmationInMainWindow(keptCopies: Int, copiesUnreadable: Bool = false) -> DestructiveConfirmation {
        if copiesUnreadable { return confirmation.with(note: DestructiveConfirmation.notesLocked) }
        return keptCopies > 0 ? confirmation.with(option: .keptNotesCopies(count: keptCopies)) : confirmation
    }
}
