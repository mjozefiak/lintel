#if DEBUG
import Foundation
import LintelKit
import LintelTestSupport
import Synchronization
import Testing
import os

@testable import LintelApp
@testable import LintelConnectors
@testable import MeetingsPlugin

/// LIN-126, the whole way: a detected task card for Linear or Jira, the click, the hold, the real connector and the
/// words it writes. The user's own task goes without them in its description, and the card says what goes. Every name
/// is invented.
@MainActor
@Suite struct OwnTaskPersonWholeWayTests {
    enum App: String, CaseIterable, Sendable {
        case linear, jira
        var id: ConnectorID { ConnectorID(rawValue: rawValue) }
    }

    /// Who is on the card.
    enum Who: Sendable {
        case me, anna
        /// A speaker by the label the user has, with no speaker reference.
        case unmarked(String)
    }

    private static let ownLabel = "Person"
    private static let appLabel = "Person (in the description)"

    /// The bodies of what is written to the app, in front of the pretend one.
    private final class Recorder: ConnectorTransport {
        let base: any ConnectorTransport
        let writes = Mutex<[Data]>([])
        /// What becomes of the next write: it never arrives, and either the app is known to be out of reach or
        /// nobody can tell.
        enum Fate { case arrives, offline, vanished }
        let fate = Mutex(Fate.arrives)

        init(_ base: any ConnectorTransport) { self.base = base }

        func send(_ request: ConnectorRequest) async throws(ConnectorError) -> ConnectorResponse {
            if request.effect == .write {
                let fate = fate.withLock { fate in
                    defer { fate = .arrives }
                    return fate
                }
                if fate == .offline { throw .offline }
                if fate == .vanished { throw .unknownOutcome }
                writes.withLock { $0.append(request.body ?? Data()) }
            }
            return try await base.send(request)
        }
    }

    @MainActor
    private final class Pasteboard: PasteboardClient {
        var changeCount: Int { 0 }
        func string() -> String? { nil }
        func setString(_ string: String) -> Int { 0 }
    }

    @MainActor
    private final class Rig {
        let app: App
        let root: URL
        let library: MeetingsLibrary
        let source: MeetingActionSource
        let recorder: Recorder
        let clock = LintelTestSupport.TestClock()
        let bell = ChangeBell()
        let meeting: Int64
        let me: Int64
        let anna: Int64
        /// Says the quoted line: "To ja" for Anna then changes nothing on the card but who is left out.
        let marek: Int64
        let segment: Int64

        var store: MeetingsStore { library.store! }
        let note = NoteKey(pluginID: "meetings", id: "m-1")

