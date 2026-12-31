#if DEBUG
import AppKit
import Foundation
import LintelKit
import LintelTestSupport
import LintelTestWindows
import SwiftUI
import Synchronization
import Testing
import os

@testable import LintelApp
@testable import LintelConnectors
@testable import MeetingsPlugin
@testable import NotesPlugin

/// LIN-144, the whole way with the content hidden: the card's click, the countdown of the Meetings source on one test
/// clock, the toast of the Notes section and what reaches the pretend calendar, mail app and Linear. An approved
/// action goes on while the content is hidden; "Undo" only stops or brings back, so it works then too (decision of
/// 2026-12-26). Every name is invented.
@MainActor
@Suite("Hidden content and a countdown, the whole way (LIN-144)", .serialized, .timeLimit(.minutes(2)))
struct HiddenCountdownWholeWayTests {
    enum App: String, CaseIterable, Sendable {
        /// The mail app of this Mac only takes a draft: it has no countdown.
        case calendar, linear, mail

        nonisolated static let counting: [App] = [.calendar, .linear]

        /// What an approved card writes: the event of a guest also hands its invitation to the mail app as a draft.
        var written: [Int] { self == .calendar ? [1, 1, 0] : [0, 0, 1] }
    }

    enum Hand: CaseIterable, Sendable { case accessibility, mouse }

    /// Words of the cards, none of which may be read or seen while the content is hidden.
    nonisolated static let secrets = [
        "Zanzibar", "Quartz", "bo@secret.example", "Bogumil", "Anna Testowa", "Marek Testowy", "Kestrel",
    ]

    // MARK: - What reaches the apps

    final class Writes: Sendable {
        let calendar = Mutex(0)
        let mail = Mutex(0)
        let linear = Mutex(0)
        /// A write waits here until the latch opens: the card's call is then "under way".
        let held = Mutex<Latch?>(nil)

        var all: [Int] { [calendar.withLock { $0 }, mail.withLock { $0 }, linear.withLock { $0 }] }

        func wait() async {
            if let latch = held.withLock({ $0 }) { _ = await latch.wait() }
        }
    }

    private struct Calendar: CalendarEventStore {
        let writes: Writes
        func access() async -> CalendarAccess { .allowed }
        func requestAccess() async -> Bool { true }
        func add(_ event: CalendarEvent) async throws(CalendarStoreError) -> String? {
            await writes.wait()
            writes.calendar.withLock { $0 += 1 }
            return "made-up-event"
        }
    }

    private struct Mail: MailComposer {
        let writes: Writes
        func open(_ mailto: URL) -> Bool {
            writes.mail.withLock { $0 += 1 }
            return true
        }
        func compose(_ message: MailMessage, attachment: URL?) -> Bool {
            writes.mail.withLock { $0 += 1 }
            return true
        }
    }

    private final class Linear: ConnectorTransport {
        let base = LinearDemoServer(mode: .ok)
        let writes: Writes
        init(_ writes: Writes) { self.writes = writes }

        func send(_ request: ConnectorRequest) async throws(ConnectorError) -> ConnectorResponse {
            if request.effect == .write {
                await writes.wait()
                writes.linear.withLock { $0 += 1 }
            }
            return try await base.send(request)
        }
    }

    // MARK: - The Notes side

    private struct Notes: NoteSource {
        var pluginID: PluginID { "meetings" }
        private var summary: NoteSummary {
            NoteSummary(
                id: NoteKey(pluginID: pluginID, id: "m-1"), kind: .meeting, title: "Zanzibar planning",
                startedAt: Date(timeIntervalSince1970: 1000), state: .ready)
        }
        func list(matching: NormalizedQuery?, after: NoteCursor?, limit: Int) async throws -> NotePage {
            NotePage(items: [summary], total: 1)
        }
        func exists(_ keys: [NoteKey]) async throws -> Set<NoteKey> { Set(keys) }
        func content(for key: NoteKey) async throws -> NoteContent? {
            NoteContent(
                summary: summary,
                layers: [NoteLayer(id: "notes", author: .agent, markdown: "Zanzibar ships.", version: "1")])
        }
        func delete(_ key: NoteKey) async throws {}
        func actions(for key: NoteKey) -> [NoteSourceAction] { [] }
        func makeChanges() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
    }

    private final class Pasteboard: PasteboardClient {
        var changeCount: Int { 0 }
        func string() -> String? { nil }
        func setString(_ string: String) -> Int { 0 }
    }

    /// An element of the window's accessibility tree, read and pressed as VoiceOver does it.
    private struct Element {
        let object: NSObject

