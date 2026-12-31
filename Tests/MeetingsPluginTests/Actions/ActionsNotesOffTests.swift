import Foundation
import LintelKit
import LintelSpeech
import LintelTestSupport
import Synchronization
import Testing

@testable import LintelProviders
@testable import MeetingsPlugin

/// Claude Code that keeps what it was given for actions. Its look and its answer can be held.
private final class ListeningClaude: ProviderProcessRunning, Sendable {
    let sent = Shared<[String]>([])
    let stopped = Shared(0)
    let looks = Shared(0)
    let holdsLook = Shared(false)
    let holdsAnswer = Shared(false)
    let atLook = LintelTestSupport.Latch()
    let atAnswer = LintelTestSupport.Latch()
    let look = LintelTestSupport.Latch()
    let answer = LintelTestSupport.Latch()

    func runContent(_ spec: ProviderProcessSpec) async throws -> ProviderProcessOutput {
        guard spec.arguments.contains(ActionsWriterPolicy.claudeSelection.model) else {
            return ProviderProcessOutput(stdout: Data(), stderr: Data(), exitCode: 1, ending: .exited)
        }
        sent.update { $0.append(String(decoding: spec.stdin, as: UTF8.self)) }
        if holdsAnswer.get() {
            atAnswer.open()
            _ = await answer.wait()
            if Task.isCancelled {
                stopped.update { $0 += 1 }
                return ProviderProcessOutput(stdout: Data(), stderr: Data(), exitCode: 15, ending: .cancelled)
            }
        }
        return ProviderFixtures.output(answer: PipelineFixtures.answer([]).text)
    }

    func runProbe(_ spec: ProviderProcessSpec) async throws -> ProviderProcessOutput {
        looks.update { $0 += 1 }
        if holdsLook.get() {
            atLook.open()
            _ = await look.wait()
        }
        let text = spec.arguments.contains("--version") ? "2.1.358 (Claude Code)" : #"{"loggedIn": true}"#
        return ProviderProcessOutput(stdout: Data(text.utf8), stderr: Data(), exitCode: 0, ending: .exited)
    }
}

/// The look for a model file: the next one after `arm` waits for `release`.
private final class HeldModelRead: Sendable {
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

private struct TargetsOnly: ActionConnectors {
    private let none = NoConnectors()
    func targets() async -> [ActionTarget] { PipelineFixtures.targets }
    func fieldSpecs(kind: ActionKind, connector: ConnectorID) async -> [ActionFieldSpec] { [] }
    func choices(_ request: ActionChoiceRequest) async throws(ActionFailure) -> [ActionChoice] { [] }
    func hold(for draft: ActionDraft, automation: String?) async -> Duration? { nil }
    func execute(_ draft: ActionDraft, context: ActionExecutionContext) async -> ActionExecution {
        await none.execute(draft, context: context)
    }
    func status(of connector: ConnectorID) async -> ConnectionStatusSummary { await none.status(of: connector) }
    func changes() -> AsyncStream<Void> { none.changes() }
    func openDraft(_ draft: ActionDraft) async -> ActionExecution { await none.openDraft(draft) }
    func automations() async -> [ActionAutomation] { [] }
    func sendToAutomation(
        _ draft: ActionDraft, context: ActionAutomationContext, automation: String
    ) async -> ActionExecution {
        await none.sendToAutomation(draft, context: context, automation: automation)
    }
    func preferredMailAccount() async -> ActionAccount? { nil }
    func prepareSuggestion(_ proposal: ActionSuggestionProposal) async -> ActionSuggestionPreparation {
        await none.prepareSuggestion(proposal)
    }
    func revert(kind: ActionKind, connector: ConnectorID, remoteID: String) async throws(ActionFailure) {}
}

/// "Write notes after each meeting" off holds the actions too: nothing of a meeting goes to Claude unless the user
/// asked for it. The running plugin with the switch of its Settings and a Claude that keeps what it is given.
@MainActor
@Suite("Actions with the notes off", .timeLimit(.minutes(5)))
struct ActionsNotesOffTests {
    nonisolated enum Named: CaseIterable {
        /// Claude chosen for the actions, or named by the choice for the notes that covers them.
        case forActions, byTheNotes
    }

    @MainActor
    private struct Rig {
        let harness: MeetingsHarness
        let plugin: MeetingsPlugin
        let claude = ListeningClaude()
        let modelRead = HeldModelRead()
        let directory: TemporaryDirectory

