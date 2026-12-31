#if DEBUG
import Foundation
import LintelKit
import Testing

@testable import LintelApp
@testable import LintelConnectors

/// The whole way to Jira in a `--qa-jira` run, through `ConnectorHub` and without a screen: the card's target and
/// fields, the hold, the click, the result and Undo. Every name and issue is invented.
@Suite struct JiraWholeWayTests {
    private static let id = JiraConnector.descriptor.id
    private static let issue = "LP-7 · lintel-proba.atlassian.net #10001"

    private func run(_ arguments: [String] = ["--qa-jira"]) throws -> (ConnectorHub, JiraDemoServer, URL) {
        let root = FileManager.default.temporaryDirectory.appending(path: "lintel-jira-\(UUID().uuidString)")
        let options = try #require(try QAOptions.parse(["Lintel", "--qa-data-root", root.path] + arguments))
        let hub = QAConnectorHub.make(dataRoot: root, jira: options.jira)
        let environment = try #require(hub.registry.environment)
        // Asked without a site's hosts, the pretend network gives the server itself.
        let transport = environment.transport(for: JiraConnector.descriptor) as? LockedTransport
        return (hub, try #require(transport?.base as? JiraDemoServer), root)
    }

    /// With nothing picked the card's project is empty and says where to pick it; with a pick it says nothing.
    @Test func withoutAPickedTargetTheFieldSaysWhereToPickOne() async throws {
        let (hub, _, root) = try run()
        defer { try? FileManager.default.removeItem(at: root) }
        let environment = try #require(hub.registry.environment)
        func target() async throws -> ActionFieldSpec {
            try #require(await hub.fieldSpecs(kind: .task, connector: Self.id).first { $0.id == .project })
        }
        let picked = try await target()
        #expect(picked.defaultValue != .empty && picked.hint == nil)
        try environment.trialSettings.pick([:], for: Self.id)
        let missing = try await target()
        #expect(missing.defaultValue == .empty && missing.isRequired)
        #expect(missing.hint.map { String(localized: $0) } == "Choose a project in Settings → Trial connections.")
    }

    /// The draft of a click on a task card: the project the card shows, and what the meeting gave.
    private func draft(_ hub: ConnectorHub) async throws -> ActionDraft {
        let specs = await hub.fieldSpecs(kind: .task, connector: Self.id)
        let project = try #require(specs.first { $0.id == .project }?.defaultValue)
        let values: [ActionDraft.FieldValue] = [
            .init(id: .project, value: project),
            .init(id: .title, value: .text("CSV export drops the last row")),
            .init(id: .details, value: .longText("Seen twice this week.")),
            .init(id: .assignee, value: .people([ActionPerson(name: "Ingrid")])),
            .init(id: .due, value: .date(.day(year: 2027, month: 1, day: 8))),
        ]
        return ActionDraft(kind: .task, connectorID: Self.id, target: .native(.task), values: values)
    }

    @Test func oneClickMakesOneIssueAndUndoDeletesIt() async throws {
        let (hub, jira, root) = try run()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(await hub.targets().contains { $0.connectorID == Self.id && $0.content == .native(.task) })
        #expect(await hub.status(of: Self.id).state == .connected)
        let draft = try await draft(hub)
        #expect(
            draft.values.first?.value
                == .choice(
                    ActionChoice(
                        id: "lintel-proba.atlassian.net/LP/10001",
                        title: "Lintel próba (LP) · Task · lintel-proba.atlassian.net")))
        #expect(await hub.hold(for: draft, automation: nil) == .seconds(6))

        let execution = await hub.execute(draft, context: ActionExecutionContext())
        guard case .done(let receipt) = execution else {
            Issue.record("not done: \(execution)")
            return
        }
        #expect(receipt.remoteID == Self.issue)
        #expect(receipt.link?.absoluteString == "https://lintel-proba.atlassian.net/browse/LP-7")
        #expect(jira.state.withLock { $0.made } == 1)

        try await hub.revert(kind: .task, connector: Self.id, remoteID: Self.issue)
        #expect(jira.state.withLock { $0.issues.isEmpty })
    }

    @Test(arguments: [
        ("offline", ActionFailure.offline), ("401", ActionFailure.signInExpired),
        ("unknown", ActionFailure.unknownOutcome), ("required", ActionFailure.unsupportedField("Cost centre")),
    ])
    func theRunShowsWhatGoesWrong(_ mode: String, _ failure: ActionFailure) async throws {
        let (hub, _, root) = try run(["--qa-jira-mode", mode])
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(await hub.execute(try await draft(hub), context: ActionExecutionContext()) == .failed(failure))
    }

    /// The lost answer again: the second try finds the issue and makes no second one.
    @Test func afterALostAnswerTheSecondTryFindsTheIssue() async throws {
        let (hub, jira, root) = try run(["--qa-jira-mode", "unknown"])
        defer { try? FileManager.default.removeItem(at: root) }
        let draft = try await draft(hub)
        _ = await hub.execute(draft, context: ActionExecutionContext())
        guard case .done(let receipt) = await hub.execute(draft, context: ActionExecutionContext()) else {
            Issue.record("not found")
            return
        }
        #expect(receipt.remoteID == Self.issue)
        #expect(jira.state.withLock { $0.made } == 1)
    }

    /// "Open Jira" on a card leads to the company's own project, on the connected site, and nowhere without one.
    @Test func theCardSendsTheUserToTheCompanysProject() async throws {
        let (hub, _, root) = try run()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(
            await hub.status(of: Self.id).appURL?.absoluteString == "https://lintel-proba.atlassian.net/browse/LP")
        await hub.registry[Self.id]?.disconnect()
        #expect(await hub.status(of: Self.id).appURL == nil)
    }

    @Test func theArgumentsAreReadAndAnUnknownModeIsRefused() throws {
        func options(_ arguments: [String]) throws -> QAOptions? { try QAOptions.parse(["Lintel"] + arguments) }
        #expect(try options(["--qa"])?.jira == nil)
        #expect(try options(["--qa-jira"])?.jira == .ok)
        #expect(try options(["--qa-jira-mode", "401", "--qa-jira"])?.jira == .expired)
        #expect(throws: QAOptions.ParseError.self) { try options(["--qa-jira-mode", "slow"]) }
    }

    /// Without the argument a QA run has no trial app and no pretend connection.
    @Test func aQARunWithoutTheArgumentDoesNotKnowJira() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "lintel-jira-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let hub = QAConnectorHub.make(dataRoot: root)
        #expect(await hub.status(of: Self.id).state == .notConnected)
        #expect(await hub.targets().allSatisfy { $0.connectorID != Self.id })
    }
}
#endif
