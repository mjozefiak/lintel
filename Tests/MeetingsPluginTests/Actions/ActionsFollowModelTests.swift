import AppKit
import Foundation
import GRDB
import LintelKit
import LintelTestSupport
import LintelUI
import SwiftUI
import Testing

@testable import LintelProviders
@testable import MeetingsPlugin

/// Apps that take what the detection finds, so that there is something to ask about. Everything else is not connected.
private struct FollowConnectors: ActionConnectors {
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

/// The plugin with the app's own wiring over a sender that only counts what it is given.
@MainActor
final class FollowRig {
    /// What a build that knows nothing of the actions leaves behind: the switch and the two keys of the choice.
    static let earlier = ProviderFixtures.chosen
    static let notesOnly: [String: SettingValue] = ["plugins.meetings.notesEnabled": .bool(true)]

    let harness: MeetingsHarness
    let process: CountingProviderProcess
    /// How often Claude's program was looked at for the actions.
    let looks = Shared(0)
    private(set) var plugin: MeetingsPlugin!
    /// Opens when Claude is stopped while it looks for actions.
    let interrupted = LintelTestSupport.Latch()

    /// What the actions and their settings take for now; `nil` is the real time.
    let time: Shared<Date?>

    /// Set by `holdsChecks`: the look at Claude's program before a search.
    private let holdsChecks: LintelTestSupport.Latch?
    /// Stated, so that what the card and the tab offer is the same on every machine.
    private let memory: UInt64

    /// With `holdsActions`, Claude answers a search for actions only after that latch opens; with `holdsChecks`, a
    /// search does not start before that one does, and Claude stays free for the notes. `actions` is what Claude
    /// answers a search with: nothing found unless a test says otherwise.
    init(
        _ settings: [String: SettingValue] = FollowRig.earlier, holdsActions: LintelTestSupport.Latch? = nil,
        actions: ActionsPipeline.Answer = PipelineFixtures.answer([]), holdsChecks: LintelTestSupport.Latch? = nil,
        at now: Date? = nil, memory: UInt64 = 64 << 30
    ) async throws {
        self.memory = memory
        self.holdsChecks = holdsChecks
        time = Shared(now)
        harness = try MeetingsHarness(
            settings: settings, connectors: FollowConnectors(), releasedFeatures: ["meetingactions"])
        let interrupted = interrupted
        process = CountingProviderProcess { _, spec in
            let findsActions = spec.arguments.contains(ActionsWriterPolicy.claudeSelection.model)
            if findsActions, let holdsActions, await !holdsActions.wait() {
                interrupted.open()
                throw CancellationError()
            }
            return ProviderFixtures.output(
                answer: findsActions ? actions.text : ProviderFixtures.draft)
        }
        try await start()
    }

    /// The "Actions" card of Settings over this plugin's service.
    func card() async -> MeetingActionsSettingsModel {
        let card = MeetingActionsSettingsModel(
            settings: MeetingsSettings(harness.context.settings, physicalMemory: memory),
            notesProvider: { [provider] in provider.selection }, modelFile: { _ in nil },
            writerChanged: { [provider, actions = plugin.actions] in
                provider.actionsChanged()
                await actions.writerChanged()
            },
            assistantProblem: { nil }, takeStep: { _ in })
        await card.refresh()
        return card
    }

    /// A meeting that is ready now; nothing is waited for.
    func record() throws -> Int64 {
        let id = try insert(endedAt: Date().addingTimeInterval(1))
        plugin.library.meetingReady(id)
        return id
    }

    /// A meeting whose notes the model on this Mac wrote, handed to the actions as the notes service does it.
    func meetingWithNotesFromThisMac() async throws {
        let id = try insert(endedAt: Date().addingTimeInterval(1))
        _ = try store.beginNotes(id)
        try store.finishNotes(
            id, markdown: "Notes.", status: .ok, promptVersion: "p", model: "m", droppedCount: 0, generatedAt: Date())
        plugin.actions.notesStored(id, origin: .builtIn)
        await settle()
    }