        init(_ named: Named?) async throws {
            let harness = try MeetingsHarness(
                settings: ["plugins.meetings.notesEnabled": .bool(true)], connectors: TargetsOnly())
            self.harness = harness
            let directory = try TemporaryDirectory()
            self.directory = directory
            var system = MeetingsSystem.quiet
            let caches = directory.url
            let program = claude
            system.makeProviderRunner = { _, _ in
                ProviderRunner(
                    system: ProviderSystem(locator: QuietProviderLocator(), process: program),
                    descriptors: [ProviderDescriptor.claudeCode.with(isolationVerified: true)], cachesDirectory: caches,
                    gate: ProviderGate(), temporaryDirectory: caches)
            }
            let read = modelRead
            let clock = LintelTestSupport.TestClock()
            plugin = MeetingsPlugin(
                context: harness.context, authorizer: FakeAuthorizer(.granted), system: system,
                adjustActionsDependencies: {
                    $0.isReleased = true
                    $0.sleep = clock.sleeper
                    $0.modelFile = { _ in
                        await read.pass()
                        return nil
                    }
                }, physicalMemory: 64 << 30)
            try await plugin.activate()
            switch named {
            case .forActions: plugin.settings.setActionsWriterChoice(.claude)
            case .byTheNotes:
                plugin.settings.recordNotesProviderChoice(coversActions: true, actionsReleased: true)
                plugin.settings.setNotesProvider(ActionsFixtureSet.selection)
            // Claude writes the notes and its choice says nothing of the actions: the meetings wait.
            case nil: plugin.settings.setNotesProvider(ActionsFixtureSet.selection)
            }
        }

        var store: MeetingsStore { plugin.library.store! }

        /// A meeting with notes by Claude that ends after the choice, or long before it.
        func meeting(endedLongAgo: Bool = false) async throws -> Int64 {
            let now = Date().timeIntervalSince1970
            let id = try await ActionsRig.seed(
                store, notes: .ok, provider: "claude-code",
                startedAt: Date(timeIntervalSince1970: endedLongAgo ? now - 7200 : now - 60))
            let ended = endedLongAgo ? now - 3600 : now + 2
            try store.write {
                try $0.execute(sql: "UPDATE meeting SET ended_at = ? WHERE id = ?", arguments: [ended, id])
            }
            return id
        }

        func stored(_ id: Int64) {
            plugin.actions.notesStored(id, origin: .provider(ActionsFixtureSet.selection))
        }

        /// The switch of Settings.
        var notesOn: Bool {
            get { plugin.ui.model.notes.enabled }
            nonmutating set { plugin.ui.model.notes.enabled = newValue }
        }

        func settle(sourceLocation: SourceLocation = #_sourceLocation) async {
            let actions = plugin.actions
            #expect(await pollUntil("the actions rest") { !actions.isBusy }, sourceLocation: sourceLocation)
        }

        func status(_ id: Int64) throws -> ActionsStatus? { try store.actionsStatus(of: id) }

        func end() async {
            claude.look.open()
            claude.answer.open()
            modelRead.release.open()
            await plugin.deactivate()
        }
    }

    @Test(arguments: Named.allCases)
    func aJobThatStandsAtTheLookAtTheProgramSendsNothing(named: Named) async throws {
        let rig = try await Rig(named)
        let id = try await rig.meeting()
        rig.claude.holdsLook.update { $0 = true }
        rig.stored(id)
        #expect(await rig.claude.atLook.wait())
        rig.notesOn = false
        rig.claude.look.open()
        await rig.settle()
        #expect(rig.claude.sent.get().isEmpty)
        #expect(try rig.status(id) == ActionsStatus.none)
        await rig.end()
    }

    @Test(arguments: Named.allCases)
    func aJobThatStandsAtTheModelReadSendsNothing(named: Named) async throws {
        let rig = try await Rig(named)
        let id = try await rig.meeting()
        rig.modelRead.arm()
        rig.stored(id)
        #expect(await rig.modelRead.entered.wait())
        rig.notesOn = false
        rig.modelRead.release.open()
        await rig.settle()
        #expect(rig.claude.sent.get().isEmpty)
        #expect(try rig.status(id) == ActionsStatus.none)
        await rig.end()
    }

