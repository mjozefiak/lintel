import AppKit
import Foundation
import LintelKit
import LintelTestSupport
import SwiftUI
import Synchronization
import Testing

@testable import NotesPlugin

/// Actions in a script: cards, a store that cannot be read, a change signal. Every method that changes an action or
/// hands it over records an issue: Start only reads, and asks for a draft only in a test that allows it.
final class ScriptedStartActions: ActionSource {
    struct Failure: Error {}

    /// What an allowed `openAsDraft` does with a card that is still the one that was drawn.
    enum Draft: Sendable {
        /// Opens it, like Meetings: the card is done and the change is signalled before the answer comes.
        case opens
        /// The card goes to this state, and the answer is that state.
        case moves(ActionState)
        /// Answers this state and changes nothing.
        case answers(ActionState)
        case fails
    }

    struct DraftCall: Equatable {
        var key: ActionKey
        var revision: String
        var account: String?
    }

    private struct State {
        var items: [ActionItem]
        var fails = false
        var looks = true
        var changed: [String] = []
        var pages = 0
        var continuations: [AsyncStream<Void>.Continuation] = []
        var draft: Draft?
        /// Keeps the answer back until it is opened.
        var hold: Latch?
        var drafts: [DraftCall] = []
    }

    let pluginID: PluginID = "meetings"
    let detectorName = "This Mac"
    private let state: Mutex<State>
    /// Counts the calls of an allowed `openAsDraft`, after what the call changed.
    let draftAsked = LintelTestSupport.CountLatch()
    /// Counts the calls of `inbox`.
    let inboxAsked = LintelTestSupport.CountLatch()

    init(_ items: [ActionItem] = [], looks: Bool = true, fails: Bool = false) {
        state = Mutex(State(items: items, fails: fails, looks: looks))
    }

    var looksForActions: Bool { state.withLock { $0.looks } }
    var pages: Int { state.withLock { $0.pages } }
    /// The changing methods that were called.
    var changed: [String] { state.withLock { $0.changed } }
    var drafts: [DraftCall] { state.withLock { $0.drafts } }

    func allowDrafts(_ draft: Draft, holding latch: Latch? = nil) {
        state.withLock {
            $0.draft = draft
            $0.hold = latch
        }
    }

    func set(_ items: [ActionItem]? = nil, fails: Bool? = nil) {
        state.withLock {
            if let items { $0.items = items }
            if let fails { $0.fails = fails }
        }
    }

    func signalChange() {
        for continuation in state.withLock({ $0.continuations }) { continuation.yield() }
    }

    private func items() throws -> [ActionItem] {
        let (items, fails) = state.withLock { ($0.items, $0.fails) }
        if fails { throw Failure() }
        return items
    }

    func actions(for note: NoteKey) async throws -> [ActionItem] {
        try items().filter { $0.noteKey == note }
    }

    func inbox(after: ActionKey?, limit: Int) async throws -> [ActionItem] {
        state.withLock { $0.pages += 1 }
        inboxAsked.increment()
        let items = try items()
        let start = after.flatMap { key in items.firstIndex { $0.key == key }.map { $0 + 1 } } ?? 0
        return Array(items.dropFirst(start).prefix(limit))
    }

    /// Like Meetings over a store that is closed or locked: a count cannot say that it could not be read.
    func waitingCount() async -> Int {
        state.withLock { $0.fails ? 0 : $0.items.filter(StartActions.waits).count }
    }

