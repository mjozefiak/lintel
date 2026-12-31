import Foundation
import LintelKit
import LintelTestSupport
import Testing

@testable import MeetingsPlugin

/// "Erase Data" and what the apps wrote down about the things made for the meetings' cards.
@MainActor
@Suite("Meetings: Erase Data and the apps' records", .timeLimit(.minutes(10)))
struct ActionEraseTests {
    @Test func erasingAsksTheAppsToForgetAfterTheMeetingsAreGone() async throws {
        let connectors = RecordingConnectors()
        let harness = try MeetingsHarness(connectors: connectors)
        let plugin = MeetingsPlugin(context: harness.context)
        try await plugin.activate()
        await plugin.deactivate()
        #expect(connectors.erased.count == 0)

        let folder = harness.pluginDirectory.path
        connectors.look = { !FileManager.default.fileExists(atPath: folder) }
        try await plugin.eraseData()
        #expect(connectors.erased.count == 1)
        #expect(connectors.foundNoMeetings.get())
    }

    @Test func recordsThatStayFailTheErase() async throws {
        let connectors = RecordingConnectors()
        connectors.fails.update { $0 = true }
        let harness = try MeetingsHarness(connectors: connectors)
        let plugin = MeetingsPlugin(context: harness.context)
        await #expect(throws: RecordingConnectors.Refused.self) { try await plugin.eraseData() }
    }
}

/// `NoConnectors` that counts the calls to forget.
private final class RecordingConnectors: ActionConnectors, @unchecked Sendable {
    struct Refused: Error {}

    private let none = NoConnectors()
    let erased = CountLatch()
    let fails = Shared(false)
    let foundNoMeetings = Shared(false)
    /// Set before the call under test, read in it.
    var look: @Sendable () -> Bool = { false }

    func eraseCreatedRecords() async throws {
        erased.increment()
        let gone = look()
        foundNoMeetings.update { $0 = gone }
        if fails.get() { throw Refused() }
    }

    func targets() async -> [ActionTarget] { [] }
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
}
