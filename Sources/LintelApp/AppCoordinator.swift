import AppKit
import LintelKit
import LintelUI
import SwiftUI
import os

/// Composition root: builds the environment, the plugin host and the window controllers, and owns
/// them for the lifetime of the app.
final class AppCoordinator {
    let environment: AppEnvironment
    let host: PluginHost
    let appSettings: AppSettings
    let hotkeys: HotkeyService
    /// The "Connected apps" card of Settings; `nil` without the shell's connectors.
    private let connectedApps: ConnectedAppsModel?
    let panelModel: PanelModel
    let launchAtLogin: any LaunchAtLoginClient
    private(set) var statusItem: StatusItemController?
    private(set) var panel: PanelController?
    /// The shell panes' views in the main window's Settings mode.
    private var shellPane: ((SettingsShellPane) -> AnyView)?
    /// Every shortcut an enabled symbolic hot key holds, read when command defaults are applied.
    private let systemOccupiedShortcuts: () -> Set<HotkeyShortcut>
    private(set) var onboarding: OnboardingController?
    private(set) var about: AboutWindowController?
    /// The main window (ADR 0008; enabled in every build since step 6.3a): built on the first show. Tests put their
    /// own, off screen, here.
    var mainWindow: MainWindowController?
    private var mainMenu: MainMenuController?
    /// The one banner of the main window's Settings mode (spec step 2.2); built with the Settings mode.
    private var settingsHost: SettingsHostModel?
    /// The one permission service (live states and asking), shared by Settings → Permissions and, later, the
    /// onboarding Access step.
    private(set) lazy var permissionGrant = PermissionGrantService(
        reader: environment.permissionsReader,
        // A QA run never raises the Accessibility prompt (it would target the tester's real settings).
        requester: Self.permissionRequester(postsKeystrokes: environment.postsKeystrokes)
    ) {
        NSWorkspace.shared.open($0)
    }
    /// Settings → Models (spec step 3.2).
    private var modelsPane: ModelsPaneModel?
    /// Settings → Trial connections, kept so what is typed survives a rebuild of the panes.
    private var trialConnections: TrialConnectionsModel?
    /// The main window's Record button (LIN-144), over the first active plugin's recording.
    private(set) lazy var sidebarRecorder = makeSidebarRecorder()
    /// Shows the welcome screen's pending steps. Set in `start()` outside QA mode; tests replace it.
    var presentPendingOnboarding: (@MainActor () -> Void)?
    private let search: SearchCoordinator
    private let settingsRelay: PluginSettingsRelay
    /// `PluginContext.resultsChanged` with the plugin's id, for the Settings banner.
    private let statusRelay = PluginStatusRelay()
    /// `PluginContext.noteSources`, `actionSources`, `noteSourcesChanged`, `openNote` and `liveRecorder` (the Notes
    /// workspace).
    private let noteSourcesRelay = NoteSourcesRelay()
    private let icons: IconCache
    /// Where app activations are posted (tests use their own centre).
    var activationCenter: NotificationCenter = .default
    /// Retries the recoveries a plugin answered with `.deferred` (for example while a permission is missing) each
    /// time Lintel becomes the active app, which is where a grant in System Settings becomes visible.
    private var recoveryObserver: AppActivationObserver?
    /// Reads the connected apps' status again on each activation, for the same reason.
    private var connectionObserver: AppActivationObserver?
    private let logger = Logger(subsystem: "com.lintelapp", category: "app")

