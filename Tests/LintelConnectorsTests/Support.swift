import Foundation
import LintelKit
import LintelTestSupport
import Synchronization
import Testing

@testable import LintelConnectors

/// A mail app that only remembers what it was asked to open.
final class FakeMailComposer: MailComposer {
    enum Call: Equatable {
        case link(URL)
        case message(MailMessage, attachment: URL?)
    }

    var calls: [Call] = []
    var opens = true

    nonisolated init() {}

    func open(_ mailto: URL) -> Bool {
        calls.append(.link(mailto))
        return opens
    }

    func compose(_ message: MailMessage, attachment: URL?) -> Bool {
        calls.append(.message(message, attachment: attachment))
        return opens
    }
}

/// A calendar whose user answers `answer` when macOS asks.
final class FakeCalendarStore: CalendarEventStore {
    struct State {
        var access: CalendarAccess
        var requests = 0
        var added: [CalendarEvent] = []
    }

    private let state: Mutex<State>
    private let answer: Bool
    private let failure: CalendarStoreError?
    /// Closed while the user has not answered the question of a `held` store.
    let answered = Latch()

    init(_ access: CalendarAccess, answer: Bool = true, failure: CalendarStoreError? = nil, held: Bool = false) {
        state = Mutex(State(access: access))
        self.answer = answer
        self.failure = failure
        if !held { answered.open() }
    }

    var requests: Int { state.withLock { $0.requests } }
    var added: [CalendarEvent] { state.withLock { $0.added } }

    /// What macOS says from now on, without a question.
    func set(_ access: CalendarAccess) { state.withLock { $0.access = access } }

    func access() async -> CalendarAccess { state.withLock { $0.access } }

    func requestAccess() async -> Bool {
        state.withLock { $0.requests += 1 }
        await answered.wait()
        state.withLock { $0.access = answer ? .allowed : .denied }
        return answer
    }

    func add(_ event: CalendarEvent) async throws(CalendarStoreError) -> String? {
        if let failure { throw failure }
        state.withLock { $0.added.append(event) }
        return "event-1"
    }
}

/// A folder of its own, removed when the test ends.
final class TemporaryFolder: Sendable {
    let url = FileManager.default.temporaryDirectory.appending(
        path: "lintel-connectors-tests-\(UUID().uuidString)", directoryHint: .isDirectory)

    deinit { try? FileManager.default.removeItem(at: url) }
}

let completion = Date(timeIntervalSince1970: 1_795_512_600)

func environment(
    mail: FakeMailComposer = FakeMailComposer(), calendar: FakeCalendarStore = FakeCalendarStore(.allowed),
    invitations: URL = URL(filePath: "/nonexistent/lintel"), clock: TestClock = TestClock()
) -> ConnectorEnvironment {
    ConnectorEnvironment(
        mail: mail, calendar: calendar, invitations: InvitationFolder(root: invitations, clock: clock),
        now: { completion })
}

func mailDraft(
    to: [ActionPerson] = [ActionPerson(name: "Ingrid", address: "ingrid@nordlys.example")], cc: [ActionPerson] = [],
    subject: String = "Recap", body: String = "Hi Ingrid"
) -> ActionDraft {
    ActionDraft(
        kind: .mail, connectorID: MailDraftConnector.descriptor.id, target: .native(.mail),
        values: [
            .init(id: .to, value: .people(to)), .init(id: .cc, value: .people(cc)),
            .init(id: .subject, value: .text(subject)), .init(id: .body, value: .longText(body)),
        ])
}

let start = Date(timeIntervalSince1970: 1_799_744_400)  // 2027-01-12 09:00 UTC

func eventDraft(
    title: String = "Kick-off", when: ActionValue = .timeRange(.init(start: start, end: start + 3600)),
    guests: [ActionPerson] = [], details: String = "Plan"
) -> ActionDraft {
    ActionDraft(
        kind: .event, connectorID: CalendarOnThisMacConnector.descriptor.id, target: .native(.event),
        values: [
            .init(id: .title, value: .text(title)), .init(id: .when, value: when),
            .init(id: .guests, value: .people(guests)), .init(id: .details, value: .longText(details)),
        ])
}

/// The error `execute` throws; `nil` when it succeeds.
func failure(of draft: ActionDraft, in connector: some Connector) async -> ConnectorError? {
    do {
        _ = try await connector.execute(draft)
        return nil
    } catch {
        return error
    }
}

extension Connector {
    /// A click whose card turned nothing on and stores no checkpoint.
    func execute(_ draft: ActionDraft) async throws(ConnectorError) -> ConnectorReceipt {
        try await execute(draft, context: ActionExecutionContext())
    }
}