    /// A meeting with notes by Claude that nothing ever looked at: `actions_status` is what the database says of a
    /// new row, as after a build that knew nothing of the actions.
    func neverSearched(endedAt: Date = Date().addingTimeInterval(-3600)) throws -> Int64 {
        let id = try insert(endedAt: endedAt)
        _ = try store.beginNotes(id)
        try store.finishNotes(
            id, markdown: "Notes.", status: .ok, promptVersion: "p", model: nil, provider: "claude-code",
            providerModel: "claude-sonnet-5-5", droppedCount: 0, generatedAt: Date())
        return id
    }

    func move(to now: Date) { time.update { $0 = now } }

    /// A meeting with a transcript and no notes yet: nothing is told of it.
    func insert(endedAt: Date, status: MeetingStatus = .ready) throws -> Int64 {
        let id = try store.insertMeeting(
            uuid: UUID().uuidString, startedAt: endedAt, speechModelID: "m", status: status)
        for utterance in NotesFixtures.meeting() {
            try store.insertSegment(
                meetingID: id, channel: .system, startMs: utterance.startMs, endMs: utterance.startMs + 2_000,
                text: utterance.text)
        }
        return id
    }

    private func start() async throws {
        var system = MeetingsSystem.quiet
        let process = process
        system.makeProviderRunner = { _, _ in ProviderFixtures.runner(process, gate: ProviderGate()) }
        // A click looks at Claude's program first; the sender here is no program to look at.
        let holdsChecks = holdsChecks
        let looks = looks
        let time = time
        let stored = harness.context.settings
        let memory = memory
        plugin = MeetingsPlugin(
            context: harness.context, authorizer: nil, system: system,
            adjustActionsDependencies: {
                let now: @Sendable () -> Date = { time.get() ?? Date() }
                $0.now = now
                $0.settings = MeetingsSettings(stored, physicalMemory: memory, now: now)
                $0.assistantProblem = { _ in
                    looks.update { $0 += 1 }
                    _ = await holdsChecks?.wait()
                    return nil
                }
            }, physicalMemory: memory)
        try await plugin.activate()
    }

    /// The app is closed and opened again.
    func restart() async throws {
        await plugin.deactivate()
        try await start()
        await settle()
    }

    func stop() async { await plugin.deactivate() }

    /// What went to Claude to find actions, and what went to it at all.
    var actionRuns: Int { actionSpecs.count }
    var actionSpecs: [ProviderProcessSpec] {
        process.specs.filter { $0.arguments.contains(ActionsWriterPolicy.claudeSelection.model) }
    }

    var store: MeetingsStore { plugin.library.store! }
    var source: MeetingActionSource { plugin.actionSource }
    var provider: ProviderChoiceModel { plugin.ui.model.provider }
    /// The sentence Settings draws under the chosen provider.
    var sentence: String { NotesWrittenByNotices(provider: provider).noticeSentence }

    func stored(_ key: String) -> Bool { harness.settings.value(forKey: "plugins.meetings." + key) != nil }

    /// A meeting that is ready, ended then; its notes are written and whatever follows them runs.
    @discardableResult
    func meeting(endedAt: Date = Date().addingTimeInterval(1)) async throws -> Int64 {
        let id = try insert(endedAt: endedAt)
        plugin.library.meetingReady(id)
        await settle()
        return id
    }

    func settle(sourceLocation: SourceLocation = #_sourceLocation) async {
        let done = await waitFor("the notes and the actions") { !plugin.notes.isBusy && !plugin.actions.isBusy }
        #expect(done, sourceLocation: sourceLocation)
    }