    /// The running process is stopped, the meeting that waits behind it is not sent, neither is a failure, and the
    /// switch going on again sends neither.
    @Test(arguments: Named.allCases)
    func theRunningProcessIsStoppedAndNothingIsSentLater(named: Named) async throws {
        let rig = try await Rig(named)
        let first = try await rig.meeting()
        let second = try await rig.meeting()
        rig.claude.holdsAnswer.update { $0 = true }
        rig.stored(first)
        rig.stored(second)
        #expect(await rig.claude.atAnswer.wait())
        rig.notesOn = false
        await rig.settle()
        #expect(rig.claude.stopped.get() == 1)
        #expect(rig.claude.sent.get().count == 1)
        #expect(try rig.status(first) == ActionsStatus.none)
        #expect(try rig.status(second) == ActionsStatus.none)
        rig.claude.holdsAnswer.update { $0 = false }
        rig.notesOn = true
        await rig.plugin.actions.writerChanged()
        await rig.settle()
        #expect(rig.claude.sent.get().count == 1)
        await rig.end()
    }

    /// The user's own search goes on; the job nobody asked for that waits behind it is dropped, also when the switch
    /// is on again before its turn.
    @Test func aQueuedJobIsDroppedAndAnAskedOneGoesOn() async throws {
        let rig = try await Rig(.forActions)
        let asked = try await rig.meeting()
        let queued = try await rig.meeting()
        rig.claude.holdsAnswer.update { $0 = true }
        #expect(try await rig.plugin.actions.findFirstActions(asked, with: .anthropic))
        #expect(await rig.claude.atAnswer.wait())
        rig.stored(queued)
        rig.notesOn = false
        rig.notesOn = true
        rig.claude.answer.open()
        await rig.settle()
        #expect(rig.claude.stopped.get() == 0)
        #expect(rig.claude.sent.get().count == 1)
        #expect(try rig.status(asked) == .empty)
        #expect(try rig.status(queued) == ActionsStatus.none)
        await rig.end()
    }

    @Test(arguments: Named.allCases)
    func findActionsStillSendsWithTheNotesOff(named: Named) async throws {
        let rig = try await Rig(named)
        rig.notesOn = false
        let id = try await rig.meeting()
        let looks = rig.claude.looks.get()
        rig.stored(id)
        await rig.settle()
        // Not queued at all: Claude's program is not even looked at.
        #expect(rig.claude.looks.get() == looks)
        #expect(rig.claude.sent.get().isEmpty)
        #expect(await rig.plugin.actions.firstSearch(id) == ActionFirstSearch(assistant: .anthropic))
        #expect(try await rig.plugin.actions.findFirstActions(id, with: .anthropic))
        await rig.settle()
        #expect(rig.claude.sent.get().count == 1)
        #expect(rig.claude.sent.get().first?.contains(ActionsFixtureSet.sentence) == true)
        #expect(try rig.status(id) == .empty)
        await rig.end()
    }

    @Test func aWaitingMeetingStillHasItsClickWithTheNotesOff() async throws {
        let rig = try await Rig(.forActions)
        let id = try await rig.meeting(endedLongAgo: true)
        rig.stored(id)
        await rig.settle()
        #expect(try rig.status(id) == .needsWriter)
        rig.notesOn = false
        #expect(await rig.plugin.actions.searchOffer(id) == .anthropic)
        #expect(try await rig.plugin.actions.findActions(id, with: .anthropic))
        await rig.settle()
        #expect(rig.claude.sent.get().count == 1)
        await rig.end()
    }

    /// A meeting that waited for a writer while the switch was off does not go by itself once it is on again, whether
    /// or not anything looked at it in between.
    @Test(arguments: [false, true])
    func aMeetingThatWaitedIsNotSentOnceTheNotesAreOnAgain(lookedAtWhileOff: Bool) async throws {
        let rig = try await Rig(nil)
        let id = try await rig.meeting()
        rig.stored(id)
        await rig.settle()
        #expect(try rig.status(id) == .needsWriter)
        rig.notesOn = false
        if lookedAtWhileOff {
            rig.plugin.settings.setActionsWriterChoice(.claude)
            await rig.plugin.actions.writerChanged()
            rig.notesOn = true
        } else {
            rig.notesOn = true
            rig.plugin.settings.setActionsWriterChoice(.claude)
        }
        await rig.plugin.actions.writerChanged()
        await rig.settle()
        #expect(rig.claude.sent.get().isEmpty)
        #expect(await rig.plugin.actions.searchOffer(id) == .anthropic)
        await rig.end()
    }

