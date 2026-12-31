import Foundation
import LintelKit
import LintelProviders
import LintelSpeech
import LintelTestSupport
import LintelUI
import Testing

@testable import MeetingsPlugin

private let model = LLMModelCatalog.actionsModel

/// `ActionsWriterPolicy.isMacModelReleased`. Every test here states the switch it holds, or follows the one of the
/// build, so turning it on is a change of that one line.
@MainActor @Suite("Actions: the model on this Mac, released or not", .timeLimit(.minutes(10)))
struct ActionsMacModelSwitchTests {
    // MARK: The decision

    /// Every input of the decision with the switch off: the model is never named and its download never offered.
    @Test(arguments: [ActionsWriterPolicy.NotesSource.local, .claude])
    func offNeverNamesTheModel(notes: ActionsWriterPolicy.NotesSource) {
        let local = URL(string: "http://127.0.0.1:11434")!
        let flags = [false, true]
        var seen = 0
        for choice in [ActionsWriterPolicy.UserChoice.claude, .server, .thisMac, .none] {
            for downloaded in flags {
                for capable in flags {
                    for fits in flags {
                        for found in [nil, model] as [LLMModel?] {
                            for server in [nil, local] as [URL?] {
                                for asked in flags {
                                    for covers in flags {
                                        let input = ActionsWriterPolicy.Input(
                                            notes: notes, localModel: found, modelDownloaded: downloaded,
                                            modelFitsMemory: fits, macIsCapable: capable, choice: choice,
                                            consent: true, serverURL: server, writerAsked: asked,
                                            notesChoiceCoversActions: covers, isMacModelReleased: false)
                                        let ask: ActionsWriterPolicy.Decision =
                                            asked ? .needsWriter : .chooseWriter
                                        let expected: ActionsWriterPolicy.Decision =
                                            switch choice {
                                            case .claude: .claude
                                            case .server: server.map { .server($0) } ?? .needsWriter
                                            case .thisMac: ask
                                            case .none:
                                                notes == .local ? ask : covers ? .claude : .needsWriter
                                            }
                                        #expect(ActionsWriterPolicy.decide(input) == expected, "\(input)")
                                        var refused = input
                                        refused.consent = false
                                        #expect(ActionsWriterPolicy.decide(refused) == .noProcess)
                                        seen += 1
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        #expect(seen == 4 * 128)
    }

    @Test func theInputTakesTheSwitchOfTheBuild() {
        let input = ActionsWriterPolicy.Input(notes: .local, consent: true)
        #expect(input.isMacModelReleased == ActionsWriterPolicy.isMacModelReleased)
    }

    // MARK: The card of the settings

    private func card(
        _ initial: [String: SettingValue] = [:], released: Bool, downloaded: Bool = true, memory: UInt64 = 64 << 30
    ) async throws -> (rig: ActionsCardRig, state: MeetingActionsSettingsState) {
        let rig = try ActionsCardRig(
            initial, downloaded: downloaded, memory: memory, macModelReleased: released)
        await rig.model.refresh()
        return (rig, rig.model.state)
    }

    @Test("off, with the file on the disk: no Use This Mac, no download, no Ready, and the words say only Claude")
    func theCardWithTheFileOnTheDisk() async throws {
        let stored: [[String: SettingValue]] = [[:], [ActionsCardRig.writerKey: .string("thisMac")]]
        for initial in stored {
            for downloaded in [false, true] {
                for memory in [UInt64(16 << 30), 64 << 30] {
                    var state = try await card(initial, released: false, downloaded: downloaded, memory: memory).state
                    #expect(state.localModel == .notReleased && state.writer == nil)
                    #expect(!state.offersThisMac && !state.offersDownload)
                    // Also with the download offered, as the whole design draws it.
                    state.offers = .all
                    #expect(!state.offersThisMac && !state.offersDownload)
                    #expect(state.choiceTitle == "Only Claude can find actions")
                    #expect(
                        state.choiceBody
                            == "Claude starts looking only after you agree. You see what is sent first. Your notes are still written on this Mac."
                    )
                }
            }
        }
    }

    @Test("off, with notes by Claude and a stored choice of this Mac: nothing is said of notes written on this Mac")
    func theCardWithNotesByClaude() async throws {
        var initial = ProviderFixtures.chosen
        initial[ActionsCardRig.writerKey] = .string("thisMac")
        let state = try await card(initial, released: false).state
        #expect(state.writer == nil && !state.notesOnThisMac)
        #expect(state.choiceTitle == "Only Claude can find actions")
        #expect(state.choiceBody == "Claude starts looking only after you agree. You see what is sent first.")
    }

    @Test("off, with Claude chosen and the file on the disk: Stop Using Claude, as on a Mac without the model")
    func theCardWithClaudeChosen() async throws {
        let (rig, state) = try await card([ActionsCardRig.writerKey: .string("claude")], released: false)
        #expect(state.writer == .claude && state.offersStoppingClaude && state.offersAChange)
        #expect(!state.offersThisMac)
        await rig.model.perform(.stopUsingClaude)?.value
        #expect(rig.model.state.writer == nil && !rig.model.state.offersThisMac)
    }

    @Test("on, the card is as before: This Mac with the file, and the words of before without it")
    func theCardReleased() async throws {
        let ready = try await card([ActionsCardRig.writerKey: .string("thisMac")], released: true).state
        #expect(ready.localModel == .installed && ready.writer == .thisMac)

        // The file alone finds nothing: it is offered as a choice.
        let unchosen = try await card(released: true).state
        #expect(unchosen.localModel == .installed && unchosen.writer == nil && unchosen.offersThisMac)
        #expect(unchosen.warnsOfTheModel)

        let missing = try await card(released: true, downloaded: false).state
        #expect(missing.localModel == .downloadable && missing.writer == nil)
        #expect(missing.choiceTitle == "The actions model isn’t on this Mac")
        #expect(
            missing.choiceBody == "Choose how Lintel finds actions. Your notes are still written on this Mac.")

        let weak = try await card(released: true, memory: 16 << 30).state
        #expect(weak.choiceTitle == "Only Claude can find actions")
        #expect(
            weak.choiceBody
                == "Claude starts looking only after you agree. You see what is sent first. Your notes are still written on this Mac."
        )
        #expect(weak.isOnlyClaude && !weak.warnsOfTheModel && !weak.offersThisMac && !weak.offersDownload)
        #expect(missing.warnsOfTheModel == missing.offersDownload && !missing.isOnlyClaude)

        var notesAway = ProviderFixtures.chosen
        notesAway[ActionsCardRig.writerKey] = .string("thisMac")
        let away = try await card(notesAway, released: true, downloaded: false).state
        #expect(away.choiceBody == "Choose how Lintel finds them.")

        let chosen = try await card([ActionsCardRig.writerKey: .string("claude")], released: true).state
        #expect(chosen.offersThisMac && !chosen.offersStoppingClaude)
    }

    // MARK: The choice on the meeting's tab

    @Test func theTabsChoiceSaysOnlyClaudeOnlyWhileItIsTheOnlyOne() throws {
        let only = try ActionsRig { $0.isMacModelReleased = false }
        #expect(only.service.onlyAssistant == ActionOnlyAssistant(notesOnThisMac: false), "notes by Claude")
        only.harness.context.settings.removeValue(for: "notesProvider")
        #expect(only.service.onlyAssistant == ActionOnlyAssistant(notesOnThisMac: true))

        let released = try ActionsRig { $0.isMacModelReleased = true }
        #expect(released.service.onlyAssistant == nil)

        // A Mac without the memory of the model, which says so.
        let small = try ActionsRig(memory: 32 << 30) { $0.isMacModelReleased = true }
        #expect(small.service.onlyAssistant == ActionOnlyAssistant(notesOnThisMac: false, memoryNeeded: 48))
    }

    /// Released, with the model's file on the disk and notes written on this Mac: without the stored choice of this Mac
    /// nothing runs, and "Not now" takes back a choice still waiting for its download.
    @Test(arguments: [false, true])
    func theFileAloneStartsNothing(saidNotNow: Bool) async throws {
        var settings: [String: SettingValue] = ["plugins.meetings.notesEnabled": .bool(true)]
        if saidNotNow { settings[ActionsCardRig.writerKey] = .string("thisMac") }
        let clock = LintelTestSupport.TestClock()
        let rig = try ActionsRig(settings: settings) {
            $0.modelFile = { _ in URL(filePath: "/invented/actions.gguf") }
            $0.sleep = clock.sleeper
        }
        await rig.service.start()
        if saidNotNow { await rig.service.declineChoice() }
        #expect(rig.settings.actionsWriterChoice == .none)
        let id = try await rig.meeting(provider: nil)
        rig.service.notesStored(id, origin: .builtIn)
        await rig.settle()
        #expect(try rig.status(id) == .needsWriter)

        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(15))
        await clock.waitForSleepers(1)
        await rig.service.writerChanged()
        await rig.settle()
        #expect(await rig.service.firstSearch(id) == nil)
        #expect(rig.detector.meetings.isEmpty)
        #expect(try rig.status(id) == .needsWriter)

        // Somebody picks it.
        rig.settings.setActionsWriterChoice(.thisMac)
        await rig.service.writerChanged()
        await rig.settle()
        #expect(rig.detector.meetings.count == 1)
    }

    // MARK: The whole way, from the end of a meeting

    /// The actions model's file, sparse, with the catalog's name and size, where the plugin's model manager looks.
    private func install(in models: URL) throws {
        let folder = models.appending(path: "llm/\(model.package.id)", directoryHint: .isDirectory)
        let file = try #require(model.fileURL(in: folder))
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        #expect(FileManager.default.createFile(atPath: file.path, contents: nil))
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: UInt64(model.package.totalBytes))
        try handle.close()
    }

    /// The plugin as the app builds it, with the model's file in the models folder, notes written on this Mac, the
    /// actions on, and a recording that ends. `nil`: the switch of the build. The released run with this Mac chosen
    /// shows that the file is found and that the model would start; without the choice nothing does.
    @Test(arguments: [(Bool?.none, true), (nil, false), (false, false), (true, true), (true, false)])
    func aMeetingEndsWithTheModelsFileOnThisMac(set: Bool?, isChosen: Bool) async throws {
        let released = set ?? ActionsWriterPolicy.isMacModelReleased
        var settings: [String: SettingValue] = ["plugins.meetings.notesEnabled": .bool(true)]
        if isChosen { settings[ActionsCardRig.writerKey] = .string("thisMac") }
        let harness = try MeetingsHarness(settings: settings, releasedFeatures: [MeetingsPlugin.actionsFeature])
        try install(in: harness.context.modelsDirectory)

        let claude = CountingProviderProcess()
        var system = MeetingsSystem.quiet
        let runner = ProviderFixtures.runner(claude, gate: ProviderGate())
        system.makeProviderRunner = { _, _ in runner }
        let notesModel = ScriptedLLM(handler: NotesFake.standard)
        let actionsModelStarts = Shared(0)
        let nothing = PipelineFixtures.answer([]).text
        let actionsModel = ScriptedLLM { _, _, _ in
            actionsModelStarts.update { $0 += 1 }
            return GenerationResult(text: nothing, stoppedByTokenLimit: false)
        }
        let plugin = MeetingsPlugin(
            context: harness.context, authorizer: nil, system: system,
            adjustActionsDependencies: { dependencies in
                if let set { dependencies.isMacModelReleased = set }
                // A Mac with the memory of the model, whatever this one has.
                dependencies.settings = MeetingsSettings(harness.context.settings, physicalMemory: 64 << 30)
                var detector = ActionsDetector.Dependencies(
                    targets: { PipelineFixtures.targets }, runner: runner, modelFile: dependencies.modelFile)
                detector.lease = LLMLease()
                detector.makeRuntime = { actionsModel }
                dependencies.detector = ActionsDetector(detector)
            },
            adjustNotesDependencies: { dependencies in
                dependencies.lease = LLMLease()
                dependencies.modelFile = { _ in URL(filePath: "/invented/notes.gguf") }
                dependencies.makeRuntime = { notesModel }
            })
        let meeting = Shared<Int64>(0)
        plugin.adjustControllerDependencies = { dependencies in
            dependencies.authorizer = FakeAuthorizer(.granted)
            dependencies.speechModel = { .ready(modelID: "m", folder: URL(filePath: "/invented/speech")) }
            dependencies.makeSession = { _ in
                var behaviour = ScriptedSession.Behaviour()
                behaviour.meetingID = meeting.get()
                behaviour.outcome = MeetingSessionOutcome(result: .ready, meetingID: behaviour.meetingID)
                return ScriptedSession(behaviour)
            }
        }
        try await plugin.activate()
        let store = try #require(plugin.library.store)
        let id = try store.insertMeeting(uuid: "ended", startedAt: .now, speechModelID: "m", status: .ready)
        for utterance in NotesFixtures.meeting() {
            try store.insertSegment(
                meetingID: id, channel: .system, startMs: utterance.startMs, endMs: utterance.startMs + 2_000,
                text: utterance.text)
        }
        meeting.update { $0 = id }
        let controller = try #require(plugin.controller)
        controller.start()
        #expect(await pollUntil("recording") { controller.phase == .recording })
        controller.stop()

        // The meeting's notes are written on this Mac, and then the actions have their turn.
        #expect(
            await pollUntil("notes written and actions settled") {
                let status = try? store.actionsStatus(of: id)
                return !plugin.notes.isBusy && !plugin.actions.isBusy
                    && (status == .needsWriter || status == .ok || status == .empty)
            })
        #expect(try store.notesStatus(of: id) == .ok)
        #expect(!notesModel.calls.isEmpty)
        #expect(claude.contentRuns == 0 && claude.probeRuns == 0)
        let note = NoteKey(pluginID: MeetingLibraryPresentation.pluginID, id: "ended")
        if released && isChosen {
            #expect(actionsModelStarts.get() == 1)
            #expect(try store.actionsStatus(of: id) == .empty)
            #expect(await plugin.actionSource.choiceOffer(for: note) == nil)
            #expect(await plugin.actionSource.onlyAssistant(for: note) == nil)
        } else {
            #expect(actionsModelStarts.get() == 0)
            #expect(try store.actionsStatus(of: id) == .needsWriter)
            #expect(plugin.actionSource.detectionStatus(for: note) == .needsWriter(asked: false))
            #expect(await plugin.actionSource.choiceOffer(for: note) == .anthropic)
            // Beside Claude the tab offers the model, which is here; without the release it says nothing of it, and
            // Claude is the only one.
            #expect(await plugin.actionSource.modelChoice(for: note)?.state == (released ? .downloaded : nil))
            #expect(
                await plugin.actionSource.onlyAssistant(for: note)
                    == (released ? nil : ActionOnlyAssistant(notesOnThisMac: true)))
        }
        await plugin.stopCapture()
        await plugin.deactivate()
    }

    // MARK: The queue

    /// The service with the file on the disk: nothing runs, at the notes, at a later look, or for the stored choice.
    @Test(arguments: [nil, "thisMac"] as [String?])
    func theServiceStartsNothingWithTheFileOnTheDisk(choice: String?) async throws {
        var settings: [String: SettingValue] = ["plugins.meetings.notesEnabled": .bool(true)]
        if let choice { settings[ActionsCardRig.writerKey] = .string(choice) }
        let clock = LintelTestSupport.TestClock()
        let rig = try ActionsRig(settings: settings) {
            $0.isMacModelReleased = false
            $0.modelFile = { _ in URL(filePath: "/invented/actions.gguf") }
            $0.sleep = clock.sleeper
        }
        await rig.service.start()
        let id = try await rig.meeting(provider: nil)
        rig.service.notesStored(id, origin: .builtIn)
        await rig.settle()
        #expect(try rig.status(id) == .needsWriter)

        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(15))
        await clock.waitForSleepers(1)
        await rig.service.writerChanged()
        await rig.settle()
        #expect(await rig.service.searchOffer(id) == nil)
        #expect(await rig.service.firstSearch(id) == nil)
        #expect(rig.detector.meetings.isEmpty)
        #expect(try rig.status(id) == .needsWriter)
    }
}