    func key(_ id: Int64) throws -> NoteKey {
        NoteKey(pluginID: MeetingLibraryPresentation.pluginID, id: try #require(try store.meetingUUID(id: id)))
    }

    /// The information is drawn in a window that is shown.
    func showNotice() async {
        await source.searchNoticeWasShown()
        await settle()
    }
}

/// The buttons the card draws.
@MainActor
private func buttonNames(of card: MeetingActionsSettings) -> [String] {
    drawn(SettingsPane { MeetingActionsSection(actions: card) }, role: "AXButton")
}

/// The lines "Details" of the provider notice draws, as Settings has them now.
@MainActor
private func detailLines(_ provider: ProviderChoiceModel) -> [String] {
    provider.detailsExpanded = true
    return drawn(SettingsPane { Section { NotesWrittenByNotices(provider: provider) } }, role: "AXStaticText")
}

/// What elements of one role are called in a view, read the way VoiceOver does it, in a window that is never shown.
@MainActor
private func drawn(_ view: some View, role: String) -> [String] {
    _ = NSApplication.shared
    func assistive(_ on: Bool) {
        _ = NSApplication.shared.perform(
            NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: on as NSNumber,
            with: "AXEnhancedUserInterface" as NSString)
    }
    assistive(true)
    // Tall enough for the whole list: a row outside the window is not built.
    let size = NSSize(width: 700, height: 2_400)
    let host = NSHostingView(rootView: view)
    let window = NSWindow(
        contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size), styleMask: [.borderless],
        backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    host.frame = NSRect(origin: .zero, size: size)
    host.layoutSubtreeIfNeeded()
    defer {
        window.contentView = nil
        window.close()
        assistive(false)
    }
    // SwiftUI's own nodes answer these without declaring `NSAccessibilityProtocol`, so they are asked by name.
    func ask(_ object: NSObject, _ method: String) -> Any? {
        let selector = NSSelectorFromString(method)
        guard object.responds(to: selector) else { return nil }
        return object.perform(selector)?.takeUnretainedValue()
    }
    func names(below object: NSObject) -> [String] {
        let own =
            ask(object, "accessibilityRole") as? String == role
            ? ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"]
                .compactMap { ask(object, $0) as? String } : []
        let children = ask(object, "accessibilityChildren") as? [Any] ?? []
        return own.filter { !$0.isEmpty } + children.compactMap { $0 as? NSObject }.flatMap { names(below: $0) }
    }
    return names(below: host)
}

/// Choosing a model is the consent for actions too, and a choice made without those words waits for the information
/// to be on screen (owner decision of 2026-12-28). Every case counts what the sender was given.
@MainActor
@Suite struct ActionsFollowModelTests {
    private static let hour: TimeInterval = 3600

    @Test func aNewChoiceOfClaudeCoversTheActionsAndNobodyIsAsked() async throws {
        let rig = try await FollowRig(FollowRig.notesOnly)
        rig.provider.choose(.claudeCode)
        await rig.settle()

        let first = try await rig.meeting()
        #expect(rig.actionRuns == 1)
        try await rig.meeting()
        #expect(rig.actionRuns == 2)

        #expect(await rig.source.searchNotice() == nil)
        #expect(await rig.source.consentOffer(for: try rig.key(first)) == nil)
        #expect(await rig.source.choiceOffer(for: try rig.key(first)) == nil)
        #expect(rig.sentence.contains("to find actions"), "\(rig.sentence)")
        await rig.stop()
    }

    /// The three keys no earlier version stored, and what each of them missing means after the update.
    @Test func afterAnUpdateTheMissingKeysHoldEverythingUntilTheInformation() async throws {
        let before = try MeetingsHarness(settings: FollowRig.earlier)
        let missing = MeetingsSettings(before.context.settings)
        #expect(missing.notesProviderChosenAt == nil)
        #expect(missing.notesActionsSince == nil)
        #expect(missing.actionsNotice == nil)
        #expect(!missing.notesChoiceCoversActions(.newChoicesCoverActions))

        let update = Date()
        let rig = try await FollowRig()
        let stored = MeetingsSettings(rig.harness.context.settings)
        // The time of the choice stays unknown; the first start takes the time from which a meeting may go.
        #expect(stored.notesProviderChosenAt == nil)
        #expect(try #require(stored.notesActionsSince) >= update.addingTimeInterval(-1))
        #expect(stored.actionsNotice == nil)
        #expect(await rig.source.searchNotice() == .anthropic)
        try await rig.meeting()
        #expect(rig.actionRuns == 0)
        await rig.stop()
    }