        private func ask(_ method: String) -> Any? {
            let selector = NSSelectorFromString(method)
            guard object.responds(to: selector) else { return nil }
            return object.perform(selector)?.takeUnretainedValue()
        }

        var role: String? { ask("accessibilityRole") as? String }
        var names: [String] {
            ["accessibilityLabel", "accessibilityTitle", "accessibilityValue", "accessibilityHelp"]
                .compactMap { ask($0) as? String }.filter { !$0.isEmpty }
        }
        /// In screen coordinates.
        var frame: NSRect { (object as? any NSAccessibilityElementProtocol)?.accessibilityFrame() ?? .zero }

        func press() {
            let selector = NSSelectorFromString("accessibilityPerformPress")
            if object.responds(to: selector) { _ = object.perform(selector) }
        }

        var andBelow: [Element] {
            let children = ask("accessibilityChildren") as? [Any] ?? []
            return [self] + children.compactMap { $0 as? NSObject }.flatMap { Element(object: $0).andBelow }
        }
    }

    // MARK: - The whole

    private final class KeyPanel: OffScreenPanel {
        override var canBecomeKey: Bool { true }
    }

    @MainActor
    private final class Rig {
        let writes = Writes()
        let clock = LintelTestSupport.TestClock()
        let source: MeetingActionSource
        let model: NotesWorkspaceModel
        private let root: URL
        private let library: MeetingsLibrary
        private let host: NSHostingView<NotesSectionView>
        private let window: KeyPanel
        /// What the service fills from the database; the Actions tab is there only for a meeting it knows.
        private let board = ActionsBoard()
        private let speakers: (anna: Int64, marek: Int64, segment: Int64)
        private let meeting: Int64
        let note = NoteKey(pluginID: "meetings", id: "m-1")