    /// - Parameters:
    ///   - registrar: where global shortcuts go; QA mode passes one that registers nothing.
    ///   - occupiedShortcuts: the shortcuts the system holds (symbolic hotkeys 64 and 65).
    ///   - systemOccupiedShortcuts: every shortcut an enabled symbolic hot key holds, which a command's default
    ///     must not land on (the onboarding spec's ⌥ Space check); tests leave it empty.
    init(
        environment: AppEnvironment,
        pluginTypes: [any LintelPlugin.Type] = PluginRegistry.all,
        registrar: any HotkeyRegistrar,
        occupiedShortcuts: @escaping () -> Set<HotkeyShortcut>,
        systemOccupiedShortcuts: @escaping () -> Set<HotkeyShortcut> = { [] },
        launchAtLogin: any LaunchAtLoginClient
    ) {
        self.environment = environment
        self.systemOccupiedShortcuts = systemOccupiedShortcuts
        let relay = ResultsChangedRelay()
        let settingsRelay = PluginSettingsRelay()
        self.settingsRelay = settingsRelay
        let statusRelay = statusRelay
        let noteRelay = noteSourcesRelay
        let hotkeys = HotkeyService(
            registrar: registrar,
            settings: environment.settings,
            readOccupied: occupiedShortcuts,
            allowsRecording: environment.registersGlobalHotkeys
        )
        self.hotkeys = hotkeys
        // One for the app run, so a window of a sign-in under way survives a redraw of the pane.
        let connectedApps = ConnectedAppsModel.make(connectors: environment.connectors)
        self.connectedApps = connectedApps
        self.host = PluginHost(
            pluginTypes: pluginTypes,
            makeContext: { manifest in
                environment.makeContext(
                    for: manifest,
                    resultsChanged: {
                        Task { @MainActor in
                            relay.signal()
                            statusRelay.signal(manifest.id.rawValue)
                        }
                    },
                    makeShortcutRecorder: { commandID in
                        AnyView(CommandShortcutRecorder(hotkeys: hotkeys, commandID: commandID))
                    },
                    claimEscapeKey: { onEscape in hotkeys.claimEscape(onEscape) },
                    openSettings: { settingsRelay.open(manifest.id.rawValue) },
                    openModels: { packageID in settingsRelay.openModels(manifest.id.rawValue, packageID) },
                    setCommandShortcut: { commandID, shortcut in hotkeys.setCommandShortcut(commandID, shortcut) },
                    commandShortcut: { commandID in hotkeys.commandShortcut(commandID)?.portable },
                    availableCommands: { noteRelay.commands() },
                    noteSources: { noteRelay.sources() },
                    noteSourcesChanged: { noteRelay.changes() },
                    noteSourcesState: { noteRelay.sourcesState() },
                    openNote: { key in noteRelay.openNote(WorkspaceRoute(kind: "openNote", id: key.rawValue)) },
                    keptNoteCopies: { owner in await noteRelay.keptCopies(owner) },
                    deleteKeptNoteCopies: { owner, erased in await noteRelay.deleteKeptCopies(owner, erased) },
                    liveRecorder: { noteRelay.liveRecorder() },
                    actionSources: { noteRelay.actionSources() },
                    setMenuBarAttention: { attention in noteRelay.menuBarAttention(attention) },
                    openRoute: { route in noteRelay.openNote(route) },
                    voiceRecorder: { noteRelay.voiceRecorder() },
                    showLiveRecording: { noteRelay.showLiveRecording() },
                    activitySources: { noteRelay.activitySources() },
                    makeConnectedApps: { isActive in
                        connectedApps.map { AnyView(ConnectedAppsCard(model: $0, isActive: isActive)) }
                    },
                    keptNoteCopiesAreUnreadable: { owner in await noteRelay.keptCopiesAreUnreadable(owner) },
                    noteHistoryOffOwners: { noteRelay.historyOffOwners() }
                )
            },
            settings: environment.settings
        )
        let appSettings = AppSettings(store: environment.settings)
        self.appSettings = appSettings
        self.launchAtLogin = launchAtLogin
        let search = SearchCoordinator(
            host: host, usage: environment.usage, sectionOrder: { appSettings.sectionOrder })
        self.search = search
        let panelModel = PanelModel { query in await search.search(query) }
        self.panelModel = panelModel
        relay.handler = { [weak panelModel] in panelModel?.resultsChanged() }
        self.icons = IconCache(
            diskDirectory: environment.cachesRoot.appending(path: "icons", directoryHint: .isDirectory))
        settingsRelay.handler = { [weak self] id in self?.openSettings(pane: id) }
        settingsRelay.modelsHandler = { [weak self] id, packageID in self?.openModels(from: id, packageID: packageID) }
        statusRelay.handler = { [weak self] id in self?.settingsHost?.pluginResultsChanged(id) }
        let host = host
        let logger = logger
        // One reporter for both selections: a plugin that breaks the id rule is logged once per app run, however
        // often the shell looks.
        let once = OnceReported { logger.error("\($0, privacy: .public)") }
        noteRelay.sources = {
            Self.activeNoteSources(host, report: { once.report($0) })
        }
        noteRelay.sourcesState = { Self.noteSourcesState(host) }
        noteRelay.actionSources = {
            Self.activeActionSources(host, report: { once.report($0) })
        }
        noteRelay.activitySources = {
            Self.activeActivitySources(host, report: { once.report($0) })
        }
        noteRelay.historyOffOwners = { Self.noteHistoryOffOwners(host) }
        noteRelay.openNote = { [weak self] route in self?.openNote(route) ?? false }
        noteRelay.commands = { [weak self] in self?.paletteCommands() ?? [] }
        noteRelay.showLiveRecording = { [weak self] in self?.showLiveRecording() ?? false }
        noteRelay.liveRecorder = {
            Self.activeLiveRecorder(host, report: { once.report($0) })
        }
        noteRelay.voiceRecorder = {
            for entry in host.entries where entry.state.isActive {
                if let recorder = entry.plugin.voiceRecorder { return recorder }
            }
            return nil
        }
        noteRelay.keptCopies = { [weak self] owner in await self?.host.keptNoteCopies(ofOwner: owner) ?? 0 }
        noteRelay.deleteKeptCopies = { [weak self] owner, erased in
            await self?.host.deleteKeptNoteCopies(ofOwner: owner, ownerErased: erased) ?? true
        }
        noteRelay.keptCopiesAreUnreadable = { [weak self] owner in
            await self?.host.keptNoteCopiesAreUnreadable(ofOwner: owner) ?? false
        }
        observeNoteSources()
    }

    /// The commands of the Notes palette: every active plugin command that is not a key-event command, with its
    /// current shortcut, then Open Settings (⌘,). A `panelMode` command opens the launcher panel in that mode.
    func paletteCommands() -> [CommandInfo] {
        var commands = host.activeCommands.filter { $0.onKeyEvent == nil }.map { command in
            CommandInfo(
                title: command.title,
                shortcut: hotkeys.commandShortcut(command.id)?.keyShortcut,
                run: { [weak self] in self?.perform(command) })
        }
        commands.append(
            CommandInfo(
                title: LocalizedStringResource("Open Settings", comment: "Command palette: opens Settings"),
                shortcut: KeyShortcut(key: ",", modifiers: [.command]),
                run: { [weak self] in self?.openSettings() }))
        return commands
    }