    /// The released app stores the switch and the two keys of the choice, never the mark.
    @Test func anEarlierChoiceSendsNothingForActionsUntilTheInformationWasShown() async throws {
        let shown = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        let rig = try await FollowRig(at: shown.addingTimeInterval(-Self.hour))
        #expect(!rig.stored("notesProviderCoversActions"))
        #expect(await rig.source.searchNotice() == .anthropic)

        let id = try await rig.meeting(endedAt: shown.addingTimeInterval(-60))
        let key = try rig.key(id)
        #expect(rig.process.contentRuns == 1, "the notes only")

        await rig.plugin.actions.writerChanged()
        await rig.settle()
        // "Try Again" and the click of the tab: there is nothing for either of them to do yet.
        await #expect(throws: (any Error).self) { try await rig.source.retryDetection(for: key) }
        await #expect(throws: (any Error).self) { try await rig.source.findActions(for: key, with: .anthropic) }
        await rig.source.dismissSearchNotice()
        await rig.settle()
        rig.provider.chooseModel("opus")
        await rig.settle()
        rig.plugin.notes.regenerate(id)
        await rig.settle()
        try await rig.restart()

        #expect(rig.actionRuns == 0)
        #expect(try rig.store.actionsStatus(of: id) == .needsWriter)
        #expect(await rig.source.searchNotice() == .anthropic, "it was never shown, so it was not closed either")
        #expect(!rig.sentence.contains("actions"), "\(rig.sentence)")

        rig.move(to: shown)
        await rig.showNotice()
        #expect(rig.actionRuns == 0)
        #expect(rig.stored("notesProviderCoversActions"))
        #expect(rig.sentence.contains("to find actions"), "\(rig.sentence)")
        try await rig.meeting(endedAt: shown.addingTimeInterval(1))
        #expect(rig.actionRuns == 1)
        await rig.stop()
    }

    @Test func theInformationStaysUntilItIsClosedAndThenNeverComesBack() async throws {
        let rig = try await FollowRig()
        await rig.showNotice()
        #expect(await rig.source.searchNotice() == .anthropic)
        try await rig.restart()
        #expect(await rig.source.searchNotice() == .anthropic)

        await rig.source.dismissSearchNotice()
        #expect(await rig.source.searchNotice() == nil)
        await rig.showNotice()
        try await rig.restart()
        #expect(await rig.source.searchNotice() == nil)

        try await rig.meeting()
        #expect(rig.actionRuns == 1, "closing it takes nothing back")
        await rig.stop()
    }

    @Test func aMeetingThatEndedBeforeTheUpdateNeverGoesByItself() async throws {
        let rig = try await FollowRig()
        let id = try await rig.meeting(endedAt: Date().addingTimeInterval(-Self.hour))
        let key = try rig.key(id)
        await rig.showNotice()
        #expect(rig.actionRuns == 0)

        rig.plugin.notes.regenerate(id)
        await rig.settle()
        await rig.plugin.actions.writerChanged()
        await rig.settle()
        try await rig.restart()
        #expect(rig.actionRuns == 0)

        #expect(await rig.source.searchWait(for: key) == .olderThanAutomaticSearch)
        #expect(await rig.source.searchOffer(for: key) == .anthropic)
        try await rig.source.findActions(for: key, with: .anthropic)
        await rig.settle()
        #expect(rig.actionRuns == 1)
        await rig.stop()
    }

    @Test func aMeetingThatEndedBeforeTheChoiceOfTheModelNeverGoesByItself() async throws {
        let rig = try await FollowRig(FollowRig.notesOnly)
        rig.provider.choose(.claudeCode)
        await rig.settle()

        let id = try await rig.meeting(endedAt: Date().addingTimeInterval(-Self.hour))
        rig.plugin.notes.regenerate(id)
        await rig.settle()
        try await rig.restart()

        #expect(rig.actionRuns == 0)
        #expect(await rig.source.searchWait(for: try rig.key(id)) == .olderThanChoice)
        await rig.stop()
    }