        init() throws {
            _ = NSApplication.shared
            let writes = writes
            root = FileManager.default.temporaryDirectory.appending(path: "lintel-hidden-hold-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let linear = Linear(writes)
            let network = ConnectorNetwork(
                keychain: InMemoryKeychainClient(), admitted: [ConnectorID(rawValue: "linear")],
                makeTransport: { _ in linear }, openBrowser: { _ in false }, signsIn: false)
            let environment = ConnectorEnvironment(
                mail: Mail(writes: writes), calendar: Calendar(writes: writes),
                invitations: InvitationFolder(root: root.appending(path: "invitations")), network: network)
            LinearDemo.connect(environment)
            let connectors = ConnectorHub(
                registry: ConnectorRegistry(environment: environment, includesTrialApps: true))

            let logger = Logger(subsystem: "com.lintelapp.tests", category: "hidden-hold")
            let settings = MeetingsSettings(
                PluginSettings(pluginID: "meetings", store: InMemorySettingsStore()), physicalMemory: 64 << 30)
            library = MeetingsLibrary(
                directory: root.appending(path: "meetings"), keychain: InMemoryKeychainClient(), settings: settings,
                clock: ContinuousClock(), runsRetentionJob: false, logger: logger)
            library.open()
            let store = try #require(library.store)
            meeting = try store.insertMeeting(
                uuid: "m-1", startedAt: Date(timeIntervalSince1970: 1000), speechModelID: "m", status: .ready)
            _ = try store.insertSpeaker(meetingID: meeting, label: "Ja", isSelf: true, channel: .mic)
            let anna = try store.insertSpeaker(
                meetingID: meeting, label: "Anna Testowa", isSelf: false, channel: .system)
            let marek = try store.insertSpeaker(
                meetingID: meeting, label: "Marek Testowy", isSelf: false, channel: .system)
            let segment = try store.insertSegment(
                meetingID: meeting, channel: .system, startMs: 4200, endMs: 6000, text: "Kestrel will do it",
                speakerID: marek)
            speakers = (anna, marek, segment)

            // One clock for the countdown and for what the toast says is left of it.
            let now = clock.date(origin: Date(timeIntervalSince1970: 3000))
            // As the plugin wires it: every change is announced, and the screen reads again.
            let hub = NoteChangeHub()
            let changed: @Sendable () -> Void = { hub.notify() }
            let source = MeetingActionSource(
                library: library, settings: settings, connectors: connectors, board: board, hub: hub,
                retry: { _ in false }, changed: changed, now: now, pasteboard: Pasteboard(),
                runs: ActionRuns(
                    library: library, connectors: connectors, clock: clock, now: now, changed: changed,
                    logger: logger))
            self.source = source
            model = NotesWorkspaceModel(
                environment: .init(
                    library: NoteLibrary(
                        sources: { [Notes()] }, overlays: NoOverlays(), detacher: NoOverlays(),
                        budget: .seconds(3600)),
                    pasteboard: Pasteboard(), now: now, clock: clock, actionSources: { [source] }))
            model.animationsDisabled = true

            let size = NSSize(width: 1_100, height: 1_200)
            host = NSHostingView(rootView: NotesSectionView(model: model))
            host.sizingOptions = []
            window = KeyPanel(
                contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size),
                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.setContentSize(size)
        }

        func close() {
            window.contentView = nil
            window.close()
            // A task may let go of the model only while the process exits. A database that is still open is then closed
            // after SQLCipher has shut down, which ends a green run with signal 11.
            library.close()
            try? FileManager.default.removeItem(at: root)
        }

        /// A card as detection stores it, open on the meeting's Actions tab.
        func show(_ kind: LintelKit.ActionKind, _ connector: ConnectorID, _ fields: [StoredActionField]) async throws
            -> ActionKey
        {
            let store = try #require(library.store)
            let claim = try #require(try store.claimDetection(meeting))
            let action = DetectedAction(
                content: NewActionContent(
                    kind: kind, connector: connector, title: "Zanzibar review", fields: fields, flags: ActionFlags(),
                    readiness: .ready),
                evidence: ActionEvidence(
                    quote: "Kestrel will do it", segmentID: speakers.segment, speakerID: speakers.marek,
                    speakerName: "Marek Testowy", speakerRole: .other),
                taskRef: ActionTaskRef(ordinal: 1, textHash: "hash"))
            let uuids = try #require(
                try store.finishDetection(
                    claim, actions: [action], writer: "cli:claude-code/claude-sonnet-5-5", promptVersion: "p",
                    at: Date(timeIntervalSince1970: 2000)))
            let key = ActionKey(pluginID: "meetings", id: try #require(uuids.first))
            board.set(.ready(count: 1), for: "m-1")

            window.showAsKey()
            await model.refresh()
            model.select(row: .live(note))
            await model.loadPreview(.live(note))
            try #require(await pollUntil("the meeting's actions") { self.model.actions.loadedNote == self.note })
            await model.actions.selectTab(true)?.value
            if model.actions.openKey != key { model.actions.toggle(key) }
            // Choosing the tab makes the screen read again, and a read that ends late opens the card a test has just
            // closed. Nothing says when it ended.
            await drain(resting: .milliseconds(100))
            return key
        }

        func card(_ app: App) async throws -> ActionKey {
            let title = StoredActionField(id: ActionCardContent.title, type: .text, value: .text("Zanzibar review"))
            switch app {
            case .calendar:
                let start = Date(timeIntervalSince1970: 90_000)
                return try await show(
                    .event, ConnectorID(rawValue: "calendar.mac"),
                    [
                        title,
                        StoredActionField(
                            id: ActionCardContent.when, type: .timeRange,
                            value: .timeRange(ActionTimeRange(start: start, end: start.addingTimeInterval(1800)))),
                        StoredActionField(
                            id: ActionCardContent.guests, type: .people,
                            value: .people([ActionPerson(name: "Bogumil", address: "bo@secret.example")])),
                    ])
            case .linear:
                return try await show(
                    .task, ConnectorID(rawValue: "linear"),
                    [
                        title,
                        StoredActionField(
                            id: ActionCardContent.description, type: .longText, value: .longText("Quartz detail.")),
                        StoredActionField(
                            id: ActionCardContent.assignee, type: .people,
                            value: .people([ActionPerson(name: "Anna Testowa", speakerID: String(speakers.anna))])),
                    ])
            case .mail:
                return try await show(
                    .mail, ConnectorID(rawValue: "mail.draft"),
                    [
                        StoredActionField(
                            id: ActionCardContent.to, type: .people,
                            value: .people([ActionPerson(name: "Bogumil", address: "bo@secret.example")])),
                        StoredActionField(id: ActionCardContent.subject, type: .text, value: .text("Zanzibar offer")),
                        StoredActionField(
                            id: ActionCardContent.body, type: .longText, value: .longText("Quartz terms.")),
                    ])
            }
        }

        func state(_ key: ActionKey) async throws -> ActionState {
            try #require(try await source.actions(for: note).first { $0.key == key }).state
        }

        // MARK: The screen

        /// This rig reads and writes a real database off the main actor, and turns alone can all pass while one of
        /// those is still running. So it gives them real time first, then draws.
        func drain(resting rest: Duration = .milliseconds(15)) async {
            try? await Task.sleep(for: rest)
            await takeTurns {
                host.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
            }
        }

        var elements: [Element] {
            // SwiftUI builds its accessibility tree only while an assistive client asks for it, and other tests turn
            // the asking off again when they end.
            _ = NSApplication.shared.perform(
                NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true as NSNumber,
                with: "AXEnhancedUserInterface" as NSString)
            host.layoutSubtreeIfNeeded()
            return Element(object: host).andBelow
        }

        /// Everything VoiceOver can read in the window, and what the toast says as it appears.
        var said: [String] {
            var said = elements.flatMap(\.names)
            if let toast = model.actions.toastContent {
                said.append(toast.canUndo ? ActionStrings.holdAnnounce(toast.text) : toast.text)
            }
            return said
        }

        /// Clicks the card's primary button and waits for the countdown to be on screen.
        func approve(_ key: ActionKey) async throws {
            await model.actions.approveOpenCard()?.value
            guard case .holding = try await state(key) else {
                Issue.record("the card is not counting down")
                return
            }
            try #require(await pollUntil("the toast with Undo") { self.model.actions.toastContent?.canUndo == true })
            await drain()
        }

        func hide() async {
            model.hidesContent = true
            _ = await pollUntil("the cards drawn hidden") {
                host.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                return !elements.flatMap(\.names).contains { $0.contains("Zanzibar") }
            }
            await drain()
        }

        func button(_ name: String) async throws -> Element {
            var found: Element?
            _ = await pollUntil("the button \(name)") {
                found = elements.first { $0.role == "AXButton" && $0.names.contains(name) }
                return found != nil
            }
            return try #require(found)
        }

        func undoButton() async throws -> Element { try await button(ActionStrings.buttonUndo) }

        func press(_ button: Element, _ hand: Hand) async {
            switch hand {
            case .accessibility:
                button.press()
            case .mouse:
                // A click where the button is drawn: what is over it takes the click.
                await SharedMouse.hold {
                    window.takeKey()
                    let point = window.convertPoint(
                        fromScreen: NSPoint(x: button.frame.midX, y: button.frame.midY))
                    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                        if let event = NSEvent.mouseEvent(
                            with: type, location: point, modifierFlags: [],
                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                            context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
                        {
                            window.sendEvent(event)
                        }
                        await drain()
                    }
                }
            }
            await drain()
        }

        /// Far past every countdown, second by second first: a countdown that is found over more than two seconds
        /// late sends nothing (`ActionRuns.lateLimit`), so one jump would write nothing whatever "Undo" did.
        func waitLong() async {
            await drain()
            for _ in 0..<10 {
                clock.advance(by: .seconds(1))
                await drain()
            }
            clock.advance(by: .seconds(120))
            await drain()
        }
    }