    /// The active plugins' note sources. A source whose `pluginID` is not its plugin's id, and any later source
    /// of an id already taken, is dropped and reported once.
    static func activeNoteSources(_ host: PluginHost, report: (String) -> Void = { _ in }) -> [any NoteSource] {
        activeSources(host, named: "note source", of: { $0.noteSources }, id: { $0.pluginID }, report: report)
    }

    /// The active plugins' action sources, picked by the same rule.
    static func activeActionSources(_ host: PluginHost, report: (String) -> Void = { _ in }) -> [any ActionSource] {
        activeSources(host, named: "action source", of: { $0.actionSources }, id: { $0.pluginID }, report: report)
    }

    /// The active plugins' activity sources, picked by the same rule. A plugin that counts nothing offers none.
    static func activeActivitySources(
        _ host: PluginHost, report: (String) -> Void = { _ in }
    ) -> [any ActivitySource] {
        activeSources(
            host, named: "activity source", of: { $0.activitySource.map { [$0] } ?? [] }, id: { $0.pluginID },
            report: report)
    }

    private static func activeSources<Source>(
        _ host: PluginHost, named name: String, of sources: (any LintelPlugin) -> [Source],
        id: (Source) -> PluginID, report: (String) -> Void
    ) -> [Source] {
        var taken = Set<PluginID>()
        var result: [Source] = []
        for entry in host.entries where entry.state.isActive {
            for source in sources(entry.plugin) {
                guard id(source) == entry.manifest.id else {
                    report("\(name) dropped: id does not match its plugin \(entry.manifest.id.rawValue)")
                    continue
                }
                guard taken.insert(id(source)).inserted else {
                    report("\(name) dropped: duplicate id \(id(source).rawValue)")
                    continue
                }
                result.append(source)
            }
        }
        return result
    }

    /// `PluginContext.noteSourcesState`: over the enabled plugins that have note sources. Reading `noteSources` of a
    /// plugin that is not active is safe: the sources are built in the plugins' `init` and open nothing.
    static func noteSourcesState(_ host: PluginHost) -> NoteSourcesState {
        var state = NoteSourcesState.complete
        for entry in host.entries where host.isEnabled(entry.manifest.id) && !entry.plugin.noteSources.isEmpty {
            if entry.state.isFailed { return .failed }
            // Not active yet: activating, or the host has not started the plugins.
            if !entry.state.isActive { state = .starting }
        }
        return state
    }

    /// The active plugins that keep no history (`LintelPlugin.noteHistoryIsOff`).
    static func noteHistoryOffOwners(_ host: PluginHost) -> Set<PluginID> {
        Set(host.entries.filter { $0.state.isActive && $0.plugin.noteHistoryIsOff }.map(\.manifest.id))
    }

    /// The first active plugin's live recorder (the Notes window's Record button); plugin order decides. A
    /// recorder whose `pluginID` is not its plugin's id, and any recorder after the first, is dropped and
    /// reported once (`NoteSourcesRelay.liveRecorder` reports each message once).
    static func activeLiveRecorder(_ host: PluginHost, report: (String) -> Void = { _ in }) -> (any LiveRecorder)? {
        var found: (any LiveRecorder)?
        for entry in host.entries where entry.state.isActive {
            guard let recorder = entry.plugin.liveRecorder else { continue }
            guard recorder.pluginID == entry.manifest.id else {
                report("live recorder dropped: id does not match its plugin \(entry.manifest.id.rawValue)")
                continue
            }
            guard found == nil else {
                report("live recorder dropped: a recorder of \(entry.manifest.id.rawValue) is taken already")
                continue
            }
            found = recorder
        }
        return found
    }