    /// The update came long ago and nobody has seen the information yet.
    @Test func nothingThatEndedBeforeTheInformationGoesByItselfHoweverRecent() async throws {
        var settings = FollowRig.earlier
        let since = Date().addingTimeInterval(-100 * Self.hour)
        settings["plugins.meetings.notesActionsSince"] = .integer(Int(since.timeIntervalSince1970 * 1000))
        let rig = try await FollowRig(settings)
        let old = try await rig.meeting(endedAt: Date().addingTimeInterval(-30 * Self.hour))
        let recent = try await rig.meeting(endedAt: Date().addingTimeInterval(-23 * Self.hour))
        #expect(rig.actionRuns == 0)

        await rig.showNotice()

        #expect(rig.actionRuns == 0)
        #expect(try rig.store.actionsStatus(of: old) == .needsWriter)
        #expect(try rig.store.actionsStatus(of: recent) == .needsWriter)
        await rig.stop()
    }

    @Test func withTheSwitchOffNothingGoesAndNothingIsSaidOfActions() async throws {
        var settings = FollowRig.earlier
        settings["plugins.meetings.actionsEnabled"] = .bool(false)
        let shown = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        let rig = try await FollowRig(settings, at: shown.addingTimeInterval(-Self.hour))
        #expect(await rig.source.searchNotice() == nil)
        await rig.showNotice()
        #expect(!rig.stored("notesProviderCoversActions"))
        #expect(rig.provider.notesChoiceActions == NotesChoiceActions())
        #expect(!rig.sentence.contains("actions"), "\(rig.sentence)")
        let earlier = try await rig.meeting(endedAt: shown.addingTimeInterval(-120))
        #expect(rig.actionRuns == 0)

        // Switched on later: the information comes first.
        MeetingsSettings(rig.harness.context.settings).setActionsEnabled(true)
        await rig.plugin.actions.writerChanged()
        await rig.settle()
        let waited = try await rig.meeting(endedAt: shown.addingTimeInterval(-60))
        #expect(rig.actionRuns == 0)
        #expect(await rig.source.searchNotice() == .anthropic)

        rig.move(to: shown)
        await rig.showNotice()
        // Neither the one that waited for the information nor the one of the time with the switch off goes by itself.
        #expect(rig.actionRuns == 0)
        #expect(try rig.store.actionsStatus(of: waited) == .needsWriter)
        #expect(try rig.store.actionsStatus(of: earlier) != .needsWriter)
        try await rig.meeting(endedAt: shown.addingTimeInterval(1))
        #expect(rig.actionRuns == 1)
        await rig.stop()
    }

    @Test func aChoiceMadeWithTheSwitchOffIsNoneForActions() async throws {
        var settings = FollowRig.notesOnly
        settings["plugins.meetings.actionsEnabled"] = .bool(false)
        let rig = try await FollowRig(settings)
        rig.provider.choose(.claudeCode)
        await rig.settle()
        #expect(!rig.provider.notesChoiceActions.noticeNamesActions)

        MeetingsSettings(rig.harness.context.settings).setActionsEnabled(true)
        try await rig.meeting()

        #expect(rig.actionRuns == 0)
        #expect(await rig.source.searchNotice() == .anthropic)
        await rig.stop()
    }

    @Test func notesOnThisMacBringNoInformationAndNothingGoes() async throws {
        let rig = try await FollowRig(FollowRig.notesOnly)
        #expect(await rig.source.searchNotice() == nil)
        await rig.showNotice()
        #expect(!rig.stored("notesProviderCoversActions") && !rig.stored("actionsNotice"))
        #expect(rig.process.contentRuns == 0)
        await rig.stop()
    }

    @Test func goingBackToThisMacForgetsTheConsentAndClaudeAgainIsANewChoice() async throws {
        let rig = try await FollowRig(FollowRig.notesOnly)
        rig.provider.choose(.claudeCode)
        await rig.settle()
        rig.provider.useLocal()
        await rig.settle()
        for key in ["notesProviderCoversActions", "notesProviderChosenAt", "notesActionsSince", "actionsNotice"] {
            #expect(!rig.stored(key), "\(key)")
        }

        // Recorded between the two choices: older than the one that counts.
        let between = Date()
        rig.provider.choose(.claudeCode)
        await rig.settle()
        try await rig.meeting(endedAt: between.addingTimeInterval(-1))
        #expect(rig.actionRuns == 0)
        try await rig.meeting()
        #expect(rig.actionRuns == 1)
        await rig.stop()
    }

