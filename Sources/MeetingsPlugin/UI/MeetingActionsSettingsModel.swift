import Foundation
import LintelKit
import LintelSpeech
import LintelUI
import Observation

/// The settings card for the closures that are made before it.
@MainActor
final class ActionsCardRelay {
    weak var target: MeetingActionsSettingsModel?
}

/// The download of the actions model: the models' one `ModelManager`, which the Models pane removes it through.
struct ActionsModelDownload: Sendable {
    let manager: ModelManager
    var model = LLMModelCatalog.actionsModel
}

/// What the "Actions" card of Settings → Meetings shows in the running app and what its buttons do. It offers only what
/// works: the switch, who finds actions and the download of the model on this Mac. There is no own server, inbox
/// retention or calendar yet, so their rows are not drawn (`MeetingActionsSettingsState.Offers`).
///
/// Only the click on the download button downloads, and a Mac with too little memory has none. Where nobody finds the
/// actions that click also chooses This Mac, so that the model writes once it is here; a download that is cancelled or
/// fails takes that choice back, unless somebody chose since. With somebody who finds them it chooses nobody: only
/// "Use This Mac" does. The model on this Mac writes nothing without that stored choice (`ActionsWriterPolicy`). The
/// Actions tab of a meeting offers the same clicks through this object (`modelChoice`), the one owner of the download.
///
/// Nothing is stored before a click that names it (Claude: only "Use Claude" under the consent; opening it, its list,
/// Back and closing the window store nothing), and every stored choice is told to the actions service
/// (`ActionsService.writerChanged`). "Use Claude" first looks at Claude's program, the way the notes do
/// (`ProviderCheck`): when it cannot be used, nothing is stored and the card says why. Who would find actions is asked
/// of `ActionsWriterPolicy`, the one rule.
@MainActor
@Observable
final class MeetingActionsSettingsModel {
    private(set) var choiceStep = MeetingActionsSettingsState.ChoiceStep.options
    private(set) var isChanging = false
    /// "Use Claude" is looking at Claude's program.
    private(set) var isChecking = false
    /// Why the last "Use Claude" stored nothing.
    private(set) var problem: ActionAssistantProblem?
    /// Grows when a check no longer counts: Back, another choice, the card opened again.
    @ObservationIgnored private var checks = 0
    /// `nil` until the card has looked on the disk.
    private var modelDownloaded: Bool?
    /// An app that takes a task is among those the next meeting's actions go to; `false` until asked, so nothing is
    /// promised that may not be there.
    private var takesTasks = false
    /// Counts the writes: the settings store tells nobody.
    private var writes = 0
    /// The running download's progress; `nil` when none runs.
    private var progress: ModelProgress?
    private var remainingBytes: Int64?
    private var spaceShortage: ModelSpaceCheck?
    private var downloadFailure: String?
    @ObservationIgnored private let download: ActionsModelDownload?
    @ObservationIgnored private var downloadTask: Task<Void, Never>?
    /// Tells a progress report of the running download from a late one of an earlier download.
    @ObservationIgnored private var downloadGeneration = 0
    /// Set while the running download's click stored the choice: the count of choices right after it.
    @ObservationIgnored private var downloadChoice: Int?
    /// That choice went back before the download ended; the service is told when it does.
    @ObservationIgnored private var tookChoiceBack = false
    /// The download began, moved or ended: the tab of a meeting draws it too.
    @ObservationIgnored private let downloadChanged: @MainActor () -> Void

    @ObservationIgnored private let settings: MeetingsSettings
    /// The writer of the notes chosen now, `nil` for this Mac; read through the notes menu, so the card follows it.
    @ObservationIgnored private let notesProvider: @MainActor () -> NotesProviderSelection?
    /// The GGUF file of a downloaded model. Never downloads.
    @ObservationIgnored private let modelFile: @Sendable (LLMModel) async -> URL?
    @ObservationIgnored private let writerChanged: @MainActor () async -> Void
    /// Whether notes are written after a meeting, read so that the card follows the switch while it is on screen.
    @ObservationIgnored private let notesEnabled: @MainActor () -> Bool
    /// Reads what changes when the actions' settings are written by another screen (the information was shown, "Not
    /// now" on a meeting's tab): the card follows it.
    @ObservationIgnored private let followChanges: @MainActor () -> Void
    @ObservationIgnored private let notesConsent: ClaudeNotesConsent
    @ObservationIgnored private let isMacModelReleased: Bool
    @ObservationIgnored private let assistantProblem: @MainActor () async -> ActionAssistantProblem?
    @ObservationIgnored private let takeStep: @MainActor (ActionsAssistantProblemView.Step) -> Void
    /// `ActionConnectors.targets()` and `changes()`: the list the model is given.
    @ObservationIgnored private let targets: @Sendable () async -> [ActionTarget]
    @ObservationIgnored private let appChanges: @Sendable () -> AsyncStream<Void>

