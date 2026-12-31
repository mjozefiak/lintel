import AppKit
import LintelAudio
import LintelKit
import LintelProviders
import LintelSpeech
import SwiftUI

/// The settings pane, the setup step and the Permissions test of `MeetingsPlugin`, with the models they share.
@MainActor
final class MeetingsUI {
    static let recordCommandID = "meetings.record"
    static let onboardingStepID = "meetings.setup"
    /// `Models/speech` is shared with dictation (ADR 0006); the diarization model has a folder of its own.
    static let speechDirectoryName = "speech"
    static let diarizationDirectoryName = "diarization"
    /// The built-in language models are shared with dictation's formatting (`Models/llm/`).
    static let llmDirectoryName = "llm"

    let model: MeetingsSettingsModel
    /// The "in use" check and the removal reservation the model cards use; the Models pane gets the same through
    /// `MeetingsPlugin.modelUsage`.
    let usage: MeetingsModelUsage
    /// `Models/llm/`, shared with dictation; the notes model's file is found here.
    let llmManager: ModelManager

    init(
        context: PluginContext, settings: MeetingsSettings, library: MeetingsLibrary, activity: MeetingActivity,
        authorizer: any MicrophoneAuthorizer,
        manager: @MainActor (URL) -> ModelManager = { url in
            ModelManagers.shared.manager(for: url)
        },
        makeSelfTest: @escaping @MainActor () -> SystemAudioSelfTest,
        pickFolder: @escaping @MainActor () -> URL? = { MeetingsUI.chooseModelFolder() },
        usage: MeetingsModelUsage? = nil, notes service: NotesService, providerRunner: ProviderRunner? = nil,
        changed: (@Sendable () -> Void)? = nil
    ) {
        let usage =
            usage
            ?? .live(activity: activity, isProcessing: { [weak library] in library?.isProcessing ?? false })
        self.usage = usage
        let speechManager = manager(
            context.modelsDirectory.appending(path: Self.speechDirectoryName, directoryHint: .isDirectory))
        let diarizationManager = manager(
            context.modelsDirectory.appending(path: Self.diarizationDirectoryName, directoryHint: .isDirectory))
        let speech = MeetingsModelCardModel(
            package: ModelCatalog.package(id: settings.speechModelID) ?? ModelCatalog.parakeetUltra,
            manager: speechManager, usage: usage, customFolder: { settings.speechModelFolder },
            setCustomFolder: { settings.setSpeechModelFolder($0) }, pickFolder: pickFolder)
        let diarization = MeetingsModelCardModel(
            package: ModelCatalog.diarizationCommunity1, manager: diarizationManager, usage: usage,
            customFolder: { settings.diarizationModelFolder },
            setCustomFolder: { settings.setDiarizationModelFolder($0) }, pickFolder: pickFolder)
        let llmManager = manager(
            context.modelsDirectory.appending(path: Self.llmDirectoryName, directoryHint: .isDirectory))
        self.llmManager = llmManager
        let workspace = context.workspace
        let pasteboard = context.pasteboard
        let providerSettings = settings
        let provider = ProviderChoiceModel(
            settings: settings, service: service,
            probe: { descriptor in
                await ProviderCheck.report(of: descriptor.id, runner: providerRunner, settings: providerSettings)
            },
            tryOut: { id, model in
                guard let providerRunner else { return .unavailable }
                return await providerRunner.tryOut(provider: id, model: model)
            },
            openURL: { url in Task { try? await workspace.open(url) } },
            copyText: { pasteboard.setString($0) },
            chooseFile: { providerSettings.qaProviderBinary ?? MeetingsUI.chooseProviderBinary() },
            changed: context.resultsChanged,
            lastMarked: { [library] in
                guard let store = library.store,
                    let entries = try? store.libraryEntries(matching: nil, filter: .all, limit: 100),
                    let entry = entries.first(where: { $0.notesProvider != nil }),
                    let id = entry.notesProvider,
                    let chip = ProviderMark.chip(provider: id, model: entry.notesProviderModel),
                    let name = MeetingsSettings.knownProviders.first(where: { $0.id.rawValue == id })?.displayName
                else { return nil }
                return ProviderChoiceModel.EarlierMark(
                    title: MeetingLibraryPresentation.title(entry), chip: chip, provider: name)
            })
        _ = providerSettings
        model = MeetingsSettingsModel(
            settings: settings, library: library,
            privacy: MeetingsPrivacyActions(
                library: library, spool: SpoolStorage(pluginDirectory: context.storageDirectory),
                activity: activity,
                // The meetings are gone: whoever lists the notes or the actions, and a detection that runs, hears it.
                changed: changed ?? context.resultsChanged),
            speech: speech, diarization: diarization,
            systemAudioTest: SystemAudioTestModel(makeTest: makeSelfTest, blocked: { activity.isActive }),
            notes: NotesSettingsModel(settings: settings, service: service, manager: llmManager), provider: provider,
            authorizer: authorizer, openURL: { url in Task { try? await workspace.open(url) } },
            accountName: { providerSettings.qaAccountName ?? NSFullUserName() },
            speechLanguages: context.speechLanguages,
            isWhisperInstalled: {
                let whisper = ModelCatalog.whisperLargeV3Turbo
                let folder = settings.speechModelID == whisper.id ? settings.speechModelFolder : nil
                return await speechManager.location(of: whisper, customFolder: folder).folder != nil
            })
        let countersStore = CaptureCountersStore(directory: context.storageDirectory)
        model.captureCounters = { countersStore.load() }
        model.copyText = { pasteboard.setString($0) }
        let keptNoteCopies = context.keptNoteCopies
        let deleteKeptNoteCopies = context.deleteKeptNoteCopies
        model.keptCopies = { await keptNoteCopies(MeetingsPlugin.manifest.id) }
        model.deleteKeptCopies = { await deleteKeptNoteCopies(MeetingsPlugin.manifest.id, false) }
        let keptNoteCopiesAreUnreadable = context.keptNoteCopiesAreUnreadable
        model.copiesUnreadable = { await keptNoteCopiesAreUnreadable(MeetingsPlugin.manifest.id) }
    }