    /// Before the content is hidden the card is there to read, its words and its people too: what is looked for
    /// later can be found.
    private static func expectReadable(_ rig: Rig, _ app: App) {
        let expected =
            switch app {
            case .calendar: ["Zanzibar review", "Bogumil", "Kestrel"]
            case .linear: ["Zanzibar review", "Quartz", "Anna Testowa", "Kestrel"]
            case .mail: ["Zanzibar offer", "Quartz", "Bogumil", "Kestrel"]
            }
        let said = rig.said
        for word in expected {
            #expect(said.contains { $0.localizedCaseInsensitiveContains(word) }, "\(word) is not read: \(said)")
        }
    }

    /// Nothing of the card is read while hidden, and the toast is read or gone as `toast` says.
    private static func expectNoSecrets(_ rig: Rig, _ when: String, toast: Bool) {
        let said = rig.said
        let shown = rig.model.actions.toastContent
        #expect((shown != nil) == toast, "\(when): the toast is \(String(describing: shown))")
        if let shown {
            let read = rig.elements.flatMap(\.names)
            #expect(read.contains { $0.contains(shown.text) }, "\(when): the toast is not read: \(read)")
        }
        for secret in secrets {
            #expect(!said.contains { $0.localizedCaseInsensitiveContains(secret) }, "\(when): \(secret) in \(said)")
        }
    }

    // MARK: - Tests

