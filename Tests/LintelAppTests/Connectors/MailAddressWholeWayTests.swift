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
@testable import NotesPlugin

/// Question 148, the whole way: a detected card, the address typed in the box by one person on the card of the
/// Actions tab, the click, and what the mail app and the calendar are handed. Every name and address is invented.
@MainActor
@Suite struct MailAddressWholeWayTests {
    private static let anna = ActionPerson(name: "Anna Testowa")
    private static let marek = ActionPerson(name: "Marek Testowy")

    /// What the mail app and the calendar were handed.
    private final class Handed: Sendable {
        let links = Mutex<[URL]>([])
        let messages = Mutex<[MailMessage]>([])
        let events = Mutex<[CalendarEvent]>([])
        /// Rung when the mail app gets a message with a file: the invitation.
        let composed = ChangeBell()
    }

    private struct Mail: MailComposer {
        let handed: Handed
        func open(_ mailto: URL) -> Bool {
            handed.links.withLock { $0.append(mailto) }
            return true
        }
        func compose(_ message: MailMessage, attachment: URL?) -> Bool {
            handed.messages.withLock { $0.append(message) }
            handed.composed.ring()
            return true
        }
    }

    private struct Calendar: CalendarEventStore {
        let handed: Handed
        func access() async -> CalendarAccess { .allowed }
        func requestAccess() async -> Bool { true }
        func add(_ event: CalendarEvent) async throws(CalendarStoreError) -> String? {
            handed.events.withLock { $0.append(event) }
            return "made-up-event"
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
        let root: URL
        let library: MeetingsLibrary
        let source: MeetingActionSource
        let model: ActionsModel
        let handed = Handed()
        /// The pretend Google of the run with a connected account.
        var google: GoogleDemoServer?
        /// The countdowns of the source alone sleep on this one; the screen's timers have a clock of their own.
        let clock = LintelTestSupport.TestClock()
        let meeting: Int64
        let segment: Int64
        let speaker: Int64
        var following: Task<Void, Never>?

        var store: MeetingsStore { library.store! }
        let note = NoteKey(pluginID: "meetings", id: "m-1")

        init(connected: Bool = false) throws {
            root = FileManager.default.temporaryDirectory.appending(path: "lintel-mail-address-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let connectors: ConnectorHub
            if connected {
                let options = try #require(
                    try QAOptions.parse(["Lintel", "--qa-data-root", root.path, "--qa-google"]))
                connectors = QAConnectorHub.make(dataRoot: root, google: options.google)
                let environment = try #require(connectors.registry.environment)
                let transport = environment.transport(for: GoogleConnector.descriptor) as? LockedTransport
                google = try #require(transport?.base as? GoogleDemoServer)
            } else {
                let environment = ConnectorEnvironment(
                    mail: Mail(handed: handed), calendar: Calendar(handed: handed),
                    invitations: InvitationFolder(root: root.appending(path: "invitations")))
                connectors = ConnectorHub(
                    registry: ConnectorRegistry(environment: environment, includesTrialApps: false))
            }

            let logger = Logger(subsystem: "com.lintelapp.tests", category: "mail-address")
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
            speaker = try store.insertSpeaker(meetingID: meeting, label: "Ja", isSelf: true, channel: .mic)
            segment = try store.insertSegment(
                meetingID: meeting, channel: .mic, startMs: 4200, endMs: 6000, text: "I will send it",
                speakerID: speaker)
            let now = clock.date(origin: Date(timeIntervalSince1970: 3000))
            source = MeetingActionSource(
                library: library, settings: settings, connectors: connectors, board: ActionsBoard(),
                hub: NoteChangeHub(), retry: { _ in false }, changed: {}, now: now, pasteboard: Pasteboard(),
                runs: ActionRuns(
                    library: library, connectors: connectors, clock: clock, now: now, changed: {}, logger: logger))
            let source = source
            let screen = LintelTestSupport.TestClock()
            var ports = ActionsModel.Ports(sources: { [source] }, clock: screen, now: screen.date())
            ports.connectors = connectors
            model = ActionsModel(ports: ports)
        }

        func remove() {
            following?.cancel()
            // Whatever outlives the test must hold no open database while the process exits (signal 11).
            library.close()
            try? FileManager.default.removeItem(at: root)
        }

        /// A card as Claude's detection stores it, on screen and open on the Actions tab.
        func show(_ kind: LintelKit.ActionKind, in connector: ConnectorID, people: [ActionPerson]) async throws
            -> ActionKey
        {
            let claim = try #require(try store.claimDetection(meeting))
            var fields: [StoredActionField]
            if kind == .mail {
                fields = [
                    StoredActionField(id: ActionCardContent.to, type: .people, value: .people(people)),
                    StoredActionField(id: ActionCardContent.subject, type: .text, value: .text("Recap")),
                    StoredActionField(id: ActionCardContent.body, type: .longText, value: .longText("Hello.")),
                ]
            } else {
                let start = Date(timeIntervalSince1970: 1_800_000_000)
                fields = [
                    StoredActionField(id: ActionCardContent.title, type: .text, value: .text("Review")),
                    StoredActionField(
                        id: ActionCardContent.when, type: .timeRange,
                        value: .timeRange(ActionTimeRange(start: start, end: start + 1800))),
                    StoredActionField(id: ActionCardContent.guests, type: .people, value: .people(people)),
                    StoredActionField(
                        id: ActionCardContent.description, type: .longText, value: .longText("Agenda.")),
                ]
            }
            let action = DetectedAction(
                content: NewActionContent(
                    kind: kind, connector: connector, title: "Recap", fields: fields, flags: ActionFlags(),
                    readiness: .ready),
                evidence: ActionEvidence(
                    quote: "I will send it", segmentID: segment, speakerID: speaker, speakerName: "Ja",
                    speakerRole: .self),
                taskRef: ActionTaskRef(ordinal: 1, textHash: "hash"))
            let uuids = try #require(
                try store.finishDetection(
                    claim, actions: [action], writer: "cli:claude-code/claude-sonnet-5-5", promptVersion: "p",
                    at: Date(timeIntervalSince1970: 2000)))
            let key = ActionKey(pluginID: "meetings", id: try #require(uuids.first))
            let model = model
            let note = note
            following = Task { await model.follow(note) }
            try #require(await waitForObserved("the card on screen") { model.loadedNote == note })
            await model.selectTab(true)?.value
            try #require(model.openKey == key)
            return key
        }

        func card() throws -> ActionItem { try #require(model.items.first) }

        func field(_ id: ActionFieldID) throws -> ActionField {
            try #require(try card().fields.first { $0.id == id })
        }

        /// Text typed in the box by the person at `index`, without Return.
        func type(_ address: String, at index: Int, of field: ActionFieldID) throws {
            guard case .people(let people) = try self.field(field).value else {
                Issue.record("no people")
                return
            }
            let slot = ActionPersonSlot(index: index, person: people[index])
            let handlers = model.cardHandlers(try card().key)
            handlers.aimEntry(field, slot)
            handlers.typeAddress(field, slot, address)
        }

        /// A click on the card's button, and whatever it saved or started.
        func click() async throws {
            let key = try card().key
            await model.approveOpenCard()?.value
            try #require(await waitForObserved("the save") { model.content.contexts[key]?.awaitsSave != true })
        }

        /// The countdown of a click on an event runs out, and the invitation is opened.
        func countDown() async throws {
            try #require(await clock.waitForSleepers(1))
            clock.advance(by: .seconds(6))
            let handed = handed
            try #require(
                await handed.composed.wait("the invitation") { !handed.messages.withLock { $0 }.isEmpty })
        }

        var recipients: [String] {
            handed.links.withLock { $0 }.map { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.path ?? "?" }
        }
    }

