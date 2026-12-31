import Foundation
import LintelAudio
import LintelKit
import LintelProviders
import LintelSpeech
import LintelUI
import SwiftUI

/// Meeting transcription and notes (spec: Transkrypcja spotkań i notatki). Registered in `PluginRegistry`
/// since step 1.10, which adds the record command (`meetings.record`, ⌃⌥M), the HUD and `MeetingController`.
/// Step 1.11 adds the command `meetings.library` and its list mode (`MeetingsPlugin+Library.swift`).
///
/// The library is `Plugins/meetings/meetings.sqlite` (SQLCipher, key in the Keychain item
/// `com.lintelapp.meetings`). Transcripts and notes are other people's conversations: they never reach a log, the
/// pasteboard (except an explicit copy) or `ranking.sqlite`. Settings: `plugins.meetings.*`
/// (see `MeetingsSettings.Key`). Disabled by default.
@MainActor
public final class MeetingsPlugin: LintelPlugin {
    public nonisolated static let manifest = PluginManifest(
        id: "meetings",
        displayName: LocalizedStringResource("Meetings", comment: "Plugin name of meeting transcription"),
        symbolName: "person.2.wave.2",
        order: 50,
        // The core since the owner decision of 2026-11-24: on for a new install.
        defaultEnabled: true,
        settingsGroup: .voice,
        summary: LocalizedStringResource(
            "Record meetings, keep notes.", comment: "Settings → Features: what Meetings does")
    )

    let context: PluginContext
    let settings: MeetingsSettings
    #if DEBUG
    private var qaHUD: MeetingHUDQA?
    private var qaSuggestionHUD: SuggestionHUDQA?
    private var qaSpeakers: MeetingSpeakersQA?
    #endif
    let library: MeetingsLibrary
    /// True while a session records or processes; the session owner (step 1.10) calls `begin()` / `end()`.
    let activity = MeetingActivity()
    let ui: MeetingsUI
    let runtime: MeetingsRuntime
    let libraryActions: MeetingsLibraryActions
    /// Writes the notes of finished meetings in the background (Phase 2).
    let notes: NotesService
    /// The recorded meetings as a Notes source (`noteSources`); its change streams end on `deactivate()`.
    let noteSource: MeetingNoteSource
    /// Looks for the follow-ups of a meeting after its notes (`Actions/`). It can run nothing yet: the release gate is
    /// off and it has no detector.
    let actions: ActionsService
    /// The actions card of Settings → Meetings; `nil` while the actions are not released.
    let actionsSettings: MeetingActionsSettingsModel?
    let actionSource: MeetingActionSource
    /// Says when "Ready · N actions" is due.
    let readyActions: ReadyActionsAnnouncer
    /// The menu bar dot for actions that wait and were not shown.
    let actionsDot: ActionsDot
    /// The Notes window's live recording (`LintelPlugin.liveRecorder`, notes explorer step 2.3): an adapter over
    /// the controller that follows it between `activate()` and `deactivate()`.
    let liveRecorderAdapter: MeetingsLiveRecorder
    private let noteChanges = NoteChangeHub()
    private let actionChanges = NoteChangeHub()
    /// `resultsChanged` plus a signal for the Notes source's change streams (and, once released, the actions).
    let changed: @Sendable () -> Void
    private let relay = MeetingControllerRelay()
    private let hud: any HUDPresenter
    /// The HUDs, Core Audio, the tone, the microphone permission and the sessions (`MeetingsSystem`).
    let system: MeetingsSystem
    /// Exists while the plugin is active.
    private(set) var controller: MeetingController?
    /// A controller whose session was still processing when the plugin was switched off. It keeps the library
    /// open until the session ends (`deactivate()`).
    private(set) var lingeringController: MeetingController?
    /// Whether a recording started from outside the window puts the closed main window up
    /// (`PluginContext.showLiveRecording`). Off until the owner decides: the window lists other meetings' titles,
    /// which others would read on a shared screen.
    static let opensWindowForRecording = false
    /// `opensWindowForRecording`; a test turns it on before `activate()`.
    var opensWindow = MeetingsPlugin.opensWindowForRecording
    /// Changes the controller's dependencies before it is built (tests give it fakes).
    var adjustControllerDependencies: ((inout MeetingController.Dependencies) -> Void)?
    /// Exists while the plugin is active (`MeetingsPlugin+Suggestions.swift`); it listens only while
    /// `plugins.meetings.suggestMeetings` is on.
    var detector: MeetingDetector?
    /// Changes the detector's dependencies before it is built (tests give it fakes, so no test reaches
    /// Core Audio).
    var adjustDetectorDependencies: ((inout MeetingDetector.Dependencies) -> Void)?
    let suggestionRelay = SuggestionRelay()
    let suggestionHUD: any SuggestionPresenter
    /// Where app activations are posted (tests use their own centre).
    var appActivationCenter: NotificationCenter = .default
    private var activationObserver: AppActivationObserver?
    /// While the plugin is active and actions are released: sleep voids what waits to be sent.
    private var sleepObserver: ActionsSleepObserver?
    /// Listens to the shared "Languages I speak" while active: a change may switch the engine of the next
    /// recording, so the banner and `modelUsage` are read again.
    private var languageChanges: Task<Void, Never>?
    /// Set by `stopCapture()` until the next `activate()`: an activation under way starts no jobs.
    private var isStopping = false