    func changes() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
        state.withLock { $0.continuations.append(continuation) }
        return stream
    }

    func detectionStatus(for note: NoteKey) -> ActionDetectionStatus { .none }

    private func change(_ method: String) throws {
        state.withLock { $0.changed.append(method) }
        Issue.record("Start called \(method)")
        throw Failure()
    }

    func edit(_ key: ActionKey, field: ActionFieldID, value: ActionValue) async throws -> ActionItem {
        try change("edit")
        throw Failure()
    }
    func chooseOwner(_ key: ActionKey, _ candidateID: String) async throws -> ActionItem {
        try change("chooseOwner")
        throw Failure()
    }
    func chooseAccount(_ key: ActionKey, _ accountID: String) async throws -> ActionItem {
        try change("chooseAccount")
        throw Failure()
    }
    func choices(_ key: ActionKey, field: ActionFieldID, query: String) async throws -> [ActionChoice] {
        try change("choices")
        return []
    }
    func approve(_ key: ActionKey, revision: String, shownAccountID: String?) async throws -> ActionState {
        try change("approve")
        return .ready
    }
    func undo(_ key: ActionKey) async throws { try change("undo") }
    func dismiss(_ key: ActionKey) async throws { try change("dismiss") }
    func restore(_ key: ActionKey) async throws { try change("restore") }
    func confirmPromise(_ key: ActionKey) async throws -> ActionItem {
        try change("confirmPromise")
        throw Failure()
    }
    func openAsDraft(_ key: ActionKey, revision: String, shownAccountID: String?) async throws -> ActionState {
        guard let script = state.withLock({ $0.draft }) else {
            try change("openAsDraft")
            return .ready
        }
        let (result, hold) = state.withLock { state -> (Result<ActionState, Failure>, Latch?) in
            state.drafts.append(DraftCall(key: key, revision: revision, account: shownAccountID))
            guard let index = state.items.firstIndex(where: { $0.key == key }) else {
                return (.failure(Failure()), state.hold)
            }
            // A click on a card that has moved on opens nothing.
            guard state.items[index].revision == revision else {
                return (.success(state.items[index].state), state.hold)
            }
            switch script {
            case .opens:
                state.items[index].state = StartActionFixtures.draftOpened
                return (.success(state.items[index].state), state.hold)
            case .moves(let next):
                state.items[index].state = next
                return (.success(next), state.hold)
            case .answers(let answer): return (.success(answer), state.hold)
            case .fails: return (.failure(Failure()), state.hold)
            }
        }
        if case .opens = script { signalChange() }
        draftAsked.increment()
        await hold?.wait()
        return try result.get()
    }
    func copyText(_ key: ActionKey) async throws { try change("copyText") }
    func sendToAutomation(_ key: ActionKey, webhook: String, revision: String) async throws -> ActionState {
        try change("sendToAutomation")
        return .ready
    }
    func crmLogCard(for note: NoteKey, connector: ConnectorID) async throws -> ActionItem {
        try change("crmLogCard")
        throw Failure()
    }
    func markSeen(_ note: NoteKey) async { try? change("markSeen") }
    func retryDetection(for note: NoteKey) async throws { try change("retryDetection") }
}

enum StartActionFixtures {
    /// A mail a Gmail account could send, so its card of Start has "Review…" only.
    static func item(
        _ id: String, meeting: String = "a", state: ActionState = .ready, title: String? = nil,
        recipient: String = "Sigrid"
    ) -> ActionItem {
        var item = ActionItem(
            key: ActionKey(pluginID: "meetings", id: id), noteKey: Fixtures.key("meetings", meeting), kind: .mail,
            connectorID: ConnectorID(rawValue: "google"), title: title ?? id, quote: ActionQuote(text: "quote"),
            speaker: ActionSpeaker(name: "You", role: .`self`),
            fields: [
                ActionField(
                    id: ActionFieldID(rawValue: "to"), label: .verbatim("To"), type: .people,
                    value: .people([ActionPerson(name: recipient)]))
            ],
            layout: .native(.mail), viaLine: "", revision: "1", state: state, createdAt: StartFixtures.now)
        item.accountChoices = [
            ActionAccount(
                id: "a", connectorID: ConnectorID(rawValue: "google"), appName: "Gmail", address: "me@example.com")
        ]
        return item
    }

    static let sigrid = ActionPerson(name: "Sigrid", address: "sigrid@example.com")