    @Test("the draft goes to the second person, whose address was typed, while the first has none")
    func secondPersonOnly() async throws {
        let rig = try Rig()
        defer { rig.remove() }
        _ = try await rig.show(.mail, in: MailDraftConnector.descriptor.id, people: [Self.anna, Self.marek])
        try rig.type("marek@example.com", at: 1, of: ActionCardContent.to)
        // The click that finds it in the box puts it on the card and opens nothing.
        try await rig.click()
        #expect(rig.handed.links.withLock { $0 }.isEmpty)
        try await rig.click()
        #expect(rig.recipients == ["marek@example.com"])
        #expect(rig.handed.messages.withLock { $0 }.isEmpty)
    }

    @Test("a cleared address does not reach the draft")
    func clearedFromTheDraft() async throws {
        let rig = try Rig()
        defer { rig.remove() }
        let addressed = ActionPerson(name: "Anna Testowa", address: "anna@example.com")
        _ = try await rig.show(.mail, in: MailDraftConnector.descriptor.id, people: [addressed])
        try rig.type("", at: 0, of: ActionCardContent.to)
        try await rig.click()
        #expect(rig.handed.links.withLock { $0 }.isEmpty)
        try await rig.click()
        #expect(rig.recipients == [""])
    }

    @Test("with a connected account a cleared address makes the card ask, and nothing is sent to the old one")
    func clearedWithAnAccount() async throws {
        let rig = try Rig(connected: true)
        defer { rig.remove() }
        let addressed = ActionPerson(name: "Anna Testowa", address: GoogleDemo.account)
        _ = try await rig.show(.mail, in: GoogleConnector.descriptor.id, people: [addressed])
        #expect(try rig.card().state == .ready)
        try rig.type("", at: 0, of: ActionCardContent.to)
        try await rig.click()
        let card = try rig.card()
        #expect(card.state == .needsYou)
        #expect(card.questions.contains { $0.kind == .missingAddress && $0.field == ActionCardContent.to })
        try await rig.click()
        rig.clock.advance(by: .seconds(60))
        #expect(try #require(rig.google).state.withLock { $0.mails } == 0)
    }