    /// The shell builds the plugin from its type; `MeetingsSystem.standard` is `live` in the app.
    public convenience init(context: PluginContext) {
        self.init(context: context, authorizer: nil, system: .standard)
    }

    /// `authorizer` replaces the system's microphone permission in the settings and the banner (tests); `nil`
    /// takes the one of `system`. `system` holds everything that reaches the screen, the speakers, the
    /// microphone or Core Audio (tests pass fakes). `adjustActionsDependencies` changes the actions dependencies
    /// before the service is built (tests turn the release gate on); `nil` in the app. `physicalMemory` and
    /// `actionsDownload` stand in for the Mac's memory and the download of the actions model (tests).
    init(
        context: PluginContext, authorizer: (any MicrophoneAuthorizer)?, system: MeetingsSystem = .standard,
        adjustActionsDependencies: ((inout ActionsService.Dependencies) -> Void)? = nil,
        adjustNotesDependencies: ((inout NotesService.Dependencies) -> Void)? = nil,
        physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory,
        actionsDownload: ActionsModelDownload? = nil
    ) {
        self.context = context
        let settings = MeetingsSettings(context.settings, physicalMemory: physicalMemory)
        self.settings = settings
        #if DEBUG
        // A `--qa` run's microphone permission, self-test and tracks are never the real ones (`QAAudio`).
        let system = settings.qaAudio == nil ? system : system.forQAAudio()
        #endif
        self.system = system
        let runtime = MeetingsRuntime(context: context, settings: settings)
        self.runtime = runtime
        let resultsChanged = context.resultsChanged
        let noteChanges = noteChanges
        let actionChanges = actionChanges
        let providerRelay = ProviderBoardRelay()
        let actionsRelay = ActionsServiceRelay()
        let notesRelay = NotesServiceRelay()
        let dotRelay = ActionsServiceRelay()
        let changed: @Sendable () -> Void = {
            resultsChanged()
            noteChanges.notify()
            actionChanges.notify()
            providerRelay.notify()
            actionsRelay.notify()
            notesRelay.notify()
            dotRelay.notify()
        }
        self.changed = changed
        library = MeetingsLibrary(
            directory: context.storageDirectory, keychain: context.keychain, settings: settings,
            clock: context.clock,
            spool: Self.spoolStorage(context: context, settings: settings),
            makeResumer: { store, keys, spool in runtime.makeResumer(store: store, keys: keys, spool: spool) },
            logger: context.logger, changed: changed)
        let llmManager = ModelManagers.shared.manager(
            for: context.modelsDirectory.appending(path: MeetingsUI.llmDirectoryName, directoryHint: .isDirectory),
            logger: context.logger)
        // The one runner: the notes jobs run content through it, the settings only probe and test through it.
        let providerRunner = system.makeProviderRunner(context.cachesDirectory) { settings.notesProviderBinary }
        let llmFile: @Sendable (LLMModel) async -> URL? = { model in
            await llmManager.location(of: model.package).folder.flatMap { model.fileURL(in: $0) }
        }
        let connectors = context.connectors
        let relay = relay
        let readyActions = ReadyActionsAnnouncer(
            store: { [weak library] in library?.store },
            show: { id, count in relay.controller?.showReadyActions(count, meetingID: id) })
        self.readyActions = readyActions
        var actionsDependencies = ActionsService.Dependencies(
            library: library, settings: settings, changed: changed, logger: context.logger)
        var detectorDependencies = ActionsDetector.Dependencies(
            targets: { await connectors.targets() }, runner: providerRunner, modelFile: llmFile)
        detectorDependencies.askedAgain = { [logger = context.logger] in
            logger.notice("Actions: unusableAnswer, asking once more")
        }
        actionsDependencies.detector = ActionsDetector(detectorDependencies)
        actionsDependencies.modelFile = llmFile
        // The one look at Claude's program for the actions: the queue, their tab and their settings card.
        actionsDependencies.looksAtProgram { lane in
            await ProviderCheck.report(of: .claudeCode, runner: providerRunner, settings: settings, lane: lane)
        }
        let assistantProblem = actionsDependencies.assistantProblem
        actionsDependencies.boardChanged = { actionChanges.notify() }
        actionsDependencies.actionsStored = { readyActions.actionsStored($0) }
        // The gate of the release, or the app's try-out switch (`--qa-actions` in a DEBUG build).
        actionsDependencies.isReleased =
            ActionsReleaseGate.enabled || context.releasedFeatures.contains(Self.actionsFeature)
        adjustActionsDependencies?(&actionsDependencies)
        // Also where the dependencies were given settings of their own.
        actionsDependencies.settings.shareActionCounts(of: settings)
        let actions = ActionsService(actionsDependencies)
        self.actions = actions
        let actionsDot = ActionsDot(
            store: { [weak library] in library?.store }, set: context.setMenuBarAttention)
        self.actionsDot = actionsDot
        // With the gate off there is never a job, so a change of the library has nothing to tell the service.
        if actions.isReleased {
            actionsRelay.connect { [weak actions] in actions?.libraryChanged() }
            dotRelay.connect { [weak actionsDot] in actionsDot?.refresh() }
        }
        var notesDependencies = NotesService.Dependencies(
            library: library, settings: settings,
            modelFile: llmFile,
            providerRunner: providerRunner,
            openModels: context.openModels, changed: changed, logger: context.logger,
            notesStored: { [weak actions] id, origin in
                actions?.notesStored(id, origin: origin)
                readyActions.notesStored(id)
            },
            selectionChanged: { [weak actions] in actions?.selectionChanged() })
        adjustNotesDependencies?(&notesDependencies)
        let notes = NotesService(notesDependencies)
        self.notes = notes
        // A meeting deleted while its notes are written or waiting: that job ends.
        notesRelay.connect { [weak notes] in notes?.libraryChanged() }
        // The live recorder reads the meeting's Notes key and asks the notes pipeline; `weak` so the library
        // and the service keep none of it.
        let liveRecorder = MeetingsLiveRecorder(
            dependencies: MeetingsLiveRecorder.Dependencies(
                noteKey: { [weak library] id in
                    guard let store = library?.store, let uuid = try? store.meetingUUID(id: id) else { return nil }
                    return NoteKey(pluginID: MeetingLibraryPresentation.pluginID, id: uuid)
                },
                meetingID: { [weak library] key in
                    guard key.pluginID == MeetingLibraryPresentation.pluginID, let store = library?.store
                    else { return nil }
                    return try? store.meetingID(uuid: key.id)
                },
                regenerateNotes: { [weak notes] id in notes?.regenerate(id) },
                hasNotesJob: { [weak notes] id in notes?.board.phase(of: id) != nil },
                notesBusy: { [weak notes] in notes?.isBusy ?? false },
                notesStatus: { [weak library] id in
                    guard let store = library?.store else { return nil }
                    return try? store.notesStatus(of: id)
                },
                consentReminder: { settings.consentReminder },
                notesEnabled: { settings.notesEnabled }))
        liveRecorderAdapter = liveRecorder
        library.onMeetingReady = { [weak notes, liveRecorder] id in
            // "Stop Recording" (the window's stop without notes) keeps the notes off for that meeting.
            guard !liveRecorder.suppressesNotes(id) else { return }
            notes?.meetingBecameReady(id)
        }
        library.onWillClose = { [weak notes, weak actions] in
            notes?.cancelJobs()
            actions?.cancelJobs()
        }
        libraryActions = MeetingsLibraryActions(
            library: library, pasteboard: context.pasteboard, regenerate: { notes.regenerate($0) },
            changed: changed, notes: notes.board,
            openNotesModel: { [openModels = context.openModels] in openModels(settings.builtInLLMModel.id) },
            openNote: context.openNote)
        noteSource = MeetingNoteSource(
            library: library, board: notes.board, hub: noteChanges,
            regenerate: { [weak notes] id in notes?.regenerate(id) },
            openNotesModel: { [openModels = context.openModels] in openModels(settings.builtInLLMModel.id) },
            changed: changed, retentionDays: { settings.retentionDays })
        // The choice was made on the tab: the banner and the sentences about what leaves are read again.
        let choiceMade: @MainActor @Sendable () -> Void = { [providerRelay] in
            providerRelay.target?.actionsChanged()
            resultsChanged()
        }
        // The settings card owns the one download; it is made below, after the models of the pane.
        let card = ActionsCardRelay()
        let modelChoice: @MainActor @Sendable (Int64) async -> ActionModelChoice? = { [weak actions] id in
            guard let model = card.target, let actions else { return nil }
            // A download of the chosen model is shown while it runs, whatever the tab offers besides.
            if model.isDownloading { return settings.actionsWriterChoice == .thisMac ? model.modelChoice : nil }
            guard await actions.choiceOffer(id) != nil else { return nil }
            return await model.lookForModelChoice()
        }
        actionSource = MeetingActionSource(
            library: library, settings: settings, connectors: context.connectors, board: actions.board,
            hub: actionChanges, retry: { [weak actions] id in await actions?.retry(id) ?? false },
            offer: { [weak actions] id in await actions?.searchOffer(id) },
            ask: { [weak actions] id, assistant in
                try await actions?.findActions(id, with: assistant) ?? false
            },
            question: { [weak actions] id in await actions?.consentOffer(id) },
            allow: { [weak actions] id, assistant, click in
                guard try await actions?.allowActions(id, with: assistant, click: click) == true else { return false }
                choiceMade()
                return true
            },
            choice: ActionsChoiceHooks(
                offer: { [weak actions] id in await actions?.choiceOffer(id) },
                choose: { [weak actions] id, assistant, click in
                    guard try await actions?.chooseAssistant(id, assistant, click: click) == true else { return false }
                    choiceMade()
                    return true
                },
                click: { [clicks = settings.actionsClicks] in clicks.add() },
                decline: { [weak actions] in
                    await actions?.declineChoice()
                    choiceMade()
                },
                declineAtOnce: { [weak actions] in
                    guard let told = actions?.declineChoiceAtOnce() else { return nil }
                    return Task {
                        await told.value
                        choiceMade()
                    }
                },
                only: { [weak actions] in actions?.onlyAssistant }),
            notice: ActionsNoticeHooks(
                read: { [weak actions] in actions?.searchNotice },
                shown: { [weak actions] in
                    await actions?.searchNoticeWasShown()
                    // The sentences about what leaves name the actions from now on.
                    choiceMade()
                },
                dismiss: { [weak actions] in actions?.dismissSearchNotice() },
                wait: { [weak actions] id in await actions?.searchWait(id) }),
            first: ActionsFirstSearchHooks(
                offer: { [weak actions] id in await actions?.firstSearch(id) },
                ask: { [weak actions] id, assistant in
                    try await actions?.findFirstActions(id, with: assistant) ?? false
                }),
            // Each click asks again what is offered: a tab may have been drawn before a later choice or "Not now".
            model: ActionsModelHooks(
                offer: modelChoice,
                download: { [weak actions, settings] id, click in
                    let offered = await modelChoice(id)?.state
                    // A newer click came while the disk was read: this one does nothing.
                    guard settings.isLastActionsClick(click) else { return }
                    switch offered {
                    case .download:
                        guard let download = card.target?.perform(.download) else { return }
                        // A click on this meeting's tab asks for this meeting too, also one too old to go by itself.
                        Task {
                            await download.value
                            _ = try? await actions?.findFirstActions(id, with: nil)
                        }
                    case .noSpace: _ = card.target?.perform(.checkSpace)
                    case .downloading, .downloaded, nil: break
                    }
                },
                cancel: { _ = card.target?.perform(.cancelDownload) },
                use: { [weak actions, settings] id, click in
                    let offered = await modelChoice(id)?.state
                    guard offered == .downloaded, settings.isLastActionsClick(click) else { return }
                    await card.target?.perform(.useThisMac)?.value
                    _ = try? await actions?.findFirstActions(id, with: nil)
                }),
            searchesNew: { [weak actions] in await actions?.searchesNewMeetings() ?? false },
            changed: changed,
            pasteboard: context.pasteboard,
            runs: ActionRuns(
                library: library, connectors: context.connectors, clock: context.clock, changed: changed,
                logger: context.logger))
        ui = MeetingsUI(
            context: context, settings: settings, library: library, activity: activity,
            authorizer: authorizer ?? system.microphoneAuthorizer(), makeSelfTest: system.makeSelfTest, notes: notes,
            providerRunner: providerRunner, changed: changed)
        providerRelay.target = ui.model.provider
        ui.model.provider.readActionsReach = { [weak actions] in actions?.reach ?? .off }
        ui.model.provider.readNotesChoiceActions = { [weak actions] in
            actions?.notesChoiceActions ?? NotesChoiceActions()
        }
        ui.model.provider.readNewChoiceNamesActions = { [weak actions] in actions?.newChoiceNamesActions ?? false }
        ui.model.provider.recordChoice = { [weak actions] in actions?.recordNotesProviderChoice() }
        // With the actions not released, Settings has no card for them.
        actionsSettings =
            actions.isReleased
            ? MeetingActionsSettingsModel(
                settings: settings, notesProvider: { [provider = ui.model.provider] in provider.selection },
                modelFile: llmFile,
                writerChanged: { [provider = ui.model.provider, weak actions] in
                    // The banner and the sentences about what leaves are read again at once.
                    provider.actionsChanged()
                    resultsChanged()
                    await actions?.writerChanged()
                },
                assistantProblem: { await assistantProblem(.followUp) },
                takeStep: { [workspace = context.workspace, pasteboard = context.pasteboard] step in
                    switch step {
                    case .open(let url):
                        if let url { Task { try? await workspace.open(url) } }
                    case .copy(let text): pasteboard.setString(text)
                    }
                },
                targets: { [connectors = context.connectors] in await connectors.targets() },
                appChanges: { [connectors = context.connectors] in connectors.changes() },
                isMacModelReleased: actions.isMacModelReleased,
                notesEnabled: { [notes = ui.model.notes] in notes.enabled },
                followChanges: { [provider = ui.model.provider] in _ = provider.actionsChanges },
                download: actionsDownload ?? ActionsModelDownload(manager: llmManager),
                downloadChanged: { actionChanges.notify() })
            : nil
        card.target = actionsSettings
        // The banner reads the speech model's place and the microphone; a change makes the shell read it again.
        ui.model.onStatusChange = { resultsChanged() }
        hud = system.makeHUD { relay.controller?.perform($0) }
        let suggestionRelay = suggestionRelay
        suggestionHUD = system.makeSuggestionHUD { suggestionRelay.detector?.perform($0) }
        wireSuggestionSettings()
    }

