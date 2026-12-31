#if DEBUG
import Foundation
import LintelKit
import LintelTestSupport
import Testing

@testable import LintelApp
@testable import LintelConnectors
@testable import MeetingsPlugin

/// The actions as they are released say and do nothing about a tracker: Linear is switched off in this release (the
/// owner's decision of 2026-12-29). Over the connectors of an ordinary build. Every name is invented.
@Suite struct ReleasedWithoutATrackerTests {
    private static let said = "Założę ticket w Linear na błąd logowania, a ofertę wyślę w piątek."

    /// The way out an ordinary build would take, with what would have left.
    private final class Refusing: ConnectorTransport {
        func send(_ request: ConnectorRequest) async throws(ConnectorError) -> ConnectorResponse {
            Issue.record("something was sent")
            throw .offline
        }
    }

    /// The registry of an ordinary build, with what it ships: no trial apps and `LinearRelease.shipped`.
    private func released() throws -> (hub: ConnectorHub, root: URL) {
        let root = FileManager.default.temporaryDirectory.appending(path: "lintel-released-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let network = ConnectorNetwork.build(
            keychain: InMemoryKeychainClient(), trial: false, linear: .shipped, makeTransport: { _ in Refusing() },
            openBrowser: { _ in false })
        let environment = ConnectorEnvironment(
            mail: QAMailComposer(), calendar: QACalendarStore(),
            invitations: InvitationFolder(root: root.appending(path: "invitations")), network: network)
        return (ConnectorHub(registry: ConnectorRegistry(environment: environment)), root)
    }

    private func pipeline(_ targets: [ActionTarget]) -> ActionsPipeline {
        let document = MeetingDocument(
            id: 1, uuid: "m-1", startedAt: Date(timeIntervalSince1970: 1_796_806_800), durationMs: 10_000,
            title: "Sprint", status: .ready, speakerMode: .diarized, audioState: .deleted, notesMarkdown: nil,
            notesStatus: .ok, notesDroppedCount: 0,
            speakers: [.init(id: 1, label: "Marta", isSelf: true, channel: .mic)],
            segments: [.init(id: 101, channel: .mic, startMs: 0, endMs: 5_000, speakerID: 1, text: Self.said)])
        return ActionsPipeline(
            ActionsPipeline.Material(
                document: document, selfName: "Marta", targets: targets.map(\.promptTarget), timeZone: .gmt))
    }

    @Test func noAppTakesATask() async throws {
        let (hub, root) = try released()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(
            hub.registry.connectors.map { type(of: $0).descriptor.id.rawValue } == ["mail.draft", "calendar.mac"])
        let targets = await hub.targets()
        #expect(targets.map(\.content).contains(.native(.mail)) && targets.map(\.content).contains(.native(.event)))
        #expect(targets.allSatisfy { [.native(.mail), .native(.event)].contains($0.content) })
        // What Settings and the Actions tab go by before they speak of tickets.
        #expect(!targets.takesTasks)
    }

    /// The rule about the user's own promises needs a tracker, so the writer is asked word for word as without it.
    @Test func theWriterIsAskedAsWithoutTheRuleOfOwnPromises() async throws {
        let (hub, root) = try released()
        defer { try? FileManager.default.removeItem(at: root) }
        let targets = await hub.targets()
        #expect(ActionsPrompt.ownPromisesAreTasks)
        let without = ActionsPrompt.systemText(
            trackers: [], asksForFile: ActionsPrompt.asksForFile, ownPromisesAreTasks: false)
        let messages = pipeline(targets).messages()
        #expect(messages.first?.role == "system")
        #expect(messages.first?.content == without)
        #expect(ActionsPrompt.trackers(targets.map(\.promptTarget)).isEmpty)
    }