    @Test(
        "Undo of the toast, with the content hidden, stops the countdown: nothing is written",
        arguments: App.counting, Hand.allCases)
    func undo(app: App, hand: Hand) async throws {
        let rig = try Rig()
        defer { rig.close() }
        let key = try await rig.card(app)
        Self.expectReadable(rig, app)
        try await rig.approve(key)
        await rig.hide()
        await rig.press(try await rig.undoButton(), hand)
        #expect(await pollUntil("the card back") { (try? await rig.state(key)) == .ready })
        await rig.waitLong()
        #expect(rig.writes.all == [0, 0, 0])
        #expect(try await rig.state(key) == .ready)

        // The control: the same wait without "Undo" writes once, so the zero above is the button's doing.
        let left = try Rig()
        defer { left.close() }
        try await left.approve(try await left.card(app))
        await left.hide()
        await left.waitLong()
        #expect(left.writes.all == app.written)
    }

    @Test(
        "an approved action goes on while the content is hidden and is written exactly once", arguments: App.counting)
    func goesOn(app: App) async throws {
        let rig = try Rig()
        defer { rig.close() }
        let key = try await rig.card(app)
        Self.expectReadable(rig, app)
        try await rig.approve(key)
        await rig.hide()
        Self.expectNoSecrets(rig, "counting", toast: true)

        // The call is held, so the toast is seen while it is under way.
        let latch = Latch()
        rig.writes.held.withLock { $0 = latch }
        #expect(await rig.clock.waitForSleepers(1))
        rig.clock.advance(by: .seconds(6))
        #expect(await pollUntil("the call under way") { (try? await rig.state(key)) == .running })
        await rig.drain()
        Self.expectNoSecrets(rig, "under way", toast: true)
        latch.open()

        #expect(
            await pollUntil("the call to end") {
                if case .done = try? await rig.state(key) { true } else { false }
            })
        await rig.drain()
        // Only an event says in the toast that it was made; a task's toast goes.
        Self.expectNoSecrets(rig, "done", toast: app == .calendar)
        await rig.waitLong()
        #expect(rig.writes.all == app.written)
    }

    @Test(
        "Undo of the toast brings a dismissed card back while the content is hidden, and writes nothing",
        arguments: App.allCases, Hand.allCases)
    func restore(app: App, hand: Hand) async throws {
        let rig = try Rig()
        defer { rig.close() }
        let key = try await rig.card(app)
        Self.expectReadable(rig, app)
        await rig.model.actions.dismissOpenCard()?.value
        #expect(try await rig.state(key) == .dismissed)
        try #require(await pollUntil("the toast with Undo") { rig.model.actions.toastContent?.canUndo == true })
        await rig.drain()
        await rig.hide()
        Self.expectNoSecrets(rig, "dismissed", toast: true)
        await rig.press(try await rig.undoButton(), hand)
        #expect(await pollUntil("the card back") { (try? await rig.state(key)) == .ready })
        await rig.waitLong()
        #expect(rig.writes.all == [0, 0, 0])
    }

    @Test(
        "Dismiss on a closed card writes nothing, also long after, and nothing with its Undo",
        arguments: App.allCases, Hand.allCases)
    func dismissClosed(app: App, hand: Hand) async throws {
        let rig = try Rig()
        defer { rig.close() }
        let key = try await rig.card(app)
        // A closed row is named by the card's heading: a mail's subject.
        let heading = app == .mail ? "Zanzibar offer" : "Zanzibar review"
        rig.model.actions.toggle(key)
        await rig.drain()
        await rig.press(try await rig.button("\(ActionStrings.buttonDismiss), \(heading)"), hand)
        #expect(await pollUntil("the card dismissed") { (try? await rig.state(key)) == .dismissed })
        await rig.waitLong()
        #expect(rig.writes.all == [0, 0, 0])
        #expect(try await rig.state(key) == .dismissed)

        await rig.press(try await rig.button("\(ActionStrings.buttonUndo), \(heading)"), hand)
        #expect(await pollUntil("the card back") { (try? await rig.state(key)) == .ready })
        await rig.waitLong()
        #expect(rig.writes.all == [0, 0, 0])
        #expect(rig.model.actions.openKey == nil, "closed, as it was")
    }

    @Test("a mail's draft, opened before the content is hidden, leaves nothing of the mail to read")
    func mailDraft() async throws {
        let rig = try Rig()
        defer { rig.close() }
        let key = try await rig.card(.mail)
        Self.expectReadable(rig, .mail)
        await rig.model.actions.approveOpenCard()?.value
        #expect(rig.writes.all == [0, 1, 0], "the draft goes to the mail app at the click, with no countdown")
        #expect(rig.model.actions.toastContent?.canUndo != true)
        await rig.hide()
        Self.expectNoSecrets(rig, "the draft opened", toast: false)
        await rig.waitLong()
        #expect(rig.writes.all == [0, 1, 0])
    }
}
#endif