    /// The encrypted spool: in the plugin's folder, or the folder `--qa-meeting-spool-dir` names in a `--qa` run.
    static func spoolStorage(context: PluginContext, settings: MeetingsSettings) -> SpoolStorage {
        #if DEBUG
        if let folder = settings.qaAudio?.spoolDirectory { return SpoolStorage(root: folder) }
        #endif
        return SpoolStorage(pluginDirectory: context.storageDirectory)
    }

    // MARK: Lifecycle

    public func activate() async throws {
        isStopping = false
        #if DEBUG
        // `--qa-hud meeting:<state>`: draws the HUD in that state, nothing else (docs/qa.md).
        if let name = context.settings.string(MeetingHUDQA.settingName) {
            let suggestion = SuggestionHUDQA()
            let presenter = self.hud
            let hud = MeetingHUDQA(presenter: { presenter })
            // `plugins.meetings.qaHUDHover`: the suggestion pill drawn in its hover state (docs/qa.md).
            if suggestion.show(
                named: name, hover: context.settings.bool(SuggestionHUDQA.hoverSettingName, default: false))
            {
                qaSuggestionHUD = suggestion
            } else if hud.show(named: name) {
                qaHUD = hud
            } else {
                context.logger.error("Unknown --qa-hud meeting state")
            }
        }
        #endif
        await library.openInBackground()
        #if DEBUG
        // `--qa-setting plugins.meetings.qaSpeakerNames=<state>`: a fixture meeting's window (docs/qa.md).
        if let name = context.settings.string(MeetingSpeakersQA.settingName) {
            let speakers = MeetingSpeakersQA()
            if await speakers.show(named: name, library: library, pasteboard: context.pasteboard) {
                qaSpeakers = speakers
            } else {
                context.logger.error("Unknown qaSpeakerNames state or no library")
            }
        }
        #endif
        await actionSource.start()
        sleepObserver?.stop()
        sleepObserver = nil
        if actions.isReleased {
            sleepObserver = ActionsSleepObserver(center: system.makeSleepCenter()) { [actionSource] in
                actionSource.willSleep()
            }
        }
        if !isStopping { await actions.start() }
        // With the gate off the dot is never started: the menu bar hears nothing.
        if !isStopping, actions.isReleased { actionsDot.start() }
        if !isStopping { await notes.start() }
        let detector = makeDetector()
        let workspace = context.workspace
        let runtime = runtime
        let makeSession = system.makeSession
        var dependencies = MeetingController.Dependencies(
            library: library, settings: settings, authorizer: system.microphoneAuthorizer(), activity: activity,
            speechModel: { await runtime.speechLookup() }, makeSession: { makeSession(runtime, $0) },
            hud: hud, clock: context.clock, openSettings: context.openSettings,
            openURL: { url in Task { try? await workspace.open(url) } }, openModels: context.openModels,
            changed: changed, logger: context.logger)
        dependencies.recordingObserver = detector
        // Open of "Ready · N actions": the first card that waits, on the meeting's Actions tab. Without one, or when
        // no section takes the route, the meeting opens as it always does.
        dependencies.openMeeting = { [library, libraryActions, openRoute = context.openRoute] id in
            if let uuid = try? library.store?.firstWaitingAction(meetingID: id),
                openRoute(.showActions(ActionKey(pluginID: MeetingLibraryPresentation.pluginID, id: uuid)))
            {
                return
            }
            libraryActions.open(id)
        }
        dependencies.readyPillChanged = { [weak actionsDot] id in actionsDot?.pillChanged(id) }
        adjustControllerDependencies?(&dependencies)
        // The hooks carry this attachment's token: a controller left over from an earlier activation (a shutdown
        // past its timeout) never changes the status of the attachment that replaced it.
        let attachment = UUID()
        dependencies.hudObserver = { [weak liveRecorder = liveRecorderAdapter, suggestionHUD] state in
            liveRecorder?.hudChanged(state, from: attachment)
            suggestionHUD.meetingPillChanged(height: SuggestionPlacement.meetingPillHeight(state))
        }
        dependencies.userEnded = { [weak liveRecorder = liveRecorderAdapter] in
            liveRecorder?.userEnded(from: attachment)
        }
        dependencies.recordingDiscarded = { [weak liveRecorder = liveRecorderAdapter] removed in
            liveRecorder?.recordingDiscarded(recordingRemoved: removed, from: attachment)
        }
        dependencies.meetingRegistered = { [weak liveRecorder = liveRecorderAdapter] id in
            liveRecorder?.meetingRegistered(id, from: attachment)
        }
        dependencies.takesRefusal = { [weak liveRecorder = liveRecorderAdapter] problem in
            liveRecorder?.takeRefusal(problem, from: attachment) ?? false
        }
        if opensWindow { dependencies.showLiveRecording = context.showLiveRecording }
        dependencies.windowShowsReminder = { [weak liveRecorder = liveRecorderAdapter] fromWindow in
            liveRecorder?.windowShowsReminder(fromWindow: fromWindow, from: attachment) ?? false
        }
        let controller = MeetingController(dependencies)
        self.controller = controller
        relay.controller = controller
        liveRecorderAdapter.attach(controller, token: attachment)
        startDetector(detector)
        // The banner's state is known before the shell first reads it; coming back from System Settings or from
        // a download in the Models pane reads it again.
        let model = ui.model
        // It may start the provider's program (`--version`), so not once quitting has begun.
        if !isStopping { await model.refreshStatus() }
        activationObserver = AppActivationObserver(center: appActivationCenter) {
            Task { await model.refreshStatus() }
        }
        let languages = context.speechLanguages.changes
        let resultsChanged = context.resultsChanged
        languageChanges?.cancel()
        languageChanges = Task {
            for await _ in languages { resultsChanged() }
        }
    }