    /// A mail that can only be a draft, so Start offers to open it.
    static func mail(
        _ id: String, meeting: String = "a", to: [ActionPerson] = [StartActionFixtures.sigrid],
        cc: [ActionPerson]? = nil,
        state: ActionState = .ready, revision: String = "1", kind: ActionKind = .mail
    ) -> ActionItem {
        var fields = [
            ActionField(id: ActionFieldID(rawValue: "to"), label: .verbatim("To"), type: .people, value: .people(to))
        ]
        if let cc {
            fields.append(
                ActionField(
                    id: ActionFieldID(rawValue: "cc"), label: .verbatim("Cc"), type: .people, value: .people(cc)))
        }
        return ActionItem(
            key: ActionKey(pluginID: "meetings", id: id), noteKey: Fixtures.key("meetings", meeting), kind: kind,
            connectorID: ConnectorID(rawValue: "mail.draft"), title: id, quote: ActionQuote(text: "quote"),
            speaker: ActionSpeaker(name: "You", role: .`self`), fields: fields, layout: .native(.mail), viaLine: "",
            revision: revision, state: state, createdAt: StartFixtures.now)
    }

    static var draftOpened: ActionState {
        .done(
            ActionReceiptSummary(
                line: LocalizedStringResource("actions.done.draft", defaultValue: "Opened as a draft"),
                completedAt: StartFixtures.now))
    }

    static var done: ActionState {
        .done(ActionReceiptSummary(line: "Sent", completedAt: StartFixtures.now))
    }
}

/// One element of a window's accessibility tree. SwiftUI's own nodes answer the accessibility methods without
/// declaring `NSAccessibilityProtocol`, so they are asked by name (as in `SettingsFormAccessibilityTests`).
@MainActor struct StartElement {
    let object: NSObject

    private func ask(_ method: String) -> Any? {
        let selector = NSSelectorFromString(method)
        guard object.responds(to: selector) else { return nil }
        return object.perform(selector)?.takeUnretainedValue()
    }

    var role: String? { ask("accessibilityRole") as? String }
    /// The label, the title or the text, whichever the element has, with its tooltip.
    var names: [String] {
        ["accessibilityLabel", "accessibilityTitle", "accessibilityValue", "accessibilityHelp"]
            .compactMap { ask($0) as? String }.filter { !$0.isEmpty }
    }

    func press() {
        let selector = NSSelectorFromString("accessibilityPerformPress")
        if object.responds(to: selector) { _ = object.perform(selector) }
    }

    var andBelow: [StartElement] {
        let children = ask("accessibilityChildren") as? [Any] ?? []
        return [self] + children.compactMap { $0 as? NSObject }.flatMap { StartElement(object: $0).andBelow }
    }
}

/// A Start screen in a window that is never shown, read and pressed the way VoiceOver does it.
@MainActor struct StartWindow {
    let window: NSWindow
    let host: NSHostingView<StartView>

    init(_ view: StartView, width: CGFloat = 900) {
        _ = NSApplication.shared
        Self.assistive(true)
        let size = NSSize(width: width, height: 900)
        host = NSHostingView(rootView: view)
        window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
    }

    /// SwiftUI builds its accessibility tree only while an assistive client asks for it. This says one does.
    private static func assistive(_ on: Bool) {
        _ = NSApplication.shared.perform(
            NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: on as NSNumber,
            with: "AXEnhancedUserInterface" as NSString)
    }

    var elements: [StartElement] {
        host.layoutSubtreeIfNeeded()
        return StartElement(object: host).andBelow
    }

    var buttons: [StartElement] { elements.filter { $0.role == "AXButton" } }

    var texts: String { elements.flatMap(\.names).joined(separator: "\n") }

    func button(containing text: String) -> StartElement? {
        buttons.first { $0.names.contains { $0.contains(text) } }
    }

    func close() {
        window.contentView = nil
        window.close()
        Self.assistive(false)
    }
}