    /// Claude chosen for actions while the notes were written on this Mac, then for the notes too: taking the first
    /// choice back would change nothing, so the card offers no such button and the switch stops the actions.
    @Test func stopUsingClaudeBesideNotesFromThisMacSendsNothingAfterwards() async throws {
        let rig = try await FollowRig(FollowRig.notesOnly)
        let card = await rig.card()
        card.perform(.showClaudeConsent)
        await card.perform(.useClaude)?.value
        card.perform(.change)
        #expect(buttonNames(of: card.card).contains("Stop Using Claude"))
        try await rig.meetingWithNotesFromThisMac()
        #expect(rig.actionRuns == 1)

        await card.perform(.stopUsingClaude)?.value
        try await rig.meetingWithNotesFromThisMac()

        #expect(rig.actionRuns == 1)
        await rig.stop()
    }

    @Test func claudeForActionsAndThenForNotesLeavesTheSwitchAsTheOnlyStop() async throws {
        let rig = try await FollowRig(FollowRig.notesOnly)
        let card = await rig.card()
        card.perform(.showClaudeConsent)
        await card.perform(.useClaude)?.value
        card.perform(.change)
        #expect(buttonNames(of: card.card).contains("Stop Using Claude"), "while the notes are written on this Mac")

        rig.provider.choose(.claudeCode)
        await rig.settle()

        #expect(card.state.isChanging && card.state.writer == .claude, "\(String(describing: card.state.writer))")
        #expect(!card.state.offersStoppingClaude && !card.state.offersAChange)
        let buttons = buttonNames(of: card.card)
        #expect(buttons.contains("Back") && !buttons.contains("Stop Using Claude"), "\(buttons)")
        await card.perform(.setFindsActions(false))?.value
        try await rig.meeting()
        #expect(rig.actionRuns == 0)
        await rig.stop()
    }

    /// An earlier choice for the notes, and "Use Claude" in Settings before the information was on screen.
    @Test func useClaudeBeforeTheInformationLeavesTheSwitchAsTheOnlyStop() async throws {
        let rig = try await FollowRig()
        let card = await rig.card()
        card.perform(.showClaudeConsent)
        await card.perform(.useClaude)?.value
        card.perform(.change)

        #expect(card.state.writer == .claude)
        #expect(!card.state.offersStoppingClaude && !card.state.offersAChange)
        let buttons = buttonNames(of: card.card)
        #expect(buttons.contains("Back") && !buttons.contains("Stop Using Claude"), "\(buttons)")
        await card.perform(.setFindsActions(false))?.value
        await rig.showNotice()
        try await rig.meeting()
        #expect(rig.actionRuns == 0)
        await rig.stop()
    }

    @Test func switchingActionsOffStopsTheSearchUnderWayAndTheOneThatWaits() async throws {
        let release = LintelTestSupport.Latch()
        let starts = LintelTestSupport.Latch()
        let rig = try await FollowRig(FollowRig.notesOnly, holdsActions: release, holdsChecks: starts)
        rig.provider.choose(.claudeCode)
        await rig.settle()
        let card = await rig.card()
        // Claude writes both notes while the first search has not reached it yet, so the second one waits its turn.
        let running = try rig.record()
        let queued = try rig.record()
        #expect(await waitFor("the search that waits") { rig.plugin.actions.queuedMeetings == [queued] })
        starts.open()
        #expect(await waitFor("the search under way") { rig.actionRuns == 1 })

        await card.perform(.setFindsActions(false))?.value
        #expect(await rig.interrupted.wait(), "the program was stopped")
        release.open()
        await rig.settle()

        #expect(rig.actionRuns == 1)
        for id in [running, queued] {
            #expect(try rig.store.actionsStatus(of: id) == ActionsStatus.none, "\(id)")
        }
        #expect(try rig.store.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM meeting_action") } == 0)
        try await rig.meeting()
        #expect(rig.actionRuns == 1, "no new process while the switch is off")
        await rig.stop()
    }