    /// After a start with the switch off, the meetings that waited are not sent once it is on. With the switch on at
    /// the start the same meeting goes.
    @Test(arguments: [false, true])
    func aStartWithTheNotesOffLeavesTheWaitingOnesToTheirClick(onAtStart: Bool) async throws {
        var settings = ProviderFixtures.chosen
        settings["plugins.meetings.notesEnabled"] = .bool(onAtStart)
        let rig = try ActionsRig(settings: settings)
        let id = try await rig.meeting()
        // Ended within the last day of the rig's clock, so the start takes it up.
        try rig.store.write {
            try $0.execute(
                sql: "UPDATE meeting SET ended_at = ?, actions_status = 'needsWriter' WHERE id = ?",
                arguments: [1_800_000_000 - 60, id])
        }
        await rig.service.start()
        // On again before anything looked at the waiting ones.
        rig.settings.setNotesEnabled(true)
        await rig.service.writerChanged()
        await rig.settle()
        #expect(rig.detector.meetings.count == (onAtStart ? 1 : 0))
        await rig.service.shutDown()
    }

    /// The model on this Mac still takes a meeting that waited with the notes off, as before: nothing leaves the Mac.
    @Test func theModelOnThisMacStillTakesAMeetingThatWaited() async throws {
        var settings = ProviderFixtures.chosen
        settings["plugins.meetings.notesEnabled"] = .bool(false)
        let rig = try ActionsRig(settings: settings) {
            // The choice of Claude for the notes does not cover the actions: the meeting waits.
            $0.notesConsent = .notesOnly
            $0.modelFile = { _ in URL(filePath: "/invented/actions.gguf") }
        }
        let id = try await rig.meeting()
        try rig.store.write {
            try $0.execute(
                sql: "UPDATE meeting SET ended_at = ?, actions_status = 'needsWriter' WHERE id = ?",
                arguments: [1_800_000_000 - 60, id])
        }
        await rig.service.start()
        await rig.service.writerChanged()
        await rig.settle()
        #expect(rig.detector.meetings.isEmpty)
        rig.settings.setActionsWriterChoice(.thisMac)
        await rig.service.writerChanged()
        await rig.settle()
        #expect(rig.detector.meetings.count == 1)
        await rig.service.shutDown()
    }

    // MARK: The user's own server, the jobs behind the running one, and what waits

    /// Chosen as a click stores it, with its moment: meetings that end later go by themselves.
    private func chooseOwnServer(in rig: ActionsRig) {
        #expect(rig.settings.setActionsServerURL("http://127.0.0.1:11434"))
        rig.settings.setActionsWriterChoice(.server)
    }

    /// The switch of Settings, as the service hears of it.
    private func turnNotes(_ isOn: Bool, in rig: ActionsRig) {
        rig.settings.setNotesEnabled(isOn)
        rig.service.selectionChanged()
    }

    /// The user's own server is held by the switch like Claude.
    @Test func theUsersOwnServerIsStoppedToo() async throws {
        let latch = LintelTestSupport.Latch()
        let detector = FakeDetector.held(by: latch)
        let rig = try ActionsRig(detector)
        chooseOwnServer(in: rig)
        await rig.service.start()
        let running = try await rig.meeting()
        rig.notesStored(running)
        await detector.started.wait(atLeast: 1)
        turnNotes(false, in: rig)
        await rig.settle()
        let later = try await rig.meeting()
        rig.notesStored(later)
        await rig.settle()
        #expect(detector.meetings == [running])
        #expect(try rig.status(running) == ActionsStatus.none)
        #expect(try rig.status(later) == ActionsStatus.none)
        latch.open()
        await rig.service.shutDown()
    }

    /// Notes stored again while the job runs leave a job behind it: the switch drops that one too.
    @Test func theJobForNotesStoredAgainIsDropped() async throws {
        let latch = LintelTestSupport.Latch()
        let detector = FakeDetector { material, _ throws(ActionsDetectionFailure) in
            guard await latch.wait(), !Task.isCancelled else { throw ActionsDetectionFailure.cancelled }
            return ActionsFixtureSet.detection(for: material)
        }
        let rig = try ActionsRig(detector)
        await rig.service.start()
        let id = try await rig.meeting()
        rig.notesStored(id)
        await detector.started.wait(atLeast: 1)
        rig.notesStored(id)
        // Off and on before the stopped job has ended.
        turnNotes(false, in: rig)
        turnNotes(true, in: rig)
        latch.open()
        await rig.settle()
        #expect(detector.meetings == [id])
        #expect(try rig.status(id) == ActionsStatus.none)
        await rig.service.shutDown()
    }

