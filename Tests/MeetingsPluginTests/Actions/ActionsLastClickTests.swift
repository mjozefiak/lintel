import Foundation
import LintelKit
import LintelSpeech
import LintelTestSupport
import Testing

@testable import LintelProviders
@testable import MeetingsPlugin

/// Claude Code that is installed and signed in. While held, it answers only after `release`.
private final class HeldClaude: ProviderProcessRunning, Sendable {
    let isHeld = Shared(false)
    let asked = LintelTestSupport.Latch()
    let release = LintelTestSupport.Latch()

    func runContent(_ spec: ProviderProcessSpec) async throws -> ProviderProcessOutput {
        ProviderProcessOutput(stdout: Data(), stderr: Data(), exitCode: 1, ending: .exited)
    }

    func runProbe(_ spec: ProviderProcessSpec) async throws -> ProviderProcessOutput {
        if isHeld.get() {
            asked.open()
            _ = await release.wait()
        }
        let text = spec.arguments.contains("--version") ? "2.1.358 (Claude Code)" : #"{"loggedIn": true}"#
        return ProviderProcessOutput(stdout: Data(text.utf8), stderr: Data(), exitCode: 0, ending: .exited)
    }
}

/// The service's look for a model file: the next one after `arm` waits for `release`.
private final class HeldLook: Sendable {
    private let armed = Shared(false)
    let entered = LintelTestSupport.Latch()
    let release = LintelTestSupport.Latch()

    func arm() { armed.update { $0 = true } }

    func pass() async {
        var isMine = false
        armed.update {
            isMine = $0
            $0 = false
        }
        guard isMine else { return }
        entered.open()
        _ = await release.wait()
    }
}

/// Who finds actions is the user's last click, on every screen. The running plugin with its own wiring of the Settings
/// card, a meeting's tab and the notes provider; the look at Claude's program and at the model file can be held.
@MainActor
@Suite("The last click says who finds actions", .timeLimit(.minutes(5)))
struct ActionsLastClickTests {
    nonisolated enum Way: CaseIterable {
        case settingsClaude, tabClaude, questionClaude, tabDownload, tabUse
        case settingsUse, settingsDownload, settingsNotNow, tabNotNow, erase, notesClaude

        /// The ways that wait before they store.
        static let waiting: [Way] = [.settingsClaude, .tabClaude, .questionClaude, .tabDownload, .tabUse]

        /// What `actionsWriter` holds after this way alone.
        var stores: String? {
            switch self {
            case .settingsClaude, .tabClaude, .questionClaude: "claude"
            case .tabDownload, .tabUse, .settingsUse, .settingsDownload: "thisMac"
            case .settingsNotNow, .tabNotNow, .erase, .notesClaude: nil
            }
        }

        var looksForTheModel: Bool { self == .tabDownload || self == .tabUse }
        var needsNoModel: Bool { self == .tabDownload || self == .settingsDownload }

        /// Whether one Mac and one meeting can offer both.
        func meets(_ other: Way) -> Bool {
            let pair: Set = [self, other]
            // The model is here or it is not.
            if pair.contains(.tabUse), needsNoModel || other.needsNoModel { return false }
            // The question stands only where the notes are Claude's and the choice for them says nothing of actions:
            // there the tab has no other choice, and Claude is chosen for the notes already.
            if pair.contains(.questionClaude) {
                return pair.isDisjoint(with: [.tabClaude, .tabDownload, .tabUse, .notesClaude])
            }
            return true
        }
    }

    nonisolated struct Pair: CustomTestStringConvertible {
        let older: Way
        let newer: Way
        var testDescription: String { "\(older), then \(newer)" }
    }

    /// Every older way that waits, with every newer one that would store something else.
    nonisolated static let pairs: [Pair] = Way.waiting.flatMap { older in
        Way.allCases.filter { older.meets($0) && older.stores != $0.stores }.map { Pair(older: older, newer: $0) }
    }

    nonisolated static let bytes = Data(repeating: 7, count: 4_000)
    nonisolated static var tiny: LLMModel {
        LLMModel(package: PausingDownloader.package(for: bytes), residentBytes: 1, minimumMemoryBytes: 48 << 30)
    }

    @MainActor
    private struct Screens {
        let harness: MeetingsHarness
        let plugin: MeetingsPlugin
        let card: MeetingActionsSettingsModel
        let claude = HeldClaude()
        let look = HeldLook()
        let downloader = PausingDownloader(bytes: ActionsLastClickTests.bytes)
        let manager: ModelManager
        let directory: TemporaryDirectory
        let writers = Shared<[ActionsWriter]>([])
        let note: NoteKey