    /// Tells Notes when its set of sources changed: a plugin was switched on or off, failed or recovered, or hands
    /// out other sources than before (dictation hands out none while its history is off). The sidebar's Record
    /// button may have come or gone with it.
    private func observeNoteSources() {
        withObservationTracking {
            _ = host.entries.map(\.state)
            _ = Self.activeNoteSources(host)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.noteSourcesRelay.signalChanged()
                self.sidebarRecorder.refresh()
                self.observeNoteSources()
            }
        }
    }

    /// The updater, once `LintelMain` made it. The menu bar shows its quiet reminder: a dot on the item and an
    /// "Update Available" menu item, never a window (spec `2026-11-19-updates-and-open-source-hygiene`, Step 4.4).
    private(set) var updates: UpdateController?

    /// What Settings → General → Updates shows; its controller is set by `attach`.
    let updatesModel = UpdatesSettingsModel.forMainBundle()

    func attach(_ updates: UpdateController) {
        self.updates = updates
        updatesModel.controller = updates
        // The updater (and with it Sparkle's permission question) waits for the welcome screen (spec D6).
        onboarding?.onClosed = { [weak updates] in updates?.welcomeFinished() }
        updates.onReminderChange = { [weak self] version in
            self?.statusItem?.setUpdateBadge(version != nil)
        }
        statusItem?.setUpdateBadge(updates.pendingVersion != nil)
    }

    /// The package Settings → Models scrolls to when a recording misses its model: the speech model the recording's
    /// plugin says it uses (`modelUsage`), the required one when there is a choice (a model loaded from a folder the
    /// user chose is not required, and its row still shows the folder's state).
    static func recordingModelPackage(_ host: PluginHost, of id: PluginID) -> String? {
        guard let entry = host.entries.first(where: { $0.manifest.id == id }) else { return nil }
        let speech = entry.plugin.modelUsage.filter { $0.kind == .speech && $0.isSelected }
        return (speech.first(where: \.isRequired) ?? speech.first)?.packageID
    }

    private func makeSidebarRecorder() -> SidebarRecorderModel {
        var navigation = SidebarRecorderModel.Navigation()
        navigation.openModels = { [weak self] id in
            guard let self else { return }
            openModels(from: id.rawValue, packageID: Self.recordingModelPackage(host, of: id))
        }
        navigation.openURL = { url in NSWorkspace.shared.open(url) }
        let relay = noteSourcesRelay
        return SidebarRecorderModel(recorder: { relay.liveRecorder() }, navigation: navigation)
    }

    /// Builds the panel and windows, activates the enabled plugins, registers shortcuts and, while steps
    /// are pending, shows the welcome screen.
    func start() async {
        let host = host
        statusItem = StatusItemController(
            actions: ShellMenuActions(
                openPanel: { [weak self] in self?.panelModel.show() },
                openSettings: { [weak self] in self?.openSettingsFromMenu() },
                mainShortcut: { [weak self] in
                    guard let hotkeys = self?.hotkeys, hotkeys.isMainShortcutActive else { return nil }
                    return hotkeys.mainShortcut
                },
                runCommand: { [weak self] command in self?.perform(command) },
                commandShortcut: { [weak self] id in self?.hotkeys.commandShortcut(id) },
                showAbout: { [weak self] in self?.showAbout() },
                pendingUpdate: { [weak self] in self?.updates?.pendingVersion },
                showUpdate: { [weak self] in self?.updates?.checkForUpdates() },
                canCheckForUpdates: { [weak self] in self?.updates?.canCheckForUpdates ?? false },
                checkForUpdates: { [weak self] in self?.updates?.checkForUpdates() }
            )
        ) { host.menuBarCommands }
        noteSourcesRelay.menuBarAttention = { [weak self] attention in
            self?.statusItem?.setActionsBadge(attention == .actionsWaiting)
        }

        buildPanel()
        buildWindows()

        DockPresence.apply(showInDock: appSettings.showInDock)
        appSettings.showInDockChanged = { [weak self] showInDock in
            DockPresence.apply(showInDock: showInDock)
            if !showInDock { self?.mainWindow?.bringToFrontIfVisible() }
            // Changing the activation policy can drop the main menu; put it back for the key window.
            self?.mainMenu?.refresh()
        }

        await host.start()
        #if DEBUG
        startQACommandRoute()
        #endif
        observeActivationForRecovery()
        hotkeys.start(onMainShortcut: { [weak self] in self?.panelModel.toggle() }, active: !host.activeSources.isEmpty)
        observeActivationForConnections()
        syncCommands()
        statusItem?.rebuildMenu()
        logger.info("Started with \(host.entries.count, privacy: .public) plugins")

        if environment.registersGlobalHotkeys {
            presentPendingOnboarding = { [weak self] in self?.onboarding?.showPendingSteps() }
            presentPendingOnboarding?()
        }
    }

    #if DEBUG
    private var qaRoute: QACommandRoute?

    /// QA only: the command route (`--qa-command-file`), which `AppEnvironment.qa` alone can set.
    private func startQACommandRoute() {
        guard let file = environment.qaCommandFile else { return }
        let host = host
        let route = QACommandRoute(
            file: file, replay: environment.qaReplaysCommands, commands: { host.activeCommands },
            qaPlugin: { id in
                host.entries.first { $0.manifest.id.rawValue == id && $0.state.isActive }?.plugin
                    as? any PluginQACommands
            })
        route.start()
        qaRoute = route
    }
    #endif

    /// Runs `PluginHost.retryDeferredRecoveries()` on every app activation.
    func observeActivationForRecovery() {
        recoveryObserver?.stop()
        let host = host
        recoveryObserver = AppActivationObserver(center: activationCenter) { host.retryDeferredRecoveries() }
    }

    /// Runs `ConnectorHub.refreshConnections()` on every app activation, and once now: the reading the later ones are
    /// compared with. Synchronous, so the launch never waits for a status; the first read's task is for tests.
    @discardableResult
    func observeActivationForConnections() -> Task<Void, Never>? {
        connectionObserver?.stop()
        guard let hub = environment.connectors as? ConnectorHub else { return nil }
        connectionObserver = AppActivationObserver(center: activationCenter) {
            Task { await hub.refreshConnections() }
        }
        return Task { await hub.refreshConnections() }
    }

    /// Sends the Dock, Command-comma, "Settings…", the Settings panes, `openModels` and `openNote` to the main
    /// window (ADR 0008, "Release gate"; enabled in every build since step 6.3a).
    private(set) lazy var router = makeRouter()

    /// Files opened with Lintel (double-clicked, or dropped on the Dock icon): the first one a plugin wants goes to
    /// it and the rest are ignored (logged by count), so the outcome never depends on timing. Must run after
    /// `start()`, so the plugins are active.
    func open(_ urls: [URL]) async {
        let ignored = await host.openFiles(urls)
        if ignored > 0 {
            logger.notice("Opened one file; \(ignored, privacy: .public) more were ignored")
        }
    }

    /// A click on the Dock icon (or opening the app again from Finder): the main window, unless a window is already
    /// open.
    func reopen() {
        router.reopen(visibleWindowRoles: visibleWindowRoles())
    }

    /// Command-comma in the launcher panel and the status item's "Settings…".
    func openSettingsFromMenu() {
        router.openSettings()
    }

    /// `PluginContext.openModels` of the plugin `pluginID`.
    func openModels(from pluginID: String, packageID: String?) {
        router.openModels(packageID: packageID)
        // A Models pane that exists scrolls to the row now (it may be on screen already); otherwise it takes the
        // pending row when it appears.
        if let modelsPane, let target = router.takePendingModelsPackageID() { modelsPane.scrollTarget = target }
    }

    /// An `openNote` route (kind `openNote`, `WorkspaceSection.handleRoute`): `true` only when a section of the
    /// main window handled it; the caller keeps its old behaviour otherwise.
    @discardableResult
    func openNote(_ route: WorkspaceRoute) -> Bool {
        router.open(route)
    }

    /// `PluginContext.showLiveRecording`: a main window that is not up comes up at the section that draws the
    /// running recording, over whatever it showed last (also the Start screen), and takes neither the keyboard nor
    /// the activation. An open window stays as it is, and so does a minimised or hidden one.
    func showLiveRecording() -> Bool {
        guard mainWindow?.mayShowUnasked ?? MainWindowController.appMayShowUnasked(),
            let section = Self.activeWorkspaceSections(host)
                .first(where: { $0.handleRoute(WorkspaceRoute.showLiveRecording) })
        else { return false }
        return (mainWindow ?? makeMainWindow()).showWithoutActivating(section.id)
    }

    /// The active plugins' workspace sections, by `order`.
    /// The workspace sections of the active plugins in their order; a plugin that is off contributes none, so the
    /// sidebar has no row for it (tested in `MainSidebarTests`).
    static func activeWorkspaceSections(_ host: PluginHost) -> [WorkspaceSection] {
        host.entries.filter(\.state.isActive).flatMap(\.plugin.workspaceSections).sorted { $0.order < $1.order }
    }

    private func visibleWindowRoles() -> [KeyWindowRole] {
        DockPresence.appWindowRoles(NSApp.windows.filter(\.isVisible), mainWindow: mainWindow?.window)
    }

    private func makeRouter() -> MainWindowRouter {
        let host = host
        var targets = MainWindowRouter.Targets()
        targets.sections = { Self.activeWorkspaceSections(host) }
        targets.showMainWindow = { [weak self] in self?.showMainWindow { $0.show() } }
        targets.showMainWindowSettings = { [weak self] pane in self?.showMainWindow { $0.showSettings(pane) } }
        targets.showMainWindowSection = { [weak self] id in self?.showMainWindow { $0.showWorkspace(id) } }
        let connectedApps = connectedApps
        targets.connectedAppPane = { connector in
            guard connectedApps?.shows(connector) == true else { return nil }
            // The card stands in the pane of the plugin that has actions to carry out.
            return Self.activeActionSources(host).first?.pluginID.rawValue
        }
        return MainWindowRouter(targets: targets)
    }

    /// Deactivates every plugin before the app exits. The inputs are closed before anything else: neither a window
    /// that is slow to flush nor a plugin that is slow to stop leaves a microphone recording.
    func stop() async {
        // Before the first suspension: nothing may be sent while the rest of the shutdown runs.
        host.prepareForQuit()
        await host.stopCapture()
        // The visible workspace section flushes what it holds before the plugins stop.
        await mainWindow?.prepareForTermination()
        await host.stop()
    }

    /// Hides the panel first, refreshes the default shortcut (Spotlight may have released ⌘Space), and
    /// shows a shell pane of the main window's Settings mode.
    func openSettings(_ pane: SettingsShellPane = .general) {
        router.openSettings(pane: pane.rawValue)
    }

    /// The plugin panes of the main window's Settings mode, disabled and failed plugins included, drawn dimmed
    /// (spec steps 1.2 and 1.3).
    func mainWindowPluginPanes() -> [SettingsPluginPane] {
        host.settingsPanes() + trialConnectionsPanes()
    }

    /// Settings → Trial connections, when the build offers apps on trial; a release has none, so no pane.
    private func trialConnectionsPanes() -> [SettingsPluginPane] {
        if trialConnections == nil, let hub = environment.connectors as? ConnectorHub,
            !hub.registry.trialApps.isEmpty, let connectorEnvironment = hub.registry.environment
        {
            trialConnections = TrialConnectionsModel(
                apps: hub.registry.trialApps, environment: connectorEnvironment,
                connectionsChanged: {
                    await hub.refreshConnections()
                    // Another picked team is no change of a connection, and the cards show it.
                    hub.announceChange()
                })
        }
        guard let trialConnections else { return [] }
        return [
            SettingsPluginPane(
                id: TrialConnectionsPane.paneID, title: TrialConnectionsPane.title, symbolName: "testtube.2",
                view: AnyView(TrialConnectionsHost(model: trialConnections)), order: .max)
        ]
    }

    /// Hides the panel first and shows the About window with the third-party notices.
    func showAbout() {
        panelModel.hide()
        about?.show()
    }

    /// Shows a plugin's own pane, or a shell pane by its id, in the main window's Settings mode.
    func openSettings(pane id: String) {
        router.openSettings(pane: id)
    }

    /// A plugin command from its shortcut or the menu: open its panel mode, or run it.
    func perform(_ command: PluginCommand) {
        if let mode = command.panelMode {
            let target = PanelModel.Mode.plugin(mode)
            if panelModel.isVisible, panelModel.mode == target {
                panelModel.hide()
            } else {
                panelModel.show(mode: target)
            }
            return
        }
        let run = command.run
        Task { await run() }
    }

    /// A phase of a command's shortcut, delivered synchronously from the key event stream. Before the
    /// key-down the launcher panel is hidden, so the plugin's Command-V does not land in its search field.
    func deliver(_ command: PluginCommand, phase: KeyPhase) {
        if phase == .down {
            panelModel.hide()
        }
        command.onKeyEvent?(phase)
    }

    private func syncCommands() {
        // The launcher shortcut follows the plugins that search (Apps, Files, Windows): registered while one is active.
        hotkeys.setMainShortcutActive(!host.activeSources.isEmpty)
        hotkeys.syncCommands(
            host.activeCommands,
            occupied: systemOccupiedShortcuts(),
            perform: { [weak self] command in self?.perform(command) },
            deliver: { [weak self] command, phase in self?.deliver(command, phase: phase) })
    }

    private func buildPanel() {
        panelModel.textSize = appSettings.textSize
        // Plugin windows (the meeting window) read the app's text size through LintelUI.
        let appSettings = appSettings
        AppTextSize.current = { appSettings.textSize }
        panelModel.previousApplication = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
        panelModel.openSettings = { [weak self] in self?.openSettings(.features) }
        panelModel.openPluginSettings = { [weak self] id in self?.openSettings(pane: id.rawValue) }
        let host = host
        panelModel.panelMode = { id in host.activePanelModes.first { $0.id == id } }
        let search = search
        panelModel.modeSearch = { mode, text, filter in await search.search(mode: mode, raw: text, filter: filter) }
        let controller = PanelController(model: panelModel, icons: icons, level: appSettings.panelLevel)
        controller.takesKeyFocus = environment.registersGlobalHotkeys
        controller.onOpenSettings = { [weak self] in self?.openSettingsFromMenu() }
        panel = controller
        observeTextSize()
    }

    private func buildWindows() {
        let hotkeys = hotkeys
        let settings = appSettings
        let launchAtLogin = launchAtLogin
        let host = host
        let shell: (SettingsShellPane) -> AnyView = { [environment, weak self] pane in
            switch pane {
            case .general:
                return AnyView(
                    GeneralPane(
                        hotkeys: hotkeys, settings: settings, launchAtLogin: launchAtLogin,
                        updates: self?.updatesModel))
            case .features:
                return AnyView(FeaturesPane(host: host, settings: settings) { self?.pluginsChanged() })
            case .permissions:
                let model = PermissionsModel(
                    host: host, reader: environment.permissionsReader, service: self?.permissionGrant
                ) { url in
                    NSWorkspace.shared.open(url)
                }
                return AnyView(PermissionsPane(model: model))
            case .advanced:
                return AnyView(
                    AdvancedPane(
                        controls: AdvancedControls(
                            usage: environment.usage,
                            showWelcome: { self?.onboarding?.showAllSteps() },
                            showAbout: { self?.showAbout() }
                        ) { self?.panelModel.resultsChanged() }))
            }
        }
        shellPane = shell

        let onboarding = OnboardingController(hotkeys: hotkeys, settings: settings) {
            host.entries.filter(\.state.isActive).flatMap(\.plugin.onboardingSteps)
        }
        onboarding.activatesApp = environment.registersGlobalHotkeys
        onboarding.launcherIsActive = { !host.activeSources.isEmpty }
        onboarding.openMainWindow = { [weak self] in self?.router.openMainWindow() }
        self.onboarding = onboarding

        let about = AboutWindowController()
        about.activatesApp = environment.registersGlobalHotkeys
        self.about = about
    }

    /// A plugin was turned on or off or erased: shortcuts and the menu follow, and a plugin that was just
    /// enabled shows its pending onboarding steps now instead of at the next launch.
    func pluginsChanged() {
        syncCommands()
        statusItem?.rebuildMenu()
        presentPendingOnboarding?()
    }

    private func observeTextSize() {
        withObservationTracking {
            _ = appSettings.textSize
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.panelModel.textSize = self.appSettings.textSize
                self.observeTextSize()
            }
        }
    }

    /// Builds the main window on first use and shows it through `present`.
    private func showMainWindow(_ present: (MainWindowController) -> Void) {
        panelModel.hide()
        hotkeys.refreshDefault()
        present(mainWindow ?? makeMainWindow())
    }

    /// Settings mode: the sidebar, the one banner and the selected pane (`SettingsHost`).
    private func settingsModeContent(_ state: MainWindowState) -> AnyView {
        guard let shellPane else { return AnyView(EmptyView()) }
        let hasSection = state.section != nil
        let model: SettingsHostModel
        if let settingsHost {
            // A mode or selection change builds the panes again.
            settingsHost.reloadPanes()
            model = settingsHost
        } else {
            model = makeSettingsHost()
        }
        return AnyView(
            SettingsHost(
                model: model, shellPane: shellPane,
                modelsPane: { [weak self] in self?.modelsPaneView() ?? AnyView(EmptyView()) },
                scrollTarget: router.settingsScrollTarget, selection: state.settingsPane,
                onSelect: { [weak self] id in self?.mainWindow?.selectSettingsPane(id) },
                onBack: hasSection ? { [weak self] in self?.mainWindow?.showWorkspace() } : nil))
    }

    /// The requester of the shared permission service: the real one, or in QA mode (no keystrokes) one that never
    /// raises the Accessibility prompt.
    static func permissionRequester(postsKeystrokes: Bool) -> any PermissionRequester {
        postsKeystrokes ? SystemPermissionRequester() : QAPermissionRequester()
    }

    private func makeSettingsHost() -> SettingsHostModel {
        var navigation = SettingsHostModel.Navigation()
        navigation.openModels = { [weak self] id, packageID in self?.openModels(from: id, packageID: packageID) }
        navigation.openURL = { url in NSWorkspace.shared.open(url) }
        navigation.pluginsChanged = { [weak self] in self?.pluginsChanged() }
        let models = modelsPaneModel()
        let model = SettingsHostModel(
            host: host, reader: environment.permissionsReader, navigation: navigation,
            panes: { [weak self] in self?.mainWindowPluginPanes() ?? [] },
            shellBanners: shellPaneBanners(models: models))
        settingsHost = model
        // Live checks only while the main window is visible; a change the service sees redraws the banner and dots.
        model.liveGate = { [weak self] in self?.mainWindow?.isVisible ?? false }
        permissionGrant.pollGate = { [weak self] in self?.mainWindow?.isVisible ?? false }
        model.follow(permissionGrant)
        return model
    }

    /// The banners of the shell's own panes (spec step 4.1); Advanced has none.
    private func shellPaneBanners(models: ModelsPaneModel) -> [String: () -> StatusDerivation.Banner?] {
        let host = host
        let hotkeys = hotkeys
        let reader = environment.permissionsReader
        return [
            SettingsShellPane.general.rawValue: {
                ShellPaneBanners.general(
                    shortcut: hotkeys.mainShortcut?.displayString, launcherIsActive: hotkeys.isMainShortcutActive)
            },
            SettingsShellPane.features.rawValue: { ShellPaneBanners.features(host: host, reader: reader) },
            SettingsShellPane.permissions.rawValue: {
                ShellPaneBanners.permissions(host: host, reader: reader)
            },
            MainWindowRouter.modelsPaneID: { models.banner },
        ]
    }

    /// Settings → Models over the real inventory (`ModelManagers.shared`), built once.
    private func modelsPaneModel() -> ModelsPaneModel {
        if let modelsPane { return modelsPane }
        let host = host
        let model = ModelsPaneModel(
            inventory: SharedModelInventory(modelsDirectory: environment.modelsDirectory),
            usages: { Self.modelUsages(host) },
            pickFolder: { Self.chooseModelFolder() }, modelsDirectory: environment.modelsDirectory,
            revealInFinder: { url in
                try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                NSWorkspace.shared.activateFileViewerSelecting([url])
            })
        modelsPane = model
        return model
    }

    private func modelsPaneView() -> AnyView {
        AnyView(ModelsPane(model: modelsPaneModel()) { [weak self] in self?.router.takePendingModelsPackageID() })
    }

    /// Every plugin's `modelUsage`, on or off: a disabled plugin's usage shows "(off)" and still guards removal.
    static func modelUsages(_ host: PluginHost) -> [ModelsPaneModel.PluginUsages] {
        host.entries.map { entry in
            ModelsPaneModel.PluginUsages(
                pluginID: entry.manifest.id.rawValue, pluginName: String(localized: entry.manifest.displayName),
                isEnabled: host.isEnabled(entry.manifest.id), usages: entry.plugin.modelUsage)
        }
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

    private func makeMainWindow() -> MainWindowController {
        let host = host
        sidebarRecorder.refresh()
        let window = MainWindowController(
            settings: environment.settings,
            sections: { Self.activeWorkspaceSections(host) },
            settingsPanes: { [weak self] in
                SettingsShellPane.allCases.map(\.rawValue) + [MainWindowRouter.modelsPaneID]
                    + (self?.mainWindowPluginPanes().map(\.id) ?? [])
            },
            // QA mode never writes the frame into the tester's defaults.
            frameAutosaveName: environment.registersGlobalHotkeys ? MainWindowController.autosaveName : nil,
            makeContent: { [weak self] state, sections in
                if state.mode == .settings {
                    return self?.settingsModeContent(state) ?? AnyView(EmptyView())
                }
                guard let section = sections.first(where: { $0.id == state.section })
                else { return AnyView(EmptyView()) }
                return AnyView(
                    MainWorkspaceView(
                        sections: sections, section: section,
                        select: { [weak self] id in _ = self?.mainWindow?.showWorkspace(id) },
                        openSettings: { [weak self] in _ = self?.mainWindow?.showSettings() },
                        recorder: self?.sidebarRecorder))
            }
        )
        window.activatesApp = environment.registersGlobalHotkeys
        window.onWorkspaceLeft = { [weak self] in self?.sidebarRecorder.dismissFailure() }
        let appSettings = appSettings
        window.textSize = { appSettings.textSize }
        mainWindow = window
        // QA mode (no global hotkeys) never installs a menu into the tester's session either.
        if environment.registersGlobalHotkeys {
            let menu = MainMenuController(
                mainWindow: { [weak window] in window?.window },
                mode: { [weak window] in window?.state?.mode },
                section: { [weak window] in window?.activeSection },
                openSettings: { [weak self] in self?.openSettingsFromMenu() })
            window.onChange = { [weak menu] in menu?.refresh() }
            menu.start()
            mainMenu = menu
        }
        return window
    }

    #if DEBUG
    /// QA (`--qa-window plain`): opens the main window as a Dock click or the welcome screen's last page does.
    func reopenForQA() {
        router.openMainWindow()
    }

    /// QA (`--qa-window`): opens the main window in a mode.
    func showMainWindowForQA(_ mode: MainWindowState.Mode, settingsPane: String? = nil) {
        showMainWindow { window in
            switch mode {
            case .workspace: window.showWorkspace()
            case .settings: window.showSettings(settingsPane)
            }
        }
    }

    /// QA (`--qa-snapshot`): the main window's content as a PNG, rendered by the app itself.
    func writeMainWindowSnapshotForQA(to path: String) {
        // A `--qa-hud` run draws a HUD in its own QA panel: that is what the snapshot shows.
        let hudWindow = NSApp.windows.first { $0.identifier?.rawValue == QAHUDRequest.identifier }
        guard let view = hudWindow?.contentView ?? mainWindow?.window?.contentView,
            let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        else {
            logger.error("No main window to snapshot")
            return
        }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else { return }
        do {
            try data.write(to: URL(filePath: path))
        } catch {
            logger.error("Cannot write the snapshot: \(String(describing: error), privacy: .public)")
        }
    }

    /// QA: shows the whole welcome screen regardless of what was completed.
    func showOnboardingForQA() {
        onboarding?.showAllSteps()
    }

    /// QA: shows the whole welcome screen on one page: `intro`, `shortcut`, a plugin step id, or `done`.
    func showOnboardingStepForQA(_ id: String) {
        let steps = host.entries.filter(\.state.isActive).flatMap(\.plugin.onboardingSteps)
        guard
            OnboardingController.isKnownPage(id, pluginStepIDs: steps.map(\.id))
        else {
            logger.error("No active onboarding step \(id, privacy: .public)")
            return
        }
        onboarding?.showAllSteps(startingAt: id)
    }
    #endif
}

