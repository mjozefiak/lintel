#if DEBUG
import Foundation
import LintelKit
import LintelTestSupport
import Testing
import os

@testable import LintelApp
@testable import LintelConnectors
@testable import MeetingsPlugin
@testable import NotesPlugin

/// Decision 200, the whole way: a quote that names two people, the real detection, the card of the Actions tab and its
/// one button. Every name and address is invented.
@MainActor
@Suite struct QuotedPeopleOneClickTests {
    /// A card detected from one line of the user in a meeting with Zenobia and Wincenty, open on the Actions tab.
    @MainActor
    final class Rig {
        let root: URL
        let library: MeetingsLibrary
        let source: MeetingActionSource
        let model: ActionsModel
        let meeting: Int64
        var following: Task<Void, Never>?
        var store: MeetingsStore { library.store! }
        let note = NoteKey(pluginID: "meetings", id: "m-1")

        init() throws {
            root = FileManager.default.temporaryDirectory.appending(path: "lintel-quoted-people-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let environment = ConnectorEnvironment(
                mail: NoMail(), calendar: NoCalendar(),
                invitations: InvitationFolder(root: root.appending(path: "invitations")))
            let connectors = ConnectorHub(
                registry: ConnectorRegistry(environment: environment, includesTrialApps: false))
            let logger = Logger(subsystem: "com.lintelapp.tests", category: "quoted-people")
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
            let clock = LintelTestSupport.TestClock()
            let now = clock.date(origin: Date(timeIntervalSince1970: 3000))
            source = MeetingActionSource(
                library: library, settings: settings, connectors: connectors, board: ActionsBoard(),
                hub: NoteChangeHub(), retry: { _ in false }, changed: {}, now: now, pasteboard: NoPasteboard(),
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
            library.close()
            try? FileManager.default.removeItem(at: root)
        }

        func show(_ sentence: String, to: [String]) async throws -> ActionKey {
            var speakers: [MeetingDocument.Speaker] = []
            for (name, isSelf) in [("Zygfryd", true), ("Zenobia", false), ("Wincenty", false)] {
                let id = try store.insertSpeaker(
                    meetingID: meeting, label: name, isSelf: isSelf, channel: isSelf ? .mic : .system)
                speakers.append(.init(id: id, label: name, isSelf: isSelf, channel: isSelf ? .mic : .system))
            }
            let user = speakers[0].id
            let segment = try store.insertSegment(
                meetingID: meeting, channel: .mic, startMs: 4200, endMs: 6000, text: sentence, speakerID: user)
            let document = MeetingDocument(
                id: meeting, uuid: "m-1", startedAt: Date(timeIntervalSince1970: 1_796_806_800), durationMs: 10_000,
                title: "Odbiór", status: .ready, speakerMode: .diarized, audioState: .deleted, notesMarkdown: nil,
                notesStatus: .ok, notesDroppedCount: 0, speakers: speakers,
                segments: [
                    .init(id: segment, channel: .mic, startMs: 4200, endMs: 6000, speakerID: user, text: sentence)
                ])
            let connector = MailDraftConnector.descriptor.id
            let pipeline = ActionsPipeline(
                .init(
                    document: document, selfName: "Zygfryd",
                    targets: [
                        ActionTarget(connectorID: connector, appName: "Mail", content: .native(.mail)).promptTarget
                    ], timeZone: .gmt,
                    guests: [
                        .init(name: "Zenobia", address: "zenobia@firma.example"),
                        .init(name: "Wincenty", address: "wincenty@firma.example"),
                    ]))
            let answer: [String: Any] = [
                "actions": [
                    [
                        "type": "mail", "target": connector.rawValue, "quote": String(sentence.dropLast()),
                        "speaker": "Zygfryd", "promised_by": "Zygfryd", "title": "Protokół z odbioru",
                        "text": "Dzień dobry.", "to": to,
                    ]
                ], "withdrawals": [[String: Any]](),
            ]
            let data = try JSONSerialization.data(withJSONObject: answer)
            let claim = try #require(try store.claimDetection(meeting))
            let actions = try pipeline.detect([.init(text: String(decoding: data, as: UTF8.self))]).actions
            let uuids = try #require(
                try store.finishDetection(
                    claim, actions: actions, writer: "cli:claude-code/claude-sonnet-5-5", promptVersion: "p",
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

        var recipients: [String] {
            get throws {
                guard
                    case .people(let people)? = try card().fields.first(where: { $0.id == ActionCardContent.to })?.value
                else { return [] }
                return people.map(\.name)
            }
        }
    }

    private struct NoMail: MailComposer {
        func open(_ mailto: URL) -> Bool { false }
        func compose(_ message: MailMessage, attachment: URL?) -> Bool { false }
    }

    private struct NoCalendar: CalendarEventStore {
        func access() async -> CalendarAccess { .allowed }
        func requestAccess() async -> Bool { true }
        func add(_ event: CalendarEvent) async throws(CalendarStoreError) -> String? { nil }
    }

    @MainActor
    private final class NoPasteboard: PasteboardClient {
        var changeCount: Int { 0 }
        func string() -> String? { nil }
        func setString(_ string: String) -> Int { 0 }
    }

    /// The writer put one of the two on the mail, or both: one click keeps what is seen and the card is ready.
    @Test(arguments: [["Zenobia"], ["Zenobia", "Wincenty"]])
    func oneClickApprovesWhatIsSeen(to: [String]) async throws {
        let rig = try Rig()
        defer { rig.remove() }
        let key = try await rig.show("Prześlę Zenobii protokół, który spisał Wincenty.", to: to)
        let card = try rig.card()
        #expect(card.state == .needsYou)
        #expect(card.quote?.text == "Prześlę Zenobii protokół, który spisał Wincenty")
        #expect(card.questions.map(\.kind) == [.maybeTwoMatters])
        #expect(card.questions.first?.names == ["Zenobia", "Wincenty"])
        #expect(try rig.recipients == to)

        rig.model.cardHandlers(key).confirmMergedPeople()
        try #require(await waitForObserved("the answer") { rig.model.items.first?.state == .ready })
        #expect(try rig.card().questions.isEmpty)
        #expect(try rig.recipients == to)
    }
}
#endif