        init(
            _ settings: [String: SettingValue] = [:], question: Bool = false, downloaded: Bool = false
        ) async throws {
            var initial = settings.merging(["plugins.meetings.notesEnabled": .bool(true)]) { old, _ in old }
            if question { initial.merge(ProviderFixtures.chosen) { old, _ in old } }
            let harness = try MeetingsHarness(settings: initial)
            self.harness = harness
            let directory = try TemporaryDirectory()
            self.directory = directory
            manager = ModelManager(
                directory: directory.url.appending(path: "llm", directoryHint: .isDirectory), downloader: downloader,
                availableSpace: { _ in Int.max })
            if downloaded {
                downloader.release.open()
                _ = try await manager.install(PausingDownloader.package(for: ActionsLastClickTests.bytes)) { _ in }
            }
            var system = MeetingsSystem.quiet
            let caches = directory.url
            let program = claude
            system.makeProviderRunner = { _, _ in
                ProviderRunner(
                    system: ProviderSystem(locator: QuietProviderLocator(), process: program),
                    descriptors: [ProviderDescriptor.claudeCode.with(isolationVerified: true)], cachesDirectory: caches,
                    gate: ProviderGate(), temporaryDirectory: caches)
            }
            let held = look
            let seen = writers
            let clock = LintelTestSupport.TestClock()
            let plugin = MeetingsPlugin(
                context: harness.context, authorizer: FakeAuthorizer(.granted), system: system,
                adjustActionsDependencies: {
                    $0.isReleased = true
                    if question { $0.notesConsent = .notesOnly }
                    $0.sleep = clock.sleeper
                    $0.modelFile = { _ in
                        await held.pass()
                        return nil
                    }
                    $0.detector = FakeDetector { material, authorization throws(ActionsDetectionFailure) in
                        seen.update { $0.append(authorization.writer) }
                        return ActionsFixtureSet.detection(for: material)
                    }
                }, physicalMemory: 64 << 30,
                actionsDownload: ActionsModelDownload(manager: manager, model: ActionsLastClickTests.tiny))
            self.plugin = plugin
            try await plugin.activate()
            let store = try #require(plugin.library.store)
            // Dated from now for the retention, and before every click of the test.
            let id = try await ActionsRig.seed(
                store, notes: .ok, provider: question ? "claude-code" : nil,
                startedAt: Date().addingTimeInterval(-60))
            plugin.actions.notesStored(
                id, origin: question ? .provider(ActionsFixtureSet.selection) : .builtIn)
            #expect(await pollUntil("the actions rest") { !plugin.actions.isBusy })
            note = NoteKey(
                pluginID: MeetingLibraryPresentation.pluginID, id: try #require(try store.meetingUUID(id: id)))
            card = try #require(plugin.actionsSettings)
            await card.refresh()
        }

        var writer: SettingValue? { harness.settings.value(forKey: ActionsCardRig.writerKey) }
        var asked: Bool { harness.settings.value(forKey: ActionsCardRig.askedKey) == .bool(true) }

        /// A click on the way. One that waits returns once it is held; its task ends after `release`.
        @discardableResult
        func click(_ way: Way, held: Bool = false) async -> Task<Void, Never>? {
            let source = plugin.actionSource
            let note = note
            if held {
                if way.looksForTheModel { look.arm() } else { claude.isHeld.update { $0 = true } }
            }
            var task: Task<Void, Never>?
            switch way {
            case .settingsClaude:
                card.perform(.showClaudeConsent)
                task = card.perform(.useClaude)
            case .tabClaude: task = Task { try? await source.chooseAssistant(.anthropic, for: note) }
            case .questionClaude: task = Task { try? await source.allowActions(for: note, with: .anthropic) }
            case .tabDownload: task = Task { await source.downloadModel(for: note) }
            case .tabUse: task = Task { await source.useModel(for: note) }
            case .settingsUse: await card.perform(.useThisMac)?.value
            case .settingsDownload: card.perform(.download)
            case .settingsNotNow: await card.perform(.notNow)?.value
            case .tabNotNow: await source.declineAssistantChoice(for: note)
            case .erase:
                plugin.settings.clearActionsWriter()
                await plugin.actions.writerChanged()
            case .notesClaude: plugin.ui.model.provider.choose(.claudeCode)
            }
            if held {
                if way.looksForTheModel {
                    #expect(await look.entered.wait())
                } else {
                    #expect(await claude.asked.wait())
                }
            } else {
                await task?.value
            }
            return task
        }

        func release(_ way: Way, _ task: Task<Void, Never>?) async {
            if way.looksForTheModel { look.release.open() } else { claude.release.open() }
            await task?.value
        }

        func end() async {
            claude.release.open()
            look.release.open()
            card.perform(.cancelDownload)
            downloader.release.open()
            await plugin.deactivate()
        }
    }