    /// A job parked behind one an earlier start left behind is dropped by the switch.
    @Test func aJobParkedBehindALateOneIsDropped() async throws {
        let late = LintelTestSupport.Latch()
        let calls = CountLatch()
        let detector = FakeDetector { material, _ throws(ActionsDetectionFailure) in
            // The first run outlives its cancellation.
            if calls.increment() == 1 { _ = await Task.detached { await late.wait() }.value }
            return ActionsFixtureSet.detection(for: material)
        }
        let clock = LintelTestSupport.TestClock()
        let rig = try ActionsRig(detector) { $0.sleep = clock.sleeper }
        await rig.service.start()
        let id = try await rig.meeting()
        rig.notesStored(id)
        await detector.started.wait(atLeast: 1)
        let stopping = Task { await rig.service.shutDown() }
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(5))
        await stopping.value
        await rig.service.start()
        rig.notesStored(id)
        await rig.settle()
        #expect(rig.service.parkedMeetings == [id])
        turnNotes(false, in: rig)
        #expect(rig.service.parkedMeetings.isEmpty)
        turnNotes(true, in: rig)
        late.open()
        await detector.ended.wait(atLeast: 1)
        #expect(await waitFor("the late job to end") { !rig.service.isRunningAnyJob })
        await rig.settle()
        #expect(detector.meetings == [id])
        await rig.service.shutDown()
    }

    /// A job queued before the switch went off finds no writer after it is on again: what waits carries the job's
    /// number, so a writer named later does not send it. Without the switch the same meeting goes.
    @Test(arguments: [false, true])
    func aWaitAfterAJobWithoutAWriterKeepsTheJobsNumber(switched: Bool) async throws {
        let read = HeldModelRead()
        let rig = try ActionsRig {
            $0.modelFile = { _ in
                await read.pass()
                return nil
            }
        }
        await rig.service.start()
        let id = try await rig.meeting(provider: nil)
        read.arm()
        rig.service.notesStored(id, origin: .builtIn)
        #expect(await read.entered.wait())
        if switched {
            turnNotes(false, in: rig)
            turnNotes(true, in: rig)
        }
        read.release.open()
        await rig.settle()
        #expect(try rig.status(id) == .needsWriter)
        rig.settings.setActionsWriterChoice(.claude)
        await rig.service.writerChanged()
        await rig.settle()
        #expect(rig.detector.meetings.count == (switched ? 0 : 1))
        await rig.service.shutDown()
    }

    /// The same for a search the user asked for that loses its writer while it runs, with Claude and with the user's
    /// own server: it went on with the switch off, and what waits after it does not go by itself.
    @Test(arguments: [ActionAssistant.anthropic, .server], [false, true])
    func aWaitAfterAnAskedSearchKeepsTheJobsNumber(assistant: ActionAssistant, switched: Bool) async throws {
        let latch = LintelTestSupport.Latch()
        let calls = CountLatch()
        let detector = FakeDetector { material, _ throws(ActionsDetectionFailure) in
            if calls.increment() == 1 {
                _ = await latch.wait()
                throw ActionsDetectionFailure.writerMissing
            }
            return ActionsFixtureSet.detection(for: material)
        }
        let rig = try ActionsRig(detector)
        if assistant == .server { chooseOwnServer(in: rig) }
        await rig.service.start()
        let id = try await rig.meeting()
        #expect(try await rig.service.findFirstActions(id, with: assistant))
        await detector.started.wait(atLeast: 1)
        if switched {
            turnNotes(false, in: rig)
            turnNotes(true, in: rig)
        }
        latch.open()
        await rig.settle()
        #expect(try rig.status(id) == .needsWriter)
        await rig.service.writerChanged()
        await rig.settle()
        #expect(detector.meetings.count == (switched ? 1 : 2))
        await rig.service.shutDown()
    }

    // MARK: The check directly before a process