    @Test(arguments: ["linear", "jira", "mail.draft", "calendar.mac"])
    func noTaskCardIsMade(target: String) async throws {
        let (hub, root) = try released()
        defer { try? FileManager.default.removeItem(at: root) }
        let task: [String: Any] = [
            "type": "task", "target": target, "quote": "Założę ticket w Linear na błąd logowania",
            "speaker": "Marta", "promised_by": "Marta", "title": "Błąd logowania",
        ]
        let mail: [String: Any] = [
            "type": "mail", "target": "mail.draft", "quote": "ofertę wyślę w piątek", "speaker": "Marta",
            "promised_by": "Marta", "title": "Oferta", "text": "Treść.",
        ]
        let data = try JSONSerialization.data(withJSONObject: ["actions": [task, mail], "withdrawals": []])
        let outcome = try pipeline(await hub.targets()).detect([.init(text: String(decoding: data, as: UTF8.self))])
        // The mail shows the answer was read.
        #expect(outcome.actions.map(\.content.kind) == [.mail])
    }

    /// Every sentence of the catalog that names Linear, a ticket or an issue. Each is drawn only for a tracker that is
    /// connected, only where an app takes tasks, by a screen a release does not have, or speaks of a problem report.
    /// A new one has to say which, so Settings, the Actions tab, the strip with the news and the words of the consent
    /// gain none by the way.
    private static let trackerSentences: Set<String> = [
        "After a meeting, Lintel prepares emails, events and issues in these apps. Lintel carries out none of them until you approve it.",
        "Choose a team to create issues.",
        "Disconnect Linear?",
        "Issues go only here.",
        "Linear opens in your browser. Sign in there and give your consent.",
        "Lintel deletes the Linear sign-in from your keychain. Issues Lintel already created stay in Linear. Waiting ones ask you to connect again.",
        "Lintel deletes the token from your keychain. Tickets Lintel already created stay in Jira. Waiting tickets say “Jira isn’t connected”.",
        "Lintel opens Linear in your browser. After you sign in, it can create the issues you approve, with exactly the fields you see on the card.",
        "Lintel opens a problem report with the subject “Missing app:” filled in. Tell us which app you need there. Lintel adds nothing about you or your meetings.",
        "Lintel prepares emails, events and issues from what was agreed. Lintel carries out none of them until you approve it. Needs notes.",
        "Open Report",
        "The consent in Linear is wider: it covers reading the whole account and issues in every team. Lintel writes only to the team you pick next, and assigns nobody.",
        "The issues you approve go here. You can change it in Settings.",
        "This account has no team yet. Create one in Linear and try again.",
        "Through your Linear account",
        "Your token goes into your keychain. Lintel uses it to check your account, to show choices on a card and to create the tickets you approve.",
        "actions.button.createInLinear",
        "actions.error.connectToCreate",
        "actions.hold.linear",
        "actions.issue.confirm",
        "actions.issue.text",
        "actions.matters.confirm.spoken.issue",
        "actions.matters.title.issue",
        "actions.none.text",
        "actions.type.jira",
        "actions.type.linear",
        "connectors.jira.help",
        "connectors.jira.viaOwnTask",
        "connectors.linear.clientID",
        "connectors.linear.help",
        "connectors.linear.name",
        "connectors.linear.person",
        "connectors.linear.personLine",
        "connectors.linear.pickTeam",
        "connectors.linear.pickTeam.settings",
        "connectors.linear.priority.high",
        "connectors.linear.priority.low",
        "connectors.linear.priority.medium",
        "connectors.linear.priority.urgent",
        "connectors.linear.via",
        "connectors.linear.viaOwnTask",
        "create an issue you approve",
        "read your email address, your Linear workspace name and the list of teams",
        "undo an issue it created, if nobody changed it",
    ]

    @Test func noOtherSentenceSpeaksOfATracker() throws {
        let catalog = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appending(path: "Resources/Localizable.xcstrings")
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: catalog)) as? [String: Any]
        let strings = try #require(json?["strings"] as? [String: Any])
        let names = try Regex(#"linear|ticket|zgłosz|tracker|\bissue"#).ignoresCase()
        func values(_ node: Any) -> [String] {
            guard let node = node as? [String: Any] else { return [] }
            return node.flatMap { key, value in
                key == "value" ? [value as? String].compactMap(\.self) : values(value)
            }
        }
        let found = strings.filter { key, entry in
            ([key] + values(entry)).contains { $0.contains(names) }
        }
        #expect(found.count > 1, "the catalog was not read")
        #expect(
            Set(found.keys) == Self.trackerSentences, "\(Set(found.keys).symmetricDifference(Self.trackerSentences))")
    }
}
#endif