    public func prepareForQuit() { actionSource.prepareForQuit() }

    public func stopCapture() async {
        // Before the first wait: the meeting this ends may be ready at once.
        isStopping = true
        stopAcceptingJobs()
        await controller?.stopCapture()
    }

    private func stopAcceptingJobs() {
        notes.stopAccepting()
        actions.stopAccepting()
    }

    /// How long switching off waits for the recording's inputs before it goes on to end the recording.
    static let captureStopLimit: Duration = .seconds(3)

    /// Switches the plugin off. A recording in progress is finished first, for at most the controller's
    /// shutdown timeout (20 s). If its session is still processing after that, **the library stays open**: the
    /// meeting is registered as live (recovery, retention and "Dokończ" leave it alone) and the library is
    /// closed by a background task as soon as the session ends, unless the plugin was activated again by then.
    /// So after `deactivate()` returns, `library.status` is `.closed` only when nothing was still running.
    public func deactivate() async {
        // The streams end when this method returns (the `defer` runs last), after the library is closed or
        // handed to a lingering session; a read that starts before that may still answer, a later one throws.
        defer {
            noteChanges.finishAll()
            actionChanges.finishAll()
        }
        // Before the first wait: nothing clicked so far is sent once Meetings is being switched off.
        actionSource.switchOff()
        actionsDot.stop()
        // Its Cancel goes with the card: what has arrived stays for the next download.
        actionsSettings?.cancelDownload()
        #if DEBUG
        qaSpeakers?.close()
        qaSpeakers = nil
        #endif
        // The window's recording ends with the plugin: `.idle` and finished streams, and a `start()` still
        // waiting for the HUD is answered. The `defer` runs last, so `shutDown()` below (which hides the HUD and
        // so answers a `start()` of an attempt that never registered) always comes first.
        defer { liveRecorderAdapter.detach() }
        activationObserver?.stop()
        activationObserver = nil
        sleepObserver?.stop()
        sleepObserver = nil
        languageChanges?.cancel()
        languageChanges = nil
        stopDetector()
        // A meeting that the end of its recording makes ready starts nothing.
        stopAcceptingJobs()
        // Switched off: the microphone and the system audio stop before the jobs below are waited for.
        await controller?.stopCapture(within: Self.captureStopLimit)
        // Held actions go back first, with nothing sent. A running job is cancelled and puts its status back before the
        // library can close. The actions go before the notes: notes stored while the notes job stops must not queue
        // another one.
        await actionSource.shutDown()
        await actions.shutDown()
        await notes.shutDown()
        guard let controller else {
            await notes.owedMarksWritten()
            library.close()
            return
        }
        let ended = await controller.shutDown()
        relay.controller = nil
        self.controller = nil
        libraryActions.closeWindows()
        if ended {
            await notes.owedMarksWritten()
            library.close()
            return
        }
        lingeringController = controller
        Task { [weak self] in
            await controller.waitUntilEnded()
            guard let self, self.lingeringController === controller else { return }
            self.lingeringController = nil
            await self.notes.owedMarksWritten()
            if self.controller == nil { self.library.close() }
        }
    }