    /// What the authorization of a job answers after `change`, made without telling the service: the last check reads
    /// everything again.
    private func allowed(
        asked: Bool = false, settings: [String: SettingValue] = ProviderFixtures.chosen,
        after change: @escaping @Sendable (MeetingsSettings) -> Void
    ) async throws -> [Bool] {
        let answers = Shared<[Bool]>([])
        let box = Shared<MeetingsSettings?>(nil)
        let detector = FakeDetector { material, authorization throws(ActionsDetectionFailure) in
            if let settings = box.get() {
                answers.update { $0.append(true) }
                change(settings)
                let isAllowed = await authorization.isAllowed()
                answers.update { $0[$0.count - 1] = isAllowed }
            }
            return ActionsFixtureSet.detection(for: material)
        }
        let rig = try ActionsRig(detector, settings: settings) {
            $0.modelFile = { _ in URL(filePath: "/invented/actions.gguf") }
        }
        box.update { $0 = rig.settings }
        await rig.service.start()
        let id = try await rig.meeting()
        if asked {
            #expect(try await rig.service.findFirstActions(id, with: .anthropic))
        } else {
            rig.notesStored(id)
        }
        await rig.settle()
        await rig.service.shutDown()
        return answers.get()
    }

    @Test func theLastCheckReadsTheChoiceAndTheNotesSwitchAgain() async throws {
        #expect(try await allowed { _ in } == [true])
        #expect(try await allowed { $0.declineActions() } == [false])
        #expect(try await allowed { $0.setNotesEnabled(false) } == [false])
        #expect(try await allowed(asked: true) { $0.setNotesEnabled(false) } == [true])
    }

    /// The model on this Mac sends nothing anywhere: the switch of the notes does not hold it, as before.
    @Test func theModelOnThisMacRunsWithTheNotesOff() async throws {
        var settings = ProviderFixtures.chosen
        settings["plugins.meetings.actionsWriter"] = .string("thisMac")
        settings["plugins.meetings.notesEnabled"] = .bool(false)
        #expect(try await allowed(settings: settings) { _ in } == [true])
    }

    /// An answer that is already there when the switch goes off is not stored, as with the switch of the actions.
    @Test func aResultAfterTheSwitchWentOffIsNotStored() async throws {
        let box = Shared<MeetingsSettings?>(nil)
        let detector = FakeDetector { material, _ throws(ActionsDetectionFailure) in
            box.get()?.setNotesEnabled(false)
            return ActionsFixtureSet.detection(for: material)
        }
        let rig = try ActionsRig(detector)
        box.update { $0 = rig.settings }
        await rig.service.start()
        let id = try await rig.meeting()
        rig.notesStored(id)
        await rig.settle()
        #expect(try rig.actions(id).isEmpty)
        #expect(try rig.status(id) == ActionsStatus.none)
        await rig.service.shutDown()
    }

    // MARK: "Not now"

    /// The tab's "Not now" is stored when the call returns, not in a later task.
    @Test func notNowOfTheTabIsStoredAtTheClick() async throws {
        let rig = try await Rig(.forActions)
        let id = try await rig.meeting()
        let note = NoteKey(
            pluginID: MeetingLibraryPresentation.pluginID, id: try #require(try rig.store.meetingUUID(id: id)))
        let told = rig.plugin.actionSource.declineAssistantChoiceAtOnce(for: note)
        #expect(rig.harness.settings.value(forKey: ActionsCardRig.writerKey) == nil)
        #expect(rig.harness.settings.value(forKey: ActionsCardRig.askedKey) == .bool(true))
        await told?.value
        #expect(told != nil)
        await rig.end()
    }

    /// An app that ends after the first thing "Not now" writes has no Claude chosen.
    @Test func notNowRemovesTheChoiceBeforeItWritesAnythingElse() {
        let store = RecordingStore()
        let settings = MeetingsSettings(
            PluginSettings(pluginID: MeetingsPlugin.manifest.id, store: store), physicalMemory: 64 << 30)
        settings.setActionsWriterChoice(.claude)
        settings.recordActionsNoticeShown(waited: 0)
        store.writes.update { $0 = [] }
        settings.declineActions()
        #expect(store.writes.get().first == RecordingStore.Write(key: ActionsCardRig.writerKey, removes: true))
    }
}

private final class RecordingStore: SettingsStore {
    struct Write: Equatable {
        var key: String
        var removes: Bool
    }

    let writes = Shared<[Write]>([])
    private let values = Shared<[String: SettingValue]>([:])

    func value(forKey key: String) -> SettingValue? { values.get()[key] }

    func setValue(_ value: SettingValue?, forKey key: String) {
        writes.update { $0.append(Write(key: key, removes: value == nil)) }
        values.update { $0[key] = value }
    }
}
