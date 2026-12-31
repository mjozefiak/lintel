#if DEBUG
import Foundation
import LintelKit
import Testing

@testable import LintelApp
@testable import LintelConnectors

/// The whole way to Linear in a `--qa-linear` run, through `ConnectorHub` and without a screen: the card's target and
/// fields, the hold, the click, the result and Undo. Every name and issue is invented.
@Suite struct LinearWholeWayTests {
    private static let id = LinearConnector.descriptor.id

    private func run(_ arguments: [String] = ["--qa-linear"]) throws -> (ConnectorHub, LinearDemoServer, URL) {
        let root = FileManager.default.temporaryDirectory.appending(path: "lintel-linear-\(UUID().uuidString)")
        let options = try #require(try QAOptions.parse(["Lintel", "--qa-data-root", root.path] + arguments))
        let hub = QAConnectorHub.make(dataRoot: root, linear: options.linear)
        let environment = try #require(hub.registry.environment)
        let transport = environment.transport(for: LinearConnector.descriptor) as? LockedTransport
        return (hub, try #require(transport?.base as? LinearDemoServer), root)
    }

    /// With nothing picked the card's team is empty and says where to pick it; with a pick it says nothing.
    @Test func withoutAPickedTargetTheFieldSaysWhereToPickOne() async throws {
        let (hub, _, root) = try run()
        defer { try? FileManager.default.removeItem(at: root) }
        let environment = try #require(hub.registry.environment)
        func target() async throws -> ActionFieldSpec {
            try #require(await hub.fieldSpecs(kind: .task, connector: Self.id).first { $0.id == .team })
        }
        let picked = try await target()
        #expect(picked.defaultValue != .empty && picked.hint == nil)
        try environment.trialSettings.pick([:], for: Self.id)
        let missing = try await target()
        #expect(missing.defaultValue == .empty && missing.isRequired)
        #expect(missing.hint.map { String(localized: $0) } == "Choose a team in Settings → Trial connections.")
    }

    /// The draft of a click on a task card: the team the card shows, and what the meeting gave.
    private func draft(_ hub: ConnectorHub) async throws -> ActionDraft {
        let specs = await hub.fieldSpecs(kind: .task, connector: Self.id)
        let team = try #require(specs.first { $0.id == .team }?.defaultValue)
        let values: [ActionDraft.FieldValue] = [
            .init(id: .team, value: team),
            .init(id: .title, value: .text("CSV export drops the last row")),
            .init(id: .details, value: .longText("Seen twice this week.")),
            .init(id: .assignee, value: .people([ActionPerson(name: "Ingrid")])),
            .init(id: .due, value: .date(.day(year: 2027, month: 1, day: 8))),
        ]
        return ActionDraft(kind: .task, connectorID: Self.id, target: .native(.task), values: values)
    }

    @Test func oneClickMakesOneIssueAndUndoCancelsIt() async throws {
        let (hub, linear, root) = try run()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(await hub.targets().contains { $0.connectorID == Self.id && $0.content == .native(.task) })
        #expect(await hub.status(of: Self.id).state == .connected)
        let draft = try await draft(hub)
        #expect(
            draft.values.first?.value == .choice(ActionChoice(id: LinearDemo.team, title: LinearDemo.teamTitle)))
        #expect(await hub.hold(for: draft, automation: nil) == .seconds(6))

        let execution = await hub.execute(draft, context: ActionExecutionContext())
        guard case .done(let receipt) = execution else {
            Issue.record("not done: \(execution)")
            return
        }
        #expect(receipt.remoteID == "PRO-7")
        #expect(receipt.link?.absoluteString == "https://linear.app/lintel-proba/issue/PRO-7")
        let made = linear.state.withLock { ($0.creations, Set($0.issues.keys)) }
        #expect(made.0 == 1 && made.1.count == 1)

        try await hub.revert(kind: .task, connector: Self.id, remoteID: "PRO-7")
        #expect(linear.state.withLock { $0.canceled } == made.1)
    }

    @Test(arguments: [
        ("offline", ActionFailure.offline), ("401", ActionFailure.signInExpired),
        ("unknown", ActionFailure.unknownOutcome),
    ])
    func theRunShowsWhatGoesWrong(_ mode: String, _ failure: ActionFailure) async throws {
        let (hub, _, root) = try run(["--qa-linear-mode", mode])
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(await hub.execute(try await draft(hub), context: ActionExecutionContext()) == .failed(failure))
    }

    /// The lost answer again: the second try finds the issue and makes no second one.
    @Test func afterALostAnswerTheSecondTryFindsTheIssue() async throws {
        let (hub, linear, root) = try run(["--qa-linear-mode", "unknown"])
        defer { try? FileManager.default.removeItem(at: root) }
        let draft = try await draft(hub)
        _ = await hub.execute(draft, context: ActionExecutionContext())
        guard case .done(let receipt) = await hub.execute(draft, context: ActionExecutionContext()) else {
            Issue.record("not found")
            return
        }
        #expect(receipt.remoteID == "PRO-7")
        #expect(linear.state.withLock { $0.creations } == 1)
    }

    @Test func theArgumentsAreReadAndAnUnknownModeIsRefused() throws {
        func options(_ arguments: [String]) throws -> QAOptions? { try QAOptions.parse(["Lintel"] + arguments) }
        #expect(try options(["--qa"])?.linear == nil)
        #expect(try options(["--qa-linear"])?.linear == .ok)
        #expect(try options(["--qa-linear-mode", "401", "--qa-linear"])?.linear == .expired)
        #expect(throws: QAOptions.ParseError.self) { try options(["--qa-linear-mode", "slow"]) }
    }

    /// Without the argument a QA run has no trial app and no pretend connection.
    @Test func aQARunWithoutTheArgumentDoesNotKnowLinear() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "lintel-linear-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let hub = QAConnectorHub.make(dataRoot: root)
        #expect(await hub.status(of: Self.id).state == .notConnected)
        #expect(await hub.targets().allSatisfy { $0.connectorID != Self.id })
    }
}
#endif