    /// "Erase Data": removes the library's Keychain item and the plugin's folder (`meetings.sqlite`, its
    /// archives and the spool). Models live in the shared `Models/` folder and stay.
    public func eraseData() async throws {
        library.actionGate.press(.everyMeeting)
        libraryActions.closeWindows()
        // Erase Data also forgets the provider choice and the hand-picked CLI (spec: "Cykl życia wyboru"), and the
        // writer of the actions: a new meeting sends nothing before a new choice.
        settings.clearNotesProvider()
        settings.setNotesProviderBinary(nil)
        settings.clearActionsWriter()
        try await library.eraseAfterOpens()
        // After the cards: while they are there, what was made for them stays written down, so no retry of one makes
        // it a second time.
        try await context.connectors.eraseCreatedRecords()
    }

    // MARK: Contributions

    public var commands: [PluginCommand] {
        let relay = relay
        let hud = hud
        return [
            PluginCommand(
                id: MeetingsUI.recordCommandID,
                title: LocalizedStringResource(
                    "Record Meeting / Stop Recording",
                    comment: "Menu item and command that starts or ends a meeting recording"),
                symbolName: "record.circle",
                defaultShortcut: KeyShortcut(key: "m", modifiers: [.control, .option]),
                run: { relay.controller?.toggle() }),
            libraryCommand,
            PluginCommand(
                id: MeetingsUI.hideMessageCommandID,
                title: LocalizedStringResource(
                    "Hide Recording Message",
                    comment: "Menu item and command that closes the message of the meeting pill"),
                symbolName: "xmark.circle",
                run: { hud.dismissMessage() }),
        ]
    }

    public var noteSources: [any NoteSource] { [noteSource] }

    /// The name in `PluginContext.releasedFeatures` that opens the actions before their release.
    static let actionsFeature = "meetingactions"

    /// None while `ActionsReleaseGate` is off and the app has not opened them, so nothing reads or changes an action
    /// either.
    public var actionSources: [any ActionSource] { actions.isReleased ? [actionSource] : [] }

    /// The Notes window's Record button drives the same recording as the shortcut. Only while the plugin is
    /// active: asking the getter does no work.
    public var liveRecorder: (any LiveRecorder)? { controller == nil ? nil : liveRecorderAdapter }

    public var requiredPermissions: Set<Permission> { [.microphone, .systemAudioRecording] }
}