    /// "Choose File…": the provider's CLI; `ProviderLocator` validates it before any use.
    static func chooseProviderBinary() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Choose", comment: "Button of the model folder picker")
        return panel.runModal() == .OK ? panel.url : nil
    }

    private static func chooseModelFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Choose", comment: "Button of the model folder picker")
        panel.message = String(
            localized: "Choose the folder that contains the model's files.",
            comment: "Message of the meetings model folder picker")
        return panel.runModal() == .OK ? panel.url : nil
    }
}

extension MeetingsPlugin {
    public var onboardingSteps: [OnboardingStep] {
        let model = ui.model
        return [
            OnboardingStep(
                id: MeetingsUI.onboardingStepID,
                title: LocalizedStringResource("Meetings", comment: "Plugin name of meeting transcription"),
                symbolName: "person.2.wave.2",
                text: MeetingsSetupView.text,
                goal: .meetingNotes
            ) {
                AnyView(MeetingsSetupView(model: model))
            }
        ]
    }

    public func settingsPane() -> AnyView? {
        // The recorder needs its command, which arrives with the record command (step 1.10).
        let recorder =
            commands.contains { $0.id == MeetingsUI.recordCommandID }
            ? context.makeShortcutRecorder(MeetingsUI.recordCommandID) : nil
        return AnyView(
            MeetingsSettingsPane(
                model: ui.model, recorder: recordShortcutRecorder, isActive: controller != nil,
                actions: actionsSettings, connectedApps: context.makeConnectedApps(controller != nil),
                openModels: context.openModels))
    }