    @Test(arguments: pairs)
    func theNewerClickWinsAndTheOlderStoresNothing(pair: Pair) async throws {
        let screens = try await Screens(
            question: pair.older == .questionClaude || pair.newer == .questionClaude,
            downloaded: pair.older == .tabUse || pair.newer == .tabUse)
        let older = await screens.click(pair.older, held: true)
        let waits = Way.waiting.contains(pair.newer)
        let newer = await screens.click(pair.newer, held: waits)
        let before = screens.writer
        await screens.release(pair.older, older)
        #expect(screens.writer == before, "the older click stored")
        if waits { await screens.release(pair.newer, newer) }
        #expect(screens.writer == pair.newer.stores.map { .string($0) })
        if pair.newer == .settingsNotNow || pair.newer == .tabNotNow { #expect(screens.asked) }
        #expect(await pollUntil("the actions rest") { !screens.plugin.actions.isBusy })
        // Only a last click for Claude sends the waiting meeting to anybody.
        if pair.newer.stores != "claude" {
            #expect(screens.writers.get().isEmpty, "sent to \(screens.writers.get())")
        }
        await screens.end()
    }

    /// The other order: after "Not now" the next click counts again.
    @Test(arguments: [Way.settingsClaude, .settingsUse, .settingsDownload])
    func aClickAfterNotNowStores(way: Way) async throws {
        let screens = try await Screens()
        await screens.click(.settingsNotNow)
        #expect(screens.writer == nil)
        await screens.click(way)
        #expect(screens.writer == way.stores.map { .string($0) })
        await screens.end()
    }

    /// This Mac is chosen and its model is gone: "Download" stores nothing new and is still the last click.
    @Test func downloadOfTheChosenMacIsNewerThanALookAtClaude() async throws {
        let screens = try await Screens([ActionsCardRig.writerKey: .string("thisMac")])
        let claude = await screens.click(.settingsClaude, held: true)
        await screens.click(.settingsDownload)
        await screens.release(.settingsClaude, claude)
        #expect(screens.writer == .string("thisMac"))
        await screens.end()
    }

    /// Cancel takes the choice of its "Download" back; the look at Claude's program from before that click stays old.
    @Test func cancelDoesNotReviveAnOlderClick() async throws {
        let screens = try await Screens()
        let claude = await screens.click(.settingsClaude, held: true)
        await screens.click(.settingsDownload)
        screens.card.perform(.cancelDownload)
        await screens.release(.settingsClaude, claude)
        #expect(screens.writer == nil)
        await screens.end()
    }

    /// The other order: taking a download's choice back is no click, so the newer one for Claude still counts.
    @Test func cancelAfterANewerClickForClaudeLeavesIt() async throws {
        let screens = try await Screens()
        await screens.click(.settingsDownload)
        let claude = await screens.click(.settingsClaude, held: true)
        screens.card.perform(.cancelDownload)
        #expect(screens.writer == nil)
        await screens.release(.settingsClaude, claude)
        #expect(screens.writer == .string("claude"))
        await screens.end()
    }

    /// Claude chosen for the notes while another writer of the actions is chosen: its words name the notes only, so it
    /// is no click about who finds actions.
    @Test func aChoiceForTheNotesAloneLeavesAWaitingClickItsTurn() async throws {
        let screens = try await Screens([ActionsCardRig.writerKey: .string("thisMac")])
        let claude = await screens.click(.settingsClaude, held: true)
        await screens.click(.notesClaude)
        await screens.release(.settingsClaude, claude)
        #expect(screens.writer == .string("claude"))
        await screens.end()
    }

    /// The model was removed and is downloaded again from Settings → Models: that stores no choice, and the choice of
    /// this Mac made before is still the one that runs.
    @Test func aDownloadInModelsRunsOnTheEarlierChoiceOfThisMac() async throws {
        let here = Shared(false)
        let rig = try ActionsRig(settings: ["plugins.meetings.actionsWriter": .string("thisMac")]) {
            $0.modelFile = { _ in here.get() ? URL(filePath: "/invented/actions.gguf") : nil }
        }
        await rig.service.start()
        let id = try await rig.meeting(provider: nil)
        rig.service.notesStored(id, origin: .builtIn)
        await rig.settle()
        #expect(rig.detector.meetings.isEmpty)
        here.update { $0 = true }
        await rig.service.writerChanged()
        await rig.settle()
        #expect(rig.detector.meetings.count == 1)
        #expect(rig.settings.actionsWriterChoice == .thisMac)
        await rig.service.shutDown()
    }
}