        init(_ app: App, myLabel: String = "Ja") throws {
            self.app = app
            root = FileManager.default.temporaryDirectory.appending(path: "lintel-own-task-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let server: any ConnectorTransport =
                app == .linear ? LinearDemoServer(mode: .ok) : JiraDemoServer(mode: .ok)
            let recorder = Recorder(server)
            self.recorder = recorder
            let network = ConnectorNetwork(
                keychain: InMemoryKeychainClient(), admitted: [app.id], makeTransport: { _ in recorder },
                openBrowser: { _ in false }, signsIn: false)
            let environment = ConnectorEnvironment(
                mail: QAMailComposer(), calendar: QACalendarStore(),
                invitations: InvitationFolder(root: root.appending(path: "invitations")), network: network)
            if app == .linear { LinearDemo.connect(environment) } else { JiraDemo.connect(environment) }
            let connectors = ConnectorHub(
                registry: ConnectorRegistry(environment: environment, includesTrialApps: true))

            let logger = Logger(subsystem: "com.lintelapp.tests", category: "own-task")
            let settings = MeetingsSettings(
                PluginSettings(pluginID: "meetings", store: InMemorySettingsStore()), physicalMemory: 64 << 30)
            let library = MeetingsLibrary(
                directory: root.appending(path: "meetings"), keychain: InMemoryKeychainClient(), settings: settings,
                clock: ContinuousClock(), runsRetentionJob: false, logger: logger)
            self.library = library
            library.open()
            let store = try #require(library.store)
            meeting = try store.insertMeeting(
                uuid: "m-1", startedAt: Date(timeIntervalSince1970: 1000), speechModelID: "m", status: .ready)
            me = try store.insertSpeaker(meetingID: meeting, label: myLabel, isSelf: true, channel: .mic)
            anna = try store.insertSpeaker(
                meetingID: meeting, label: "Anna Testowa", isSelf: false, channel: .system)
            marek = try store.insertSpeaker(
                meetingID: meeting, label: "Marek Testowy", isSelf: false, channel: .system)
            segment = try store.insertSegment(
                meetingID: meeting, channel: .system, startMs: 4200, endMs: 6000, text: "I will file it",
                speakerID: marek)
            let hub = NoteChangeHub()
            let bell = bell
            // The time of the controlled clock: a countdown that ends late by the real one sends nothing
            // (`ActionRuns.lateLimit`), and a busy Mac makes it late.
            let now = clock.date(origin: Date(timeIntervalSince1970: 3000))
            source = MeetingActionSource(
                library: library, settings: settings, connectors: connectors, board: ActionsBoard(), hub: hub,
                retry: { _ in false }, changed: { bell.ring() }, now: now, pasteboard: Pasteboard(),
                runs: ActionRuns(
                    library: library, connectors: connectors, clock: clock, now: now, changed: { bell.ring() },
                    logger: logger))
        }

        func remove() {
            // Whatever outlives the test must hold no open database while the process exits (signal 11).
            library.close()
            try? FileManager.default.removeItem(at: root)
        }

        func person(_ who: Who, myLabel: String) -> ActionPerson {
            switch who {
            case .me: ActionPerson(name: myLabel, speakerID: String(me))
            case .anna: ActionPerson(name: "Anna Testowa", speakerID: String(anna))
            case .unmarked(let name): ActionPerson(name: name)
            }
        }

        /// A task card as Claude's detection stores it.
        func detect(_ people: [ActionPerson]) throws -> ActionKey {
            let claim = try #require(try store.claimDetection(meeting))
            let fields = [
                StoredActionField(id: ActionCardContent.title, type: .text, value: .text("Export drops a row")),
                StoredActionField(
                    id: ActionCardContent.description, type: .longText, value: .longText("Seen twice.")),
                StoredActionField(id: ActionCardContent.assignee, type: .people, value: .people(people)),
            ]
            let action = DetectedAction(
                content: NewActionContent(
                    kind: .task, connector: app.id, title: "Export drops a row", fields: fields,
                    flags: ActionFlags(), readiness: .ready),
                evidence: ActionEvidence(
                    quote: "I will file it", segmentID: segment, speakerID: marek, speakerName: "Marek Testowy",
                    speakerRole: .other),
                taskRef: ActionTaskRef(ordinal: 1, textHash: "hash"))
            let uuids = try #require(
                try store.finishDetection(
                    claim, actions: [action], writer: "cli:claude-code/claude-sonnet-5-5", promptVersion: "p",
                    at: Date(timeIntervalSince1970: 2000)))
            return ActionKey(pluginID: "meetings", id: try #require(uuids.first))
        }

        func card(_ key: ActionKey) async throws -> ActionItem {
            try #require(try await source.actions(for: note).first { $0.key == key })
        }

        /// The click on Approve as the screen makes it.
        func approve(_ card: ActionItem) async throws -> ActionState {
            try await source.approve(card.key, revision: card.revision, shownAccountID: nil)
        }

        /// The countdown runs out and the call ends.
        func send(_ key: ActionKey) async throws -> ActionState {
            #expect(await clock.waitForSleepers(1))
            clock.advance(by: .seconds(6))
            try await bell.wait("the call to end") {
                switch try await card(key).state {
                case .holding, .running: false
                default: true
                }
            }
            return try await card(key).state
        }

        /// The description of the one issue written so far.
        func sent() throws -> String {
            let bodies = recorder.writes.withLock { $0 }
            #expect(bodies.count == 1)
            let body = try JSONSerialization.jsonObject(with: try #require(bodies.last))
            return Self.words(try #require(Self.description(in: body))).joined(separator: "\n")
        }

        private static func description(in value: Any) -> Any? {
            if let object = value as? [String: Any] {
                return object["description"] ?? object.values.lazy.compactMap { description(in: $0) }.first
            }
            return nil
        }

        /// Plain text as it is (Linear), or the text nodes of a document (Jira).
        private static func words(_ value: Any) -> [String] {
            if let text = value as? String { return [text] }
            if let list = value as? [Any] { return list.flatMap { words($0) } }
            guard let node = value as? [String: Any] else { return [] }
            if let text = node["text"] as? String { return [text] }
            return words(node["content"] ?? [Any]())
        }
    }

    /// The words over the person field. The catalog is not compiled here, so these are the English ones.
    private func label(_ card: ActionItem) throws -> String {
        let field = try #require(card.fields.first { $0.id == ActionCardContent.assignee })
        guard case .localized(let resource) = field.label else { return "" }
        return String(localized: resource)
    }

    private func names(_ card: ActionItem) throws -> [String] {
        let field = try #require(card.fields.first { $0.id == ActionCardContent.assignee })
        guard case .people(let people) = field.value else { return [] }
        return people.map(\.name)
    }

    struct Case: Sendable, CustomTestStringConvertible {
        let name: String
        var myLabel = "Ja"
        let people: [Who]
        let label: String
        /// The line about people in the description; `nil` for none.
        let line: String?
        var testDescription: String { name }
    }

    nonisolated static let cases: [Case] = [
        Case(name: "own, Polish label", people: [.me], label: "Person", line: nil),
        Case(name: "own, English label", myLabel: "Me", people: [.me], label: "Person", line: nil),
        Case(name: "own, a name of the user's", myLabel: "Alex Example", people: [.me], label: "Person", line: nil),
        Case(
            name: "another's", people: [.anna], label: "Person (in the description)",
            line: "Person: Anna Testowa"),
        Case(
            name: "the user and another", myLabel: "Alex Example", people: [.me, .anna],
            label: "Person (in the description, without you)", line: "Person: Anna Testowa"),
        Case(
            name: "somebody called Ja who is not the user", myLabel: "Alex Example", people: [.unmarked("Ja")],
            label: "Person (in the description)", line: "Person: Ja"),
        Case(
            name: "somebody called Me beside the user", myLabel: "Ja", people: [.unmarked("Me"), .me],
            label: "Person (in the description, without you)", line: "Person: Me"),
        Case(
            name: "somebody with the user's own name beside the user", myLabel: "Alex Example",
            people: [.me, .unmarked("Alex Example")], label: "Person (in the description, without you)",
            line: "Person: Alex Example"),
    ]

    @Test(arguments: App.allCases, cases)
    func theDescriptionHoldsWhatTheCardSaysItWill(_ app: App, _ it: Case) async throws {
        let rig = try Rig(app, myLabel: it.myLabel)
        defer { rig.remove() }
        let people = it.people.map { rig.person($0, myLabel: it.myLabel) }
        let key = try rig.detect(people)
        let card = try await rig.card(key)
        #expect(try label(card) == it.label)
        // The card says it in the app's own sentence, and with the user left out, in the one for their own task.
        let copy = (app == .linear ? LinearConnector.descriptor : JiraConnector.descriptor).copy
        let sentence = it.label == Self.appLabel ? copy.via : try #require(copy.viaOwnTask)
        #expect(card.viaLine.key == sentence.key && card.viaLine.key != copy.name.key)
        // What is on the card stays on it: the user is shown, and left out of the words only.
        #expect(try names(card) == people.map(\.name))
        #expect(try await rig.approve(card) != card.state)
        guard case .done = try await rig.send(key) else {
            Issue.record("not done")
            return
        }
        let description = try rig.sent()
        #expect(description.contains("Seen twice."))
        let lines = description.split(separator: "\n").map(String.init).filter { $0.hasPrefix("Person: ") }
        #expect(lines == (it.line.map { [$0] } ?? []))
        if it.myLabel == "Alex Example", it.line?.contains(it.myLabel) != true {
            #expect(!description.contains(it.myLabel))
        }
    }

    /// "To ja" for somebody else while the countdown runs: what was approved is what goes, and the card says so.
    @Test(arguments: App.allCases)
    func thisIsMeAfterTheApprovalChangesNothing(_ app: App) async throws {
        let rig = try Rig(app)
        defer { rig.remove() }
        let key = try rig.detect([rig.person(.me, myLabel: "Ja")])
        _ = try await rig.approve(try await rig.card(key))
        try MeetingEdits.markSelf(rig.anna, of: rig.meeting, in: rig.store)
        #expect(try label(try await rig.card(key)) == Self.ownLabel)
        _ = try await rig.send(key)
        #expect(try !rig.sent().contains("Person: "))
    }

    /// Who was the user at the approval goes on being the user on that card, also when that voice is joined to
    /// another one afterwards.
    @Test(arguments: App.allCases)
    func joiningTheUsersVoiceAfterTheApprovalChangesNothing(_ app: App) async throws {
        let rig = try Rig(app)
        defer { rig.remove() }
        let key = try rig.detect([rig.person(.me, myLabel: "Ja")])
        _ = try await rig.approve(try await rig.card(key))
        try MeetingEdits.mergeSpeaker(rig.me, into: rig.anna, of: rig.meeting, in: rig.store)
        #expect(try label(try await rig.card(key)) == Self.ownLabel)
        _ = try await rig.send(key)
        #expect(try label(try await rig.card(key)) == Self.ownLabel)
    }

    /// "To ja" for another person of the card after the approval: the card goes on saying what was approved, the
    /// user left out and the other one in the description, and a second try sends the same.
    @Test(arguments: App.allCases)
    func theSecondTryLeavesOutWhoWasTheUserAtTheApproval(_ app: App) async throws {
        let rig = try Rig(app, myLabel: "Alex Example")
        defer { rig.remove() }
        let key = try rig.detect([rig.person(.me, myLabel: "Alex Example"), rig.person(.anna, myLabel: "")])
        rig.recorder.fate.withLock { $0 = .vanished }
        _ = try await rig.approve(try await rig.card(key))
        _ = try await rig.send(key)
        try MeetingEdits.markSelf(rig.anna, of: rig.meeting, in: rig.store)
        let card = try await rig.card(key)
        #expect(try label(card) == "Person (in the description, without you)")
        _ = try await rig.approve(card)
        let end = try await rig.send(key)
        // Jira creates nothing again until its search has had time to show the first try.
        guard app == .linear else {
            #expect(try label(try await rig.card(key)) == "Person (in the description, without you)")
            return
        }
        guard case .done = end else {
            Issue.record("not done")
            return
        }
        let lines = try rig.sent().split(separator: "\n").map(String.init).filter { $0.hasPrefix("Person: ") }
        #expect(lines == ["Person: Anna Testowa"])
    }

    /// The card was drawn as another person's and "To ja" made it the user's: the old click sends nothing.
    @Test(arguments: App.allCases)
    func thisIsMeBeforeTheClickVoidsIt(_ app: App) async throws {
        let rig = try Rig(app)
        defer { rig.remove() }
        let key = try rig.detect([rig.person(.anna, myLabel: "Ja")])
        let shown = try await rig.card(key)
        #expect(try label(shown) == Self.appLabel)
        try MeetingEdits.markSelf(rig.anna, of: rig.meeting, in: rig.store)
        #expect(try await rig.approve(shown) == .ready)
        #expect(rig.clock.sleeperCount == 0)
        #expect(rig.recorder.writes.withLock { $0.isEmpty })
        #expect(try label(try await rig.card(key)) == Self.ownLabel)
    }

    /// A try that failed: the second one says nothing of the user either.
    @Test(arguments: App.allCases)
    func theSecondTrySaysNothingOfTheUserEither(_ app: App) async throws {
        let rig = try Rig(app)
        defer { rig.remove() }
        let key = try rig.detect([rig.person(.me, myLabel: "Ja")])
        rig.recorder.fate.withLock { $0 = .offline }
        _ = try await rig.approve(try await rig.card(key))
        let first = try await rig.send(key)
        if case .done = first { Issue.record("the lost write was taken for a success") }
        #expect(rig.recorder.writes.withLock { $0.isEmpty })
        let card = try await rig.card(key)
        #expect(try label(card) == Self.ownLabel)
        _ = try await rig.approve(card)
        guard case .done = try await rig.send(key) else {
            Issue.record("not done")
            return
        }
        #expect(try !rig.sent().contains("Person: "))
    }
}
#endif