    /// The rows of the pane, for the pages of Settings. Like `settingsPane()` it opens nothing and starts nothing;
    /// a view is made when its page draws it. The actions card and the shell's "Connected apps" card under it stay on
    /// today's pane and have no section yet, and the system audio test stands with its permission
    /// (`permissionAccessory`).
    public func settingsSections() -> [SettingsSection] {
        func section(
            _ id: String, _ page: SettingsPageID, _ group: SettingsPageGroupID, order: Int, isMore: Bool = false,
            rows: [SettingsRowInfo],
            @ViewBuilder view: @escaping @MainActor @Sendable (MeetingsPlugin) -> some View
        ) -> SettingsSection {
            SettingsSection(
                id: id, page: page, group: group, order: order, isMore: isMore, rows: rows,
                onShow: { [self] in await refreshSettingsPage() },
                makeView: { [self] in AnyView(view(self)) })
        }
        return [
            section("meetings.shortcut", .meetings, .recording, order: 10, rows: MeetingsSettingsRows.shortcut) {
                MeetingsShortcutRow(recorder: $0.recordShortcutRecorder)
            },
            section("meetings.suggest", .meetings, .recording, order: 20, rows: MeetingsSettingsRows.suggest) {
                MeetingsSuggestRows(model: $0.ui.model)
            },
            section("meetings.yourName", .meetings, .recording, order: 30, rows: MeetingsSettingsRows.yourName) {
                SelfNameRow(model: $0.ui.model)
            },
            section(
                "meetings.writeNotes", .meetings, .afterMeeting, order: 10, rows: MeetingsSettingsRows.writeNotes
            ) {
                MeetingsWriteNotesRow(model: $0.ui.model)
            },
            section("meetings.retention", .meetings, .keeping, order: 10, rows: MeetingsSettingsRows.retention) {
                MeetingsRetentionRow(model: $0.ui.model)
            },
            section(
                "meetings.keepRecordings", .meetings, .keeping, order: 20, rows: MeetingsSettingsRows.keepRecordings
            ) {
                MeetingsKeepRecordingsRow(model: $0.ui.model)
            },
            section(
                "meetings.reminder", .meetings, .keeping, order: 30, isMore: true,
                rows: MeetingsSettingsRows.reminder
            ) {
                MeetingsReminderRow(model: $0.ui.model)
            },
            section("meetings.names", .meetings, .keeping, order: 40, isMore: true, rows: MeetingsSettingsRows.names) {
                NamesFromConversationRow(model: $0.ui.model)
            },
            section(
                "meetings.suggestionApps", .meetings, .keeping, order: 60, isMore: true,
                rows: MeetingsSettingsRows.suggestionApps
            ) {
                MeetingsSuggestionAppsRows(model: $0.ui.model)
            },
            section(
                "meetings.diagnostics", .meetings, .keeping, order: 80, isMore: true,
                rows: MeetingsSettingsRows.diagnostics
            ) {
                MeetingsDiagnosticsRow(model: $0.ui.model)
            },
            section("meetings.inputDevice", .models, .input, order: 20, rows: MeetingsSettingsRows.inputDevice) {
                MeetingsInputDeviceRow(model: $0.ui.model)
            },
            section("meetings.languages", .models, .input, order: 40, rows: MeetingsSettingsRows.languages) {
                MeetingsLanguagesRow(model: $0.ui.model, openModels: $0.context.openModels)
            },
            section("meetings.speechModel", .models, .speech, order: 20, rows: MeetingsSettingsRows.speechModel) {
                MeetingsSpeechModelRows(model: $0.ui.model, openModels: $0.context.openModels)
            },
            section("meetings.notesWriter", .models, .textModel, order: 20, rows: MeetingsSettingsRows.notesWriter) {
                NotesWrittenBySections(
                    provider: $0.ui.model.provider, notes: $0.ui.model.notes, openModels: $0.context.openModels)
            },
            section("meetings.erase", .general, .eraseData, order: 30, rows: MeetingsSettingsRows.erase) {
                MeetingsClearLibraryRow(model: $0.ui.model)
                MeetingsTemporaryRecordingsRow(model: $0.ui.model)
                MeetingsKeptRecordingsRows(model: $0.ui.model)
            },
        ]
    }

    /// The recorder needs its command, which arrives with the record command (step 1.10).
    private var recordShortcutRecorder: AnyView? {
        commands.contains { $0.id == MeetingsUI.recordCommandID }
            ? context.makeShortcutRecorder(MeetingsUI.recordCommandID) : nil
    }

    /// What a shown page of Settings starts, the same work as the pane's.
    private func refreshSettingsPage() async {
        await actionsSettings?.refresh()
        await ui.model.refresh()
    }

    public func permissionAccessory(for permission: Permission) -> AnyView? {
        guard permission == .systemAudioRecording else { return nil }
        let model = ui.model
        return AnyView(
            SystemAudioPermissionAccessory(
                test: model.systemAudioTest, openSettings: { model.openSystemAudioSettings() }))
    }

    /// The Access step's reason for hearing the other people in a call, in plain words (spec
    /// `2026-11-24-first-run-onboarding`). The microphone keeps the shell's generic reason. Nothing reads this yet.
    public func permissionReason(for permission: Permission) -> LocalizedStringResource? {
        guard permission == .systemAudioRecording else { return nil }
        return LocalizedStringResource(
            "So notes include what the others say.",
            comment: "Onboarding Access step: why meeting notes need the call's audio")
    }
}