    init(
        settings: MeetingsSettings, notesProvider: @escaping @MainActor () -> NotesProviderSelection?,
        modelFile: @escaping @Sendable (LLMModel) async -> URL?,
        writerChanged: @escaping @MainActor () async -> Void,
        assistantProblem: @escaping @MainActor () async -> ActionAssistantProblem?,
        takeStep: @escaping @MainActor (ActionsAssistantProblemView.Step) -> Void,
        notesConsent: ClaudeNotesConsent = .current,
        targets: @escaping @Sendable () async -> [ActionTarget] = { [] },
        appChanges: @escaping @Sendable () -> AsyncStream<Void> = { AsyncStream { $0.finish() } },
        isMacModelReleased: Bool = ActionsWriterPolicy.isMacModelReleased,
        notesEnabled: (@MainActor () -> Bool)? = nil, followChanges: @escaping @MainActor () -> Void = {},
        download: ActionsModelDownload? = nil, downloadChanged: @escaping @MainActor () -> Void = {}
    ) {
        self.downloadChanged = downloadChanged
        self.notesEnabled = notesEnabled ?? { settings.notesEnabled }
        self.followChanges = followChanges
        self.isMacModelReleased = isMacModelReleased
        self.download = download
        self.targets = targets
        self.appChanges = appChanges
        self.assistantProblem = assistantProblem
        self.takeStep = takeStep
        self.notesConsent = notesConsent
        self.settings = settings
        self.notesProvider = notesProvider
        self.modelFile = modelFile
        self.writerChanged = writerChanged
    }

    /// The card appeared: the choices close and the model is looked for.
    func refresh() async {
        close()
        takesTasks = await targets().takesTasks
        await lookForModel()
    }

    /// Reads where the model is and whether the disk has room for it. Reads only.
    private func lookForModel() async {
        guard let download else {
            modelDownloaded = await modelFile(settings.actionsModel) != nil
            return
        }
        let package = download.model.package
        let location = await download.manager.location(of: package)
        let space = location.folder == nil ? await download.manager.spaceCheck(for: package) : nil
        spaceShortage = space.flatMap { $0.fits ? nil : $0 }
        remainingBytes =
            if case .partial(let bytes) = location, bytes < package.totalBytes {
                Int64(package.totalBytes - bytes)
            } else {
                nil
            }
        modelDownloaded = location.folder != nil
    }

    /// Stops a running download; what has arrived stays for the next one.
    func cancelDownload() {
        downloadTask?.cancel()
        // At once: also where Lintel quits before the transfer has ended.
        if takeBackDownloadChoice() { tookChoiceBack = true }
    }

    /// "Download" chooses This Mac where nobody finds the actions; with somebody who does, it only downloads. Says
    /// whether it chose.
    private func chooseForDownload() -> Bool {
        downloadChoice = nil
        tookChoiceBack = false
        let claudeByNotes = notesProvider() != nil && settings.notesChoiceCoversActions(notesConsent)
        guard settings.actionsWriterChoice == .none, !claudeByNotes else { return false }
        settings.setActionsWriterChoice(.thisMac)
        downloadChoice = settings.actionsChoices.number
        writes += 1
        return true
    }

    /// The download does not happen: the choice of its click goes back, unless somebody chose since.
    private func takeBackDownloadChoice() -> Bool {
        defer { downloadChoice = nil }
        guard downloadChoice == settings.actionsChoices.number else { return false }
        settings.takeBackActionsWriterChoice()
        writes += 1
        return true
    }