    @Test("an event of this Mac: the names in the description are the field's, and the invitation goes to who has one")
    func invitation() async throws {
        let rig = try Rig()
        defer { rig.remove() }
        _ = try await rig.show(.event, in: CalendarOnThisMacConnector.descriptor.id, people: [Self.anna, Self.marek])
        try rig.type("marek@example.com", at: 1, of: ActionCardContent.guests)
        try await rig.click()
        #expect(rig.handed.events.withLock { $0 }.isEmpty)
        let names = ["Anna Testowa", "Marek Testowy"]
        // The sentences about the description take the same people the field shows, also after the address.
        let line = try #require(try rig.card().guestsInDescription)
        #expect(names.allSatisfy { line.names.contains($0) })
        #expect(line.isEveryone)
        try await rig.click()
        try await rig.countDown()
        let details = try #require(rig.handed.events.withLock { $0 }.first?.details)
        #expect(details.contains(line.line))
        #expect(rig.handed.messages.withLock { $0 }.map(\.to) == [["marek@example.com"]])
    }

    @Test("a cleared address does not reach the invitation")
    func clearedFromTheInvitation() async throws {
        let rig = try Rig()
        defer { rig.remove() }
        let addressed = ActionPerson(name: "Anna Testowa", address: "anna@example.com")
        let other = ActionPerson(name: "Marek Testowy", address: "marek@example.com")
        _ = try await rig.show(.event, in: CalendarOnThisMacConnector.descriptor.id, people: [addressed, other])
        try rig.type("", at: 0, of: ActionCardContent.guests)
        try await rig.click()
        try await rig.click()
        try await rig.countDown()
        #expect(rig.handed.messages.withLock { $0 }.map(\.to) == [["marek@example.com"]])
    }
}
#endif