/// Forwards plugins' "results changed" signals to the panel, coalescing a burst into one new search.
final class ResultsChangedRelay {
    static let delay: Duration = .milliseconds(100)

    var handler: () -> Void = {}
    private var pending: Task<Void, Never>?

    func signal() {
        guard pending == nil else { return }
        pending = Task { [weak self] in
            try? await Task.sleep(for: Self.delay)
            self?.pending = nil
            self?.handler()
        }
    }
}

/// Forwards a plugin's `resultsChanged` with its id to the Settings banner, which reads its status (and every
/// plugin's for the sidebar dots) again. Like `ResultsChangedRelay`, the signals of one plugin within `delay` are
/// merged into one, so a burst (a copy, an indexing step) reads the statuses once.
final class PluginStatusRelay {
    static let delay: Duration = .milliseconds(100)

    var handler: @MainActor (String) -> Void = { _ in }
    /// Waits out the merge window; tests pass a gate they open themselves.
    private let wait: @MainActor () async -> Void
    private var pending: [String: Task<Void, Never>] = [:]

    init(wait: @escaping @MainActor () async -> Void = { try? await Task.sleep(for: PluginStatusRelay.delay) }) {
        self.wait = wait
    }

    @MainActor func signal(_ pluginID: String) {
        guard pending[pluginID] == nil else { return }
        let wait = wait
        pending[pluginID] = Task { [weak self] in
            await wait()
            guard let self else { return }
            self.pending[pluginID] = nil
            self.handler(pluginID)
        }
    }
}

/// Lets a plugin ask for its own Settings pane before the coordinator exists.
final class PluginSettingsRelay {
    var handler: @MainActor (String) -> Void = { _ in }
    /// `PluginContext.openModels`: the plugin id and the package id.
    var modelsHandler: @MainActor (String, String?) -> Void = { _, _ in }

    @MainActor func open(_ pluginID: String) {
        handler(pluginID)
    }

    @MainActor func openModels(_ pluginID: String, _ packageID: String?) {
        modelsHandler(pluginID, packageID)
    }
}

/// Lets each distinct message through once. The shell shares one between the note sources' and the live recorder's
/// selection, so a plugin that breaks the id rule is logged once per app run, however often the shell looks.
final class OnceReported {
    private var seen = Set<String>()
    private let sink: (String) -> Void

    init(_ sink: @escaping (String) -> Void) {
        self.sink = sink
    }

    func report(_ message: String) {
        guard seen.insert(message).inserted else { return }
        sink(message)
    }
}