    @Test func detailsSayWhatGoesSeparatelyAsLongAsItDoes() async throws {
        let names = "Short excerpts of the transcript may go first, separately, to recognise speaker names."
        let actions = [
            "The transcript is sent there separately, after each meeting.",
            "Clicking “Find Actions” or “Try Again” also sends the transcript there.",
            "If the answer can’t be read, the same text is sent again, at most once.",
            "Writing the notes again can send the transcript once more, to find actions.",
        ]
        let rig = try await FollowRig(FollowRig.notesOnly)
        rig.provider.choose(.claudeCode)
        await rig.settle()

        let all = detailLines(rig.provider)
        #expect(all.contains(names), "\(all)")
        #expect(actions.allSatisfy(all.contains), "\(all)")

        rig.plugin.ui.model.namesFromConversation = false
        let unnamed = detailLines(rig.provider)
        #expect(!unnamed.contains(names), "\(unnamed)")
        #expect(actions.allSatisfy(unnamed.contains), "\(unnamed)")

        rig.plugin.ui.model.namesFromConversation = true
        await rig.card().perform(.setFindsActions(false))?.value
        let off = detailLines(rig.provider)
        #expect(off.contains(names), "\(off)")
        #expect(actions.allSatisfy { !off.contains($0) }, "\(off)")
        await rig.stop()
    }

    /// What the last line of that list says about notes written again.
    @Test func notesWrittenAgainAfterAnAnswerSendNothingForActions() async throws {
        let action = PipelineFixtures.action(
            "task", "jira", "Marek wyśle ofertę do klienta do piątku.", speaker: "Anna", title: "Wysłać ofertę")
        let rig = try await FollowRig(FollowRig.notesOnly, actions: PipelineFixtures.answer([action]))
        rig.provider.choose(.claudeCode)
        await rig.settle()
        let id = try await rig.meeting()
        #expect(try rig.store.actionsStatus(of: id) == .ok)
        #expect(rig.actionRuns == 1)
        let sent = rig.process.contentRuns

        rig.plugin.notes.regenerate(id)
        await rig.settle()

        #expect(rig.process.contentRuns == sent + 1, "the notes again, and nothing else")
        #expect(rig.actionRuns == 1)
        await rig.stop()
    }

    /// Claude takes one request at a time: the new notes wait for the search, and its answer is for notes that are
    /// no more.
    @Test func notesWrittenAgainDuringTheSearchSendTheTranscriptOnceMore() async throws {
        let release = LintelTestSupport.Latch()
        let rig = try await FollowRig(FollowRig.notesOnly, holdsActions: release)
        rig.provider.choose(.claudeCode)
        await rig.settle()
        let id = try rig.record()
        #expect(await waitFor("the search") { rig.actionRuns == 1 })

        rig.plugin.notes.regenerate(id)
        #expect(await waitFor("the new notes") { (try? rig.store.notesStatus(of: id)) == .running })
        release.open()
        await rig.settle()

        #expect(rig.actionRuns == 2)
        await rig.stop()
    }

    /// Neither the notes' request nor the actions' one carries a word of the dictation vocabulary.
    @Test func noWordOfTheDictationVocabularyIsSent() async throws {
        let word = "Kwazarobit"
        var settings = FollowRig.notesOnly
        settings["plugins.dictation.vocabularyEnabled"] = .bool(true)
        let rig = try await FollowRig(settings)
        let folder = rig.harness.directory.url.appending(path: "Plugins/dictation", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"{"version": 1, "terms": [{"term": "\#(word)", "aliases": ["kwazar o bit"]}]}"#.utf8)
            .write(to: folder.appending(path: "vocabulary.json"))
        rig.provider.choose(.claudeCode)
        await rig.settle()

        try await rig.meeting()

        #expect(rig.process.contentRuns == 2 && rig.actionRuns == 1, "the notes and the actions")
        for spec in rig.process.specs {
            let sent =
                spec.arguments + spec.environment.map { "\($0.key)=\($0.value)" }
                + [String(decoding: spec.stdin, as: UTF8.self)]
            #expect(sent.allSatisfy { !$0.localizedCaseInsensitiveContains("kwazar") })
        }
        await rig.stop()
    }
}