    private func startDownload() -> Task<Void, Never>? {
        guard let download, downloadTask == nil, modelDownloaded == false, settings.canRunActionsModel else {
            return nil
        }
        downloadFailure = nil
        let package = download.model.package
        let manager = download.manager
        progress = ModelProgress(
            bytesDone: remainingBytes.map { package.totalBytes - Int($0) } ?? 0, bytesTotal: package.totalBytes)
        downloadGeneration += 1
        let generation = downloadGeneration
        // Stored at the click, before anything is fetched.
        let chose = chooseForDownload()
        downloadChanged()
        let task = Task { [weak self] in
            var installed = false
            if chose { await self?.writerChanged() }
            do {
                _ = try await manager.install(package) { value in
                    Task { @MainActor in
                        // A report that arrives after the download ended must not bring the bar back.
                        guard let self, self.downloadGeneration == generation, let was = self.progress else { return }
                        self.progress = value
                        if Self.percent(value) != Self.percent(was) { self.downloadChanged() }
                    }
                }
                installed = true
            } catch {
                // A cancelled transfer ends in `URLError.cancelled`, not in `CancellationError`.
                if !Task.isCancelled { self?.downloadFailure = MeetingsModelMessages.message(for: error) }
            }
            await self?.downloadEnded(installed: installed)
        }
        downloadTask = task
        return task
    }

    private func downloadEnded(installed: Bool) async {
        // Looked at first, so the card does not offer the download between the bar and the answer.
        await lookForModel()
        progress = nil
        downloadTask = nil
        if installed {
            downloadChoice = nil
        } else if takeBackDownloadChoice() {
            tookChoiceBack = true
        }
        downloadChanged()
        guard installed || tookChoiceBack else { return }
        tookChoiceBack = false
        // The meetings that waited for the model are looked at now, or wait for another choice.
        writes += 1
        await writerChanged()
    }

    private static func percent(_ progress: ModelProgress) -> Int {
        progress.bytesTotal > 0 ? progress.bytesDone * 100 / progress.bytesTotal : 0
    }

    var isDownloading: Bool { progress != nil }

    /// The model on this Mac as a way the tab of a meeting offers; `nil` where it is no way: not released, a Mac
    /// without its memory, nothing that could download it, or not looked for yet.
    var modelChoice: ActionModelChoice? {
        guard let download, isMacModelReleased, settings.canRunActionsModel else { return nil }
        let total = Int64(download.model.package.totalBytes)
        let found: ActionModelChoice.State
        var reason: String?
        if let progress {
            found = .downloading(done: Int64(progress.bytesDone), total: total)
        } else if modelDownloaded == true {
            found = .downloaded
        } else if modelDownloaded == nil {
            return nil
        } else if let spaceShortage {
            found = .noSpace(bytes: total)
            reason = MeetingActionsSettingsState.spaceSentence(spaceShortage)
        } else {
            found = .download(bytes: total, remaining: remainingBytes)
            reason = downloadFailure
        }
        return ActionModelChoice(found, notesOnThisMac: notesProvider() == nil && notesEnabled(), problem: reason)
    }

    /// `modelChoice` after a look at the disk. Reads only.
    func lookForModelChoice() async -> ActionModelChoice? {
        if progress == nil { await lookForModel() }
        return modelChoice
    }

    /// Keeps the help under the switch true while the card is on screen: an app is connected or disconnected.
    func followApps() async {
        let changes = appChanges()
        takesTasks = await targets().takesTasks
        for await _ in changes { takesTasks = await targets().takesTasks }
    }

    var card: MeetingActionsSettings {
        MeetingActionsSettings(state: state, perform: { self.perform($0) })
    }

    var state: MeetingActionsSettingsState {
        _ = writes
        followChanges()
        var state = MeetingActionsSettingsState()
        state.offers = download == nil ? [] : .download
        state.takesTasks = takesTasks
        state.findsActions = settings.actionsEnabled
        state.saidNotNow = settings.actionsWriterAsked
        state.choiceStep = choiceStep
        state.isChanging = isChanging
        state.isChecking = isChecking
        state.problem = problem
        let model = settings.actionsModel
        let package = download?.model.package ?? model.package
        state.modelName = package.title
        state.modelBytes = Int64(package.totalBytes)
        state.memoryFloor = model.minimumMemoryBytes
        state.remainingBytes = remainingBytes
        state.spaceShortage = spaceShortage
        state.downloadFailure = downloadFailure
        let notes: ActionsWriterPolicy.NotesSource = notesProvider() == nil ? .local : .claude
        state.notesOnThisMac = notes == .local
        state.notesEnabled = notesEnabled()
        state.startsWithTheNotice = settings.awaitsActionsNotice(notesConsent)
        guard let downloaded = modelDownloaded else {
            state.knowsWriter = false
            return state
        }
        let canRun = settings.canRunActionsModel
        state.localModel =
            if !isMacModelReleased {
                .notReleased
            } else if let progress {
                .downloading(done: Int64(progress.bytesDone))
            } else {
                !canRun ? .tooWeak : downloaded ? .installed : .downloadable
            }
        // Who would find the actions of the next meeting with the switch on.
        let choice = settings.actionsWriterChoice
        let decision = ActionsWriterPolicy.decide(
            ActionsWriterPolicy.Input(
                notes: notes, localModel: model, modelDownloaded: downloaded, modelFitsMemory: canRun,
                macIsCapable: canRun, choice: choice, consent: true, serverURL: settings.actionsServerURL,
                writerAsked: settings.actionsWriterAsked,
                notesChoiceCoversActions: settings.notesChoiceCoversActions(notesConsent),
                isMacModelReleased: isMacModelReleased))
        state.writer =
            switch decision {
            case .claude: choice == .claude ? .claude : .claudeForNotes
            case .localModel: .thisMac
            case .server(let url): .server(Self.hostAndPort(url))
            case .offerDownload, .chooseWriter, .needsWriter, .noProcess: nil
            }
        return state
    }

    /// The returned task ends when the actions service has heard of the change; `nil` for a click that stores nothing.
    @discardableResult
    func perform(_ intent: MeetingActionsSettingsIntent) -> Task<Void, Never>? {
        switch intent {
        case .setFindsActions(let finds):
            settings.setActionsEnabled(finds)
            return stored()
        case .useThisMac:
            settings.setActionsWriterChoice(.thisMac)
            return stored()
        case .stopUsingClaude:
            settings.setActionsWriterChoice(.none)
            return stored()
        case .showClaudeConsent:
            forgetCheck()
            choiceStep = .claudeConsent
        case .useClaude:
            // The click under the consent is the consent; from anywhere else it is nothing.
            guard choiceStep == .claudeConsent, !isChecking else { break }
            return checkThenUseClaude()
        case .nextStep(let step):
            takeStep(step)
        case .notNow:
            settings.declineActions()
            return stored()
        case .change, .choose:
            isChanging = true
            choiceStep = .options
        case .back:
            forgetCheck()
            if choiceStep == .options { isChanging = false } else { choiceStep = .options }
        case .download:
            // Also where it only downloads: the click is newer than whatever still waits.
            settings.actionsClicks.add()
            return startDownload()
        case .cancelDownload:
            cancelDownload()
        case .checkSpace:
            return Task { await lookForModel() }
        // Not offered in the app.
        case .setInboxDays, .setUsesCalendar, .showServerAddress, .useServer:
            break
        }
        return nil
    }

    /// The task ends when the choice is stored and told, or the card says why it is not.
    private func checkThenUseClaude() -> Task<Void, Never> {
        forgetCheck()
        isChecking = true
        let check = checks
        // Taken at the click, before the look.
        let click = settings.actionsClicks.add()
        return Task {
            let found = await assistantProblem()
            // Back, another choice or the card opened again while it looked: nothing is chosen.
            guard check == checks else { return }
            isChecking = false
            if let found, settings.isLastActionsClick(click) {
                problem = found
            } else if found == nil, settings.setActionsWriterChoice(.claude, of: click) {
                await stored().value
            } else {
                // A newer click on any screen while it looked, a no too, is the last word.
                close()
            }
        }
    }

    private func forgetCheck() {
        checks += 1
        isChecking = false
        problem = nil
    }

    private func close() {
        forgetCheck()
        isChanging = false
        choiceStep = .options
    }

    private func stored() -> Task<Void, Never> {
        close()
        writes += 1
        return Task { await writerChanged() }
    }

    private static func hostAndPort(_ url: URL) -> String {
        let host = url.host() ?? ""
        return url.port.map { "\(host):\($0)" } ?? host
    }
}
