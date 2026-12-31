#if DEBUG
import AppKit
import LintelKit
import LintelTestSupport
import LintelTestWindows
import LintelUI
import SwiftUI
import Testing

@testable import NotesPlugin

/// Where the cards are.
enum HiddenPlace: CaseIterable { case tab, inbox }

/// The Notes section over one meeting and its cards, in a window off the screen. Keys go through
/// `NSApplication.sendEvent`, so the views' key monitors and the menu see them as in the app; the test clock runs
/// past any countdown before the writes are counted.
@MainActor
final class HiddenRig {
    fileprivate final class KeyPanel: OffScreenPanel {
        /// For a test that follows where the cursor goes: SwiftUI drops the focus of a window that is not key, so
        /// this one stays key while windows of tests running beside take the keyboard.
        var staysKey = false
        /// SwiftUI's text fields share one field editor in the whole process, and a box that takes the cursor in
        /// another window takes it away from this one. So this window has an editor of its own, of the same class.
        private var editor: NSText?
        override func fieldEditor(_ createFlag: Bool, for object: Any?) -> NSText? {
            let shared = super.fieldEditor(createFlag, for: object)
            guard object is NSTextField, let shared else { return shared }
            if editor == nil {
                editor = (type(of: shared) as NSObject.Type).init() as? NSText
                editor?.isFieldEditor = true
            }
            return editor
        }
        override var canBecomeKey: Bool { true }
        override var isKeyWindow: Bool { staysKey || super.isKeyWindow }
        override func resignKey() { if !staysKey { super.resignKey() } }
    }

    let model: NotesWorkspaceModel
    let source = ScriptedActionSource()
    let clock = TestClock()
    private let window: KeyPanel
    let host: NSHostingView<NotesSectionView>
    private var others: [NSWindow] = []

    init(
        _ cards: [ActionItem], at place: HiddenPlace, size: NSSize = NSSize(width: 1_100, height: 1_200),
        staysKey: Bool = false, otherMeeting: [ActionItem] = []
    ) async throws {
        _ = NSApplication.shared
        var summaries = [Fixtures.summary("meetings", "one", secondsAgo: 60, title: "Planning")]
        if !otherMeeting.isEmpty {
            summaries.append(Fixtures.summary("meetings", "two", secondsAgo: 120, title: "Retro"))
            source.put(otherMeeting, for: ActionCards.other)
        }
        let notes = ScriptedNoteSource("meetings", items: summaries)
        notes.contents = Dictionary(
            uniqueKeysWithValues: summaries.map { summary in
                let layer = NoteLayer(id: "notes", author: .agent, markdown: "Ship it.", version: "1")
                return (summary.id, NoteContent(summary: summary, layers: [layer]))
            })
        source.put(cards, for: ActionCards.note)
        source.waiting = cards.count
        let actions = source
        model = NotesWorkspaceModel(
            environment: .init(
                library: NoteLibrary(box: SourceBox([notes])), pasteboard: RecordingPasteboard(), now: clock.date(),
                clock: clock, actionSources: { [actions] }))
        model.animationsDisabled = true
        await model.refresh()
        model.select(row: .live(ActionCards.note))
        await model.loadPreview(.live(ActionCards.note))
        if place == .inbox { model.explorer.showsInbox = true }

        host = NSHostingView(rootView: NotesSectionView(model: model))
        host.sizingOptions = []
        window = KeyPanel(
            contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        // Keys go through `NSApplication.sendEvent`, to the key window of the system.
        window.takesRealKeyboard = true
        window.staysKey = staysKey
        window.contentView = host
        window.setContentSize(size)
        window.showAsKey()
        window.takeKey()

        let key = try #require(cards.first?.key)
        switch place {
        case .tab:
            let listed = await pollUntil("the meeting's actions") { model.actions.loadedNote == ActionCards.note }
            try #require(listed)
            model.actions.selectTab(true)
            if model.actions.openKey != key { model.actions.toggle(key) }
        case .inbox:
            let listed = await pollUntil("the inbox") { model.actions.inboxContent.selected != nil }
            try #require(listed)
            model.actions.pick(key)
        }
        await drain()
        let focused = await pollUntil("the cards to take the keyboard") { window.firstResponder !== window }
        try #require(focused)
    }

    func close() {
        // It swallowed every loss of the keyboard: give it up now, or the closed window goes on holding it.
        if window.staysKey {
            window.staysKey = false
            window.resignKey()
        }
        window.contentView = nil
        window.close()
        for other in others { other.close() }
    }

    func anotherWindowTakesKey() throws { others.append(try Self.anotherKeyWindow()) }

    /// The window of a test running beside takes the keyboard, as it may at any turn of the run loop.
    fileprivate static func anotherKeyWindow() throws -> NSWindow {
        let other = KeyPanel(
            contentRect: NSRect(x: -20_000, y: -20_000, width: 100, height: 100),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        other.takesRealKeyboard = true
        other.showAsKey()
        try #require(NSApp.keyWindow === other)
        return other
    }

    /// What dragging the window's edge does.
    func resize(width: CGFloat) async {
        window.setContentSize(NSSize(width: width, height: window.frame.height))
        await drain()
    }

    /// Turns of the run loop, so that what a key or a press started has run.
    func drain(turns count: Int = 30) async {
        var turns = 0
        _ = await pollUntil("\(count) turns of the run loop", every: .milliseconds(5)) {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            turns += 1
            return turns >= count
        }
    }

    /// Whether VoiceOver reads the heading of a card, in its header or its row: a field may hold the same words, so
    /// the fields do not count.
    var readsAHeading: Bool {
        let content = model.actions.content
        let headings = content.items.map { content.presentation(of: $0).title }
        return elements.contains { element in
            element.role != "AXTextField" && element.role != "AXTextArea"
                && element.names.contains { name in headings.contains { name.contains($0) } }
        }
    }

    /// Hides or shows the content, and waits until the cards were drawn so: read by VoiceOver only when shown. A
    /// heading was there to hide, or nothing is proven by its absence.
    func hide(_ hidden: Bool) async {
        func drawn(_ shown: Bool) async {
            _ = await pollUntil("the cards drawn \(shown ? "shown" : "hidden")") {
                host.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                return readsAHeading == shown
            }
        }
        if hidden, !model.hidesContent { await drawn(true) }
        model.hidesContent = hidden
        await drawn(!hidden)
        await drain()
    }

    /// The writes the calendar, mail and tracker stand-ins were asked for, after every countdown is over.
    func writes() async -> [ScriptedActionSource.Call] {
        await drain()
        await clock.advance(by: .seconds(120))
        await drain()
        return source.calls
    }

    // MARK: Keys

    static let command: NSEvent.ModifierFlags = .command

    func press(_ characters: String, code: UInt16, _ flags: NSEvent.ModifierFlags = []) async {
        send(characters, code: code, flags)
        await drain()
    }

    /// A key with nothing run after it.
    func send(_ characters: String, code: UInt16, _ flags: NSEvent.ModifierFlags = []) {
        // Another test's window may have taken it.
        window.takeKey()
        if let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
        {
            NSApplication.shared.sendEvent(event)
        }
    }

    /// Draws what changed without giving up the main actor: what is queued for the next turn has not run.
    func drawAtOnce() {
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
    }

    /// Edit > Undo with nothing run before or after it.
    func undoAtOnce() { Self.sendFromMenu("undo:", in: window) }

    /// The window turns dark, which draws its views again.
    func turnDark() async {
        window.appearance = NSAppearance(named: .darkAqua)
        await drain()
    }

    /// Scrolls what `view` is in until its middle is level with the middle of `other`, which is not scrolled.
    func scroll(_ view: NSView, levelWith other: NSView) async throws {
        let scroll = try #require(view.enclosingScrollView)
        func middle(_ view: NSView) -> NSPoint {
            view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        }
        let by = middle(other).y - middle(view).y
        let origin = scroll.contentView.bounds.origin
        scroll.contentView.scroll(to: NSPoint(x: origin.x, y: origin.y + by))
        scroll.reflectScrolledClipView(scroll.contentView)
        await drain()
        try #require(abs(middle(other).y - middle(view).y) < 4, "scrolled level")
    }

    func commandReturn() async { await press("\r", code: 36, Self.command) }
    /// What the Delete key of a Mac sends.
    func commandDelete() async { await press("\u{7F}", code: 51, Self.command) }

    // MARK: Texts

    private static func views<View: NSView>(_ type: View.Type, in view: NSView) -> [View] {
        if let found = view as? View { return [found] }
        return view.subviews.flatMap { views(type, in: $0) }
    }

    /// The card's text that reads `words`.
    func cardText(_ words: String) async throws -> NSTextView {
        var found: NSTextView?
        _ = await pollUntil("the card's text \(words)") {
            host.layoutSubtreeIfNeeded()
            found = Self.views(NSTextView.self, in: host).first { $0.string == words }
            return found != nil
        }
        return try #require(found)
    }

    /// The card's box that adds one more person.
    func entryBox() async throws -> NSTextField {
        var found: NSTextField?
        _ = await pollUntil("the box that adds a person") {
            host.layoutSubtreeIfNeeded()
            found = Self.views(NSTextField.self, in: host).first {
                $0.isEditable && ($0.placeholderString ?? "").hasPrefix("Add")
            }
            return found != nil
        }
        return try #require(found)
    }

    /// Every box that takes text and reads this placeholder.
    func boxes(_ placeholder: String) -> [NSTextField] {
        host.layoutSubtreeIfNeeded()
        return Self.views(NSTextField.self, in: host).filter {
            $0.isEditable && ($0.placeholderString ?? "") == placeholder
        }
    }

    /// Waits until a box reading this placeholder and holding `text` has the cursor: SwiftUI moves it on a later turn.
    func waitForCursor(in placeholder: String, holding text: String = "") async throws {
        let moved = ChangeBell()
        let observation = window.observe(\.firstResponder) { _, _ in moved.ring() }
        defer { observation.invalidate() }
        let found = await moved.wait("the cursor in \(placeholder)") {
            boxes(placeholder).contains { $0.currentEditor() != nil && $0.stringValue == text }
        }
        try #require(found)
    }

    func focus(_ view: NSView) async throws {
        try #require(window.makeFirstResponder(view))
        await drain()
    }

    var responder: NSResponder? { window.firstResponder }

    /// The search field of the note list.
    func searchField() throws -> NSTextField {
        // "Search notes", and "Search" where the list is narrow.
        try #require(
            Self.views(NSTextField.self, in: host).first { ($0.placeholderString ?? "").hasPrefix("Search") })
    }

    /// Scrolls what `view` is in to its end.
    func scrollToEnd(of view: NSView) async throws {
        let scroll = try #require(view.enclosingScrollView)
        let document = try #require(scroll.documentView)
        let end = document.frame.height - scroll.contentView.bounds.height
        try #require(end > 0)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: end))
        scroll.reflectScrolledClipView(scroll.contentView)
        await drain()
    }

    /// What Dictation, the emoji panel and Paste of the menu do: text for whatever has the keyboard, with no key.
    func insert(_ words: String) async {
        (window.firstResponder as? NSTextView)?.insertText(
            words, replacementRange: NSRange(location: NSNotFound, length: 0))
        await drain()
    }

    /// Edit > Undo and Redo, as the menu reaches them: from the app's key window up the responder chain.
    func undo() async {
        Self.sendFromMenu("undo:", in: window)
        await drain()
    }

    func redo() async {
        Self.sendFromMenu("redo:", in: window)
        await drain()
    }

    /// Never the undo manager itself: AppKit finds a field's editor for its undo only in the key window, and anywhere
    /// else writes the characters without asking the editor or telling the field, which no menu can bring about.
    fileprivate static func sendFromMenu(_ action: String, in window: KeyPanel) {
        takeKey(window)
        #expect(NSApp.sendAction(Selector((action)), to: nil, from: nil))
    }

    fileprivate static func takeKey(_ window: KeyPanel) {
        if NSApp.keyWindow !== window {
            // `staysKey` swallowed the other window's claim: give the key up for real before taking it again.
            let stays = window.staysKey
            window.staysKey = false
            window.resignKey()
            window.takeKey()
            window.staysKey = stays
        }
        #expect(NSApp.keyWindow === window)
    }

    /// Whether the window's own manager, which outlives every view in it, holds anything.
    var windowCanUndo: Bool { window.undoManager?.canUndo ?? false }

    /// Whether Edit > Undo is offered, asked as the menu asks when it opens.
    var menuOffersUndo: Bool { menuOffers("undo:") }

    func menuOffers(_ action: String) -> Bool {
        Self.takeKey(window)
        let item = NSMenuItem(title: action, action: Selector((action)), keyEquivalent: "")
        guard let target = NSApp.target(forAction: Selector((action)), to: nil, from: item) else { return false }
        if let target = target as? NSMenuItemValidation { return target.validateMenuItem(item) }
        return (target as? NSUserInterfaceValidations)?.validateUserInterfaceItem(item) ?? true
    }

    /// The content leaves the window, as when it is closed for good.
    func takeDownContent() { window.contentView = nil }

    /// Undo sent to the window itself, which no longer has a text with the keyboard.
    func sendUndoToWindow() { window.tryToPerform(Selector(("undo:")), with: nil) }

    /// A word an input method is still composing.
    func compose(_ words: String) async {
        (window.firstResponder as? NSTextView)?.setMarkedText(
            words, selectedRange: NSRange(location: (words as NSString).length, length: 0),
            replacementRange: NSRange(location: NSNotFound, length: 0))
        await drain()
    }

    /// What the card holds in `field`, which is what its app is sent.
    func value(of field: String, on key: ActionKey) -> ActionValue? {
        model.actions.content.items.first { $0.key == key }?.fields.first { $0.id.rawValue == field }?.value
    }

    /// What the card holds of the box that adds to `field`.
    func entry(of field: String, on key: ActionKey) -> String? {
        model.actions.content.contexts[key]?.pendingEntries[ActionFieldID(rawValue: field)]
    }

    // MARK: Accessibility

    var elements: [StartElement] {
        // SwiftUI builds its accessibility tree only while an assistive client asks for it, and other tests turn the
        // asking off again when they end.
        _ = NSApplication.shared.perform(
            NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true as NSNumber,
            with: "AXEnhancedUserInterface" as NSString)
        host.layoutSubtreeIfNeeded()
        return StartElement(object: host).andBelow
    }

    func button(_ name: String) async throws -> StartElement {
        var found: StartElement?
        _ = await pollUntil("the button \(name)") {
            found = elements.first { $0.role == "AXButton" && $0.names.contains(name) }
            return found != nil
        }
        return try #require(found)
    }

    func title(of id: ActionButton.ID, _ item: ActionItem) throws -> String {
        try #require(model.actions.content.presentation(of: item).buttons.first { $0.id == id }?.title)
    }
}

/// The panel where the writer of actions is chosen, on its server step. The app offers no server yet (only the
/// gallery draws the step), so the Actions tab is made here as the app makes it.
private struct ServerStep: View {
    @Observable final class State {
        var isHidden = false
        var used: [String] = []
    }

    let state: State
    let actions: ActionsModel

    var body: some View {
        var handlers = ActionsHandlers()
        handlers.useServer = { state.used.append($0) }
        return ActionsTabKeys(model: actions) {
            ActionsTabView(
                content: ActionsTabContent(
                    status: .needsWriter(asked: false),
                    writer: ActionWriterChoice(
                        downloadSize: nil, step: .server(address: "http://127.0.0.1", models: nil))),
                handlers: handlers)
        }
        .hiddenContent(state.isHidden)
    }
}

/// The Edit and View shortcuts of the app's menu, standing in: they only say they were heard. No pasteboard.
@MainActor
private final class Shortcuts: NSObject {
    private(set) var heard: [String] = []

    @objc private func hear(_ item: NSMenuItem) { heard.append(item.title) }

    func menu() -> NSMenu {
        let menu = NSMenu()
        let edit = NSMenu(title: "Edit")
        for (name, key, flags) in [
            ("cut", "x", NSEvent.ModifierFlags.command), ("copy", "c", .command), ("paste", "v", .command),
            ("undo", "z", .command), ("redo", "z", [.command, .shift]), ("select all", "a", .command),
            ("hide content", "h", [.command, .shift]),
        ] {
            let item = NSMenuItem(title: name, action: #selector(hear(_:)), keyEquivalent: key)
            item.keyEquivalentModifierMask = flags
            item.target = self
            edit.addItem(item)
        }
        let top = NSMenuItem()
        top.submenu = edit
        menu.addItem(top)
        return menu
    }
}

@MainActor
@Suite("Notes: hidden content and the action cards' keys (LIN-144)", .serialized, .timeLimit(.minutes(2)))
struct ActionsHiddenKeysTests {
    enum Kind: CaseIterable {
        case calendar, mail, tracker

        var card: ActionItem {
            switch self {
            case .calendar: ActionCards.event()
            case .mail: ActionCards.mail()
            case .tracker:
                {
                    var item = ActionCards.issue()
                    item.connectorID = ConnectorID(rawValue: "linear")
                    return item
                }()
            }
        }
    }

    /// The card goes to its app: approved, or for a mail opened as a draft.
    private static func isApproval(_ call: ScriptedActionSource.Call?) -> Bool {
        switch call {
        case .approve?, .openAsDraft?: true
        default: false
        }
    }

    @Test(
        "Command-Return on the cards approves nothing while hidden, and once when shown again",
        arguments: HiddenPlace.allCases, Kind.allCases)
    func approve(place: HiddenPlace, kind: Kind) async throws {
        let rig = try await HiddenRig([kind.card], at: place)
        defer { rig.close() }
        await rig.hide(true)
        await rig.commandReturn()
        #expect(await rig.writes() == [])
        await rig.hide(false)
        await rig.commandReturn()
        let writes = await rig.writes()
        #expect(writes.count == 1 && Self.isApproval(writes.first), "\(writes)")
    }

    @Test("Command-Delete dismisses nothing while hidden, and once when shown again", arguments: HiddenPlace.allCases)
    func dismiss(place: HiddenPlace) async throws {
        let rig = try await HiddenRig([ActionCards.event()], at: place)
        defer { rig.close() }
        await rig.hide(true)
        await rig.commandDelete()
        #expect(await rig.writes() == [])
        await rig.hide(false)
        await rig.commandDelete()
        #expect(await rig.writes() == [.dismiss(ActionCards.key("event"))])
    }

    @Test("a digit picks nobody while hidden, and one person when shown again", arguments: HiddenPlace.allCases)
    func digit(place: HiddenPlace) async throws {
        let assignee = ActionFieldID(rawValue: "assignee")
        var item = ActionCards.issue("task")
        item.fields = [ActionField(id: assignee, label: .verbatim("Assignee"), type: .people, value: .people([]))]
        item.questions = [
            ActionQuestion(
                kind: .owner, field: assignee, candidates: [ActionSpeaker.Candidate(id: "1", name: "Ola Nowak")])
        ]
        item.state = .needsYou
        let rig = try await HiddenRig([item], at: place)
        defer { rig.close() }
        await rig.hide(true)
        await rig.press("1", code: 18)
        #expect(await rig.writes() == [])
        await rig.hide(false)
        await rig.press("1", code: 18)
        let person = ActionPerson(name: "Ola Nowak", speakerID: "1")
        #expect(await rig.writes() == [.edit(item.key, assignee, .people([person]))])
    }

    @Test(
        "in a card's text nothing is typed or approved while hidden; the cursor and the words stay",
        arguments: HiddenPlace.allCases)
    func cardText(place: HiddenPlace) async throws {
        let rig = try await HiddenRig([ActionCards.event()], at: place)
        defer { rig.close() }
        let text = try await rig.cardText("Review")
        try await rig.focus(text)
        text.setSelectedRange(NSRange(location: 2, length: 0))

        await rig.hide(true)
        await rig.press("x", code: 7)
        await rig.press("\u{7F}", code: 51)
        await rig.commandReturn()
        await rig.commandDelete()
        #expect(await rig.writes() == [])

        await rig.hide(false)
        #expect(rig.responder === text)
        #expect(text.string == "Review")
        #expect(text.selectedRange() == NSRange(location: 2, length: 0))
        await rig.press("x", code: 7)
        let title = ActionFieldID(rawValue: "title")
        #expect(await rig.writes() == [.edit(ActionCards.key("event"), title, .text("Rexview"))])
    }

    @Test(
        "text that comes with no key changes nothing of a hidden card's text, so the field and the card agree",
        arguments: HiddenPlace.allCases)
    func cardTextInsert(place: HiddenPlace) async throws {
        let rig = try await HiddenRig([ActionCards.event()], at: place)
        defer { rig.close() }
        let key = ActionCards.key("event")
        let text = try await rig.cardText("Review")
        try await rig.focus(text)
        text.setSelectedRange(NSRange(location: 0, length: 0))
        await rig.press("x", code: 7)

        await rig.hide(true)
        // A drag may end on a text that never had the keyboard: every text of a card is only read.
        #expect(!text.isEditable)
        await rig.insert("ZZ")
        await rig.undo()
        await rig.redo()

        await rig.hide(false)
        #expect(text.isEditable)
        #expect(text.string == "xReview")
        #expect(rig.value(of: "title", on: key) == .text("xReview"))
        #expect(rig.responder === text)
        await rig.commandReturn()
        let writes = await rig.writes()
        #expect(writes.count == 2 && Self.isApproval(writes.last), "\(writes)")
    }

    /// One command at a time: an Undo and a Redo that both work look like two that did nothing.
    @Test("hidden content takes neither Undo nor Redo in a card's text", arguments: HiddenPlace.allCases)
    func cardTextUndo(place: HiddenPlace) async throws {
        let rig = try await HiddenRig([ActionCards.event()], at: place)
        defer { rig.close() }
        let key = ActionCards.key("event")
        let text = try await rig.cardText("Review")
        try await rig.focus(text)
        text.setSelectedRange(NSRange(location: 0, length: 0))
        await rig.press("x", code: 7)
        let history = try #require(text.undoManager)

        func expect(_ words: String, undoLeft: Bool, _ when: Comment) {
            #expect(text.string == words, when)
            #expect(rig.value(of: "title", on: key) == .text(words), when)
            #expect(history.canUndo == undoLeft, when)
            #expect(history.canRedo != undoLeft, when)
        }

        await rig.hide(true)
        #expect(!rig.menuOffersUndo)
        await rig.undo()
        expect("xReview", undoLeft: true, "Undo while hidden")

        await rig.hide(false)
        #expect(rig.menuOffersUndo)
        await rig.undo()
        expect("Review", undoLeft: false, "Undo once shown")

        await rig.hide(true)
        #expect(!rig.menuOffers("redo:"))
        await rig.redo()
        expect("Review", undoLeft: false, "Redo while hidden")

        await rig.hide(false)
        await rig.redo()
        expect("xReview", undoLeft: true, "Redo once shown")
    }

    /// Where a card is typed in: a text of its own, or a box served by the window's field editor.
    enum TypedIn: CaseIterable {
        case subject, addBox, addressBox
        /// The address of an own server, asked in the tab before there are cards.
        case serverAddress
        static let onACard: [TypedIn] = [.subject, .addBox, .addressBox]
    }

    /// A mail card with the cursor in one of its texts, and what that text reads at first.
    private func typing(in field: TypedIn, at place: HiddenPlace) async throws -> (HiddenRig, NSTextView, String) {
        var card = ActionCards.mail()
        if field == .addressBox { card.fields[0].value = .people([ActionPerson(name: "Anna")]) }
        let rig = try await HiddenRig([card], at: place, staysKey: true)
        switch field {
        case .subject:
            let text = try await rig.cardText("Recap")
            try await rig.focus(text)
            return (rig, text, "Recap")
        case .addBox: try await rig.focus(try await rig.entryBox())
        case .addressBox:
            try await rig.focus(try #require(rig.boxes(ActionStrings.fieldEnterAddress).first))
        case .serverAddress:
            // The tab offers only Claude today; the step with the address is the view's, set here through the model.
            rig.source.choice = .anthropic
            rig.source.put([], for: ActionCards.note, status: .needsWriter(asked: false))
            rig.source.announce()
            let offered = await pollUntil("the choice of who writes") { rig.model.actions.content.writer != nil }
            try #require(offered)
            rig.model.actions.handlers().chooseWriter(.server(address: "", models: nil))
            await rig.drain()
            try await rig.focus(try #require(rig.boxes(ActionStrings.writerAddress).first))
        }
        return (rig, try #require(rig.responder as? NSTextView), "")
    }

    private func expect(_ words: String, in text: NSTextView, _ field: TypedIn, of rig: HiddenRig, _ when: Comment) {
        #expect(text.string == words, when)
        switch field {
        case .subject:
            let value: ActionValue = words.isEmpty ? .empty : .text(words)
            #expect(rig.value(of: "subject", on: ActionCards.key("mail")) == value, when)
        case .addBox: #expect(rig.entry(of: "to", on: ActionCards.key("mail")) ?? "" == words, when)
        case .addressBox, .serverAddress: break
        }
    }

    private func type(_ words: String, in rig: HiddenRig) async {
        for character in words { await rig.press(String(character), code: 0) }
    }

    /// The command alone on hidden content, then the content shown again. The screen with the server's address has no
    /// card to read the state from: its field says it, being only read while hidden.
    private func whileHidden(
        _ rig: HiddenRig, _ field: TypedIn, _ text: NSTextView, _ command: (HiddenRig) async -> Void
    ) async throws {
        func hide(_ hidden: Bool) async throws {
            guard field == .serverAddress else { return await rig.hide(hidden) }
            rig.model.hidesContent = hidden
            let drawn = await pollUntil("the address \(hidden ? "held" : "free")") {
                rig.host.layoutSubtreeIfNeeded()
                return text.isEditable != hidden
            }
            try #require(drawn)
            await rig.drain()
        }
        try await hide(true)
        await command(rig)
        try await hide(false)
    }

    @Test(
        "after an Undo or Redo sent to hidden content, both still take back and bring back what was typed",
        arguments: HiddenPlace.allCases, TypedIn.onACard)
    func typedAtBothEnds(place: HiddenPlace, field: TypedIn) async throws {
        try await bothEnds(field, at: place)
    }

    @Test("the same of the address of an own server, typed at both ends")
    func serverAddressBothEnds() async throws { try await bothEnds(.serverAddress, at: .tab) }

    private func bothEnds(_ field: TypedIn, at place: HiddenPlace) async throws {
        let (rig, text, start) = try await typing(in: field, at: place)
        defer { rig.close() }
        text.setSelectedRange(NSRange(location: (start as NSString).length, length: 0))
        await type("abc", in: rig)
        text.setSelectedRange(NSRange(location: 0, length: 0))
        await type("xyz", in: rig)
        let typed = "xyz" + start + "abc"
        try #require(text.string == typed)
        let history = try #require(text.undoManager)

        let undoable = history.undoCount
        try await whileHidden(rig, field, text) { await $0.undo() }
        expect(typed, in: text, field, of: rig, "Undo while hidden")
        try #require(history.undoCount == undoable, "Undo while hidden took no step")
        await rig.undo()
        expect(start + "abc", in: text, field, of: rig, "the first Undo shown")
        await rig.undo()
        expect(start, in: text, field, of: rig, "the second")

        let redoable = history.redoCount
        try await whileHidden(rig, field, text) { await $0.redo() }
        expect(start, in: text, field, of: rig, "Redo while hidden")
        try #require(history.redoCount == redoable, "Redo while hidden took no step")
        await rig.redo()
        expect(start + "abc", in: text, field, of: rig, "the first Redo shown")
        await rig.redo()
        expect(typed, in: text, field, of: rig, "the second")
    }

    @Test(
        "after an Undo or Redo sent to hidden content, a deleted selection still comes back and goes again",
        arguments: HiddenPlace.allCases, TypedIn.onACard)
    func deletedSelection(place: HiddenPlace, field: TypedIn) async throws {
        try await deleted(field, at: place)
    }

    @Test("the same of the address of an own server, with a deleted selection")
    func serverAddressDeleted() async throws { try await deleted(.serverAddress, at: .tab) }

    private func deleted(_ field: TypedIn, at place: HiddenPlace) async throws {
        let (rig, text, start) = try await typing(in: field, at: place)
        defer { rig.close() }
        text.setSelectedRange(NSRange(location: (start as NSString).length, length: 0))
        await type("abcdef", in: rig)
        text.selectAll(nil)
        await rig.press("\u{7F}", code: 51)
        try #require(text.string == "")
        let history = try #require(text.undoManager)

        let undoable = history.undoCount
        try await whileHidden(rig, field, text) { await $0.undo() }
        expect("", in: text, field, of: rig, "Undo while hidden")
        try #require(history.undoCount == undoable, "Undo while hidden took no step")
        await rig.undo()
        expect(start + "abcdef", in: text, field, of: rig, "the first Undo shown")
        await rig.undo()
        expect(start, in: text, field, of: rig, "the second")

        let redoable = history.redoCount
        try await whileHidden(rig, field, text) { await $0.redo() }
        expect(start, in: text, field, of: rig, "Redo while hidden")
        try #require(history.redoCount == redoable, "Redo while hidden took no step")
        await rig.redo()
        expect(start + "abcdef", in: text, field, of: rig, "the first Redo shown")
        await rig.redo()
        expect("", in: text, field, of: rig, "the second")
    }

    /// The field editor is the window's: it has its Undo back for the next field it serves.
    @Test("the search field has its Undo after the keyboard left a box of a hidden card", arguments: [false, true])
    func searchAfterABox(shownFirst: Bool) async throws {
        let rig = try await HiddenRig([ActionCards.mail()], at: .tab, staysKey: true)
        defer { rig.close() }
        try await rig.focus(try await rig.entryBox())
        await type("bo@", in: rig)
        await rig.hide(true)
        if shownFirst { await rig.hide(false) }
        let search = try rig.searchField()
        try await rig.focus(search)
        await type("q", in: rig)
        try #require(search.stringValue == "q")

        await rig.undo()
        #expect(search.stringValue == "")
    }

    /// What happens to the list of a mail to Anna and Chris while Anna's box holds an address for her.
    enum NewPeople: CaseIterable {
        /// Anna is taken off, and the box goes to Chris.
        case removed
        /// Anna gets an address elsewhere: the people stay, and the box goes to Chris.
        case addressed

        var list: ActionValue {
            let chris = ActionPerson(name: "Chris")
            return switch self {
            case .removed: .people([chris])
            case .addressed: .people([ActionPerson(name: "Anna", address: "anna@example.co"), chris])
            }
        }
    }

    /// The history as the user left it: all typed, or one Undo back with a Redo there.
    enum Left: CaseIterable { case typed, undone }

    /// Nothing is sent to the hidden content here: the card is only read again, then shown and gone on with.
    @Test(
        "a box that goes to another person under hidden content brings no Undo or Redo along",
        arguments: NewPeople.allCases, Left.allCases)
    func peopleChangeWhileHidden(people: NewPeople, left: Left) async throws {
        try await peopleChange(people, left, hidden: true)
    }

    @Test("nor does it in shown content", arguments: NewPeople.allCases, Left.allCases)
    func peopleChangeWhileShown(people: NewPeople, left: Left) async throws {
        try await peopleChange(people, left, hidden: false)
    }

    private func peopleChange(_ people: NewPeople, _ left: Left, hidden: Bool) async throws {
        var item = ActionCards.mail()
        item.fields[0].value = .people([ActionPerson(name: "Anna"), ActionPerson(name: "Chris")])
        let rig = try await HiddenRig([item], at: .tab, staysKey: true)
        defer { rig.close() }
        let key = ActionCards.key("mail")
        try await rig.focus(try #require(rig.boxes(ActionStrings.fieldEnterAddress).first))
        await type("a@example.co", in: rig)
        if left == .undone { await rig.undo() }

        if hidden { await rig.hide(true) }
        rig.source.changeElsewhere(key) { $0.fields[0].value = people.list }
        let read = await pollUntil("read again") { rig.value(of: "to", on: key) == people.list }
        try #require(read)
        await rig.drain()
        if hidden { await rig.hide(false) }
        if left == .typed { await rig.undo() }
        await rig.redo()

        // Leaving the box saves what it holds.
        try await rig.focus(try rig.searchField())
        await rig.drain()
        #expect(rig.value(of: "to", on: key) == people.list, "Chris got Anna's address")
    }

    /// The two lists whose people have a box for an address.
    enum ListOfPeople: CaseIterable {
        case recipients, guests

        var card: (item: ActionItem, field: Int) {
            let people = ActionValue.people([ActionPerson(name: "Anna"), ActionPerson(name: "Chris")])
            guard self == .guests else {
                var item = ActionCards.mail()
                item.fields[0].value = people
                return (item, 0)
            }
            var item = ActionCards.event()
            item.fields.append(
                ActionField(
                    id: ActionFieldID(rawValue: "guests"), label: .verbatim("Guests"), type: .people, value: people))
            return (item, item.fields.count - 1)
        }
    }

    /// The card of Anna and Chris, the list read again as the source holds it, and the box by a person.
    private func boxOfTwo(_ list: ListOfPeople) async throws -> (HiddenRig, NSTextField, ActionKey, ActionFieldID) {
        let (item, index) = list.card
        let rig = try await HiddenRig([item], at: .tab, staysKey: true)
        let box = try #require(rig.boxes(ActionStrings.fieldEnterAddress).first)
        return (rig, box, item.key, item.fields[index].id)
    }

    /// The list changes elsewhere, and the card is read again, with its content hidden or shown.
    private func read(
        _ people: [ActionPerson], in field: ActionFieldID, on key: ActionKey, hidden: Bool, rig: HiddenRig
    ) async throws {
        if hidden { await rig.hide(true) }
        rig.source.changeElsewhere(key) { item in
            guard let index = item.fields.firstIndex(where: { $0.id == field }) else { return }
            item.fields[index].value = .people(people)
        }
        let read = await pollUntil("read again") { rig.value(of: field.rawValue, on: key) == .people(people) }
        try #require(read)
        await rig.drain()
        if hidden { await rig.hide(false) }
    }

    /// One more letter at the end of what the box holds, and the box is left.
    private func addALetter(to box: NSTextField, in rig: HiddenRig) async throws {
        if box.currentEditor() == nil { try await rig.focus(box) }
        let editor = try #require(box.currentEditor() as? NSTextView)
        editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
        await rig.press("m", code: 0)
        try await rig.focus(try rig.searchField())
        await rig.drain()
    }

    @Test(
        "a box that goes to another person shows nothing typed for the one before",
        arguments: ListOfPeople.allCases, [true, false])
    func goesToTheOther(list: ListOfPeople, hidden: Bool) async throws {
        let (rig, box, key, field) = try await boxOfTwo(list)
        defer { rig.close() }
        let chris = ActionPerson(name: "Chris")
        try await rig.focus(box)
        await type("a@example.co", in: rig)

        try await read([chris], in: field, on: key, hidden: hidden, rig: rig)
        #expect(box.stringValue == "", "the box stands by Chris")
        #expect((box.currentEditor()?.string ?? "") == "")

        try await addALetter(to: box, in: rig)
        #expect(rig.value(of: field.rawValue, on: key) == .people([chris]), "Chris got Anna's address")
    }

    @Test(
        "a box that goes to a person with an unfinished text of their own shows that text",
        arguments: [true, false])
    func goesToTheirOwnText(hidden: Bool) async throws {
        let (rig, box, key, field) = try await boxOfTwo(.recipients)
        defer { rig.close() }
        try await rig.button("Chris").press()
        await rig.drain()
        try await rig.waitForCursor(in: ActionStrings.fieldEnterAddress)
        await type("c@", in: rig)
        try await rig.button("Anna").press()
        await rig.drain()
        try await rig.waitForCursor(in: ActionStrings.fieldEnterAddress)
        await type("a@example.co", in: rig)

        let people = [ActionPerson(name: "Anna", address: "anna@example.co"), ActionPerson(name: "Chris")]
        try await read(people, in: field, on: key, hidden: hidden, rig: rig)

        #expect(box.stringValue == "c@")
        #expect((box.currentEditor()?.string ?? "c@") == "c@")
    }

    @Test("the unfinished text of a person stays while the other one is taken off", arguments: [true, false])
    func theSamePersonKeepsIt(hidden: Bool) async throws {
        let (rig, box, key, field) = try await boxOfTwo(.recipients)
        defer { rig.close() }
        try await rig.focus(box)
        await type("a@example.co", in: rig)

        try await read([ActionPerson(name: "Anna")], in: field, on: key, hidden: hidden, rig: rig)
        #expect(box.stringValue == "a@example.co")

        try await addALetter(to: box, in: rig)
        #expect(
            rig.value(of: "to", on: key) == .people([ActionPerson(name: "Anna", address: "a@example.com")]))
    }

    @Test("a box whose person is taken off goes back empty to the one left", arguments: [true, false])
    func theSecondIsTakenOff(hidden: Bool) async throws {
        let (rig, box, key, field) = try await boxOfTwo(.recipients)
        defer { rig.close() }
        let anna = ActionPerson(name: "Anna")
        try await rig.button("Chris").press()
        await rig.drain()
        try await rig.waitForCursor(in: ActionStrings.fieldEnterAddress)
        await type("c@example.co", in: rig)

        try await read([anna], in: field, on: key, hidden: hidden, rig: rig)
        #expect(box.stringValue == "")

        try await addALetter(to: box, in: rig)
        #expect(rig.value(of: "to", on: key) == .people([anna]), "Anna got Chris's address")
    }

    @Test("the box puts its text into no other field that holds the cursor under hidden content")
    func keepsOutOfOtherFields() async throws {
        let (rig, box, key, field) = try await boxOfTwo(.recipients)
        defer { rig.close() }
        // Unfinished, so leaving the box saves nothing and it keeps the text.
        try await rig.focus(box)
        await type("a@", in: rig)
        let add = try await rig.entryBox()
        try await rig.focus(add)
        await type("Bo", in: rig)
        try #require(box.stringValue == "a@")

        try await read([ActionPerson(name: "Chris")], in: field, on: key, hidden: true, rig: rig)

        #expect(box.stringValue == "")
        #expect(add.stringValue == "Bo")
    }

    /// Every way the list is drawn again while its people and its box stay as they were.
    enum Again: CaseIterable { case resize, readAgain, readAgainHidden, dark, hideAndShow }

    @Test("a list drawn again with the same people keeps what Undo takes back", arguments: Again.allCases)
    func drawnAgainKeeps(how: Again) async throws {
        var item = ActionCards.mail()
        item.fields[0].value = .people([ActionPerson(name: "Anna"), ActionPerson(name: "Chris")])
        let rig = try await HiddenRig([item], at: .tab, staysKey: true)
        defer { rig.close() }
        let key = ActionCards.key("mail")
        let box = try #require(rig.boxes(ActionStrings.fieldEnterAddress).first)
        try await rig.focus(box)
        await type("a@ex", in: rig)

        /// The subject of the card changes elsewhere, and the card is read again.
        func readAgain() async {
            rig.source.changeElsewhere(key) { $0.fields[1].value = .text("No") }
            _ = await pollUntil("read") { rig.value(of: "subject", on: key) == .text("No") }
            await rig.drain()
        }
        switch how {
        case .resize: await rig.resize(width: 900)
        case .readAgain: await readAgain()
        case .readAgainHidden:
            await rig.hide(true)
            await readAgain()
            await rig.hide(false)
        case .dark: await rig.turnDark()
        case .hideAndShow:
            await rig.hide(true)
            await rig.hide(false)
        }
        await rig.undo()
        #expect(box.stringValue == "")
    }

    @Test(
        "text that comes with no key changes nothing of the hidden box that adds a person",
        arguments: HiddenPlace.allCases)
    func entryBoxInsert(place: HiddenPlace) async throws {
        let rig = try await HiddenRig([ActionCards.mail()], at: place)
        defer { rig.close() }
        let key = ActionCards.key("mail")
        let box = try await rig.entryBox()
        try await rig.focus(box)
        for character in "bo@example.co" { await rig.press(String(character), code: 0) }

        await rig.hide(true)
        await rig.insert("m.evil.example")
        await rig.undo()

        await rig.hide(false)
        #expect(box.stringValue == "bo@example.co")
        #expect(rig.entry(of: "to", on: key) == "bo@example.co")
        // The field can be typed in again.
        await rig.press("m", code: 46)
        #expect(rig.entry(of: "to", on: key) == box.stringValue)
    }

    @Test(
        "a box that gets the keyboard while hidden, as a drag would give it, takes no text either",
        arguments: HiddenPlace.allCases)
    func entryBoxFocusedWhileHidden(place: HiddenPlace) async throws {
        let rig = try await HiddenRig([ActionCards.mail()], at: place)
        defer { rig.close() }
        let box = try await rig.entryBox()
        await rig.hide(true)
        try await rig.focus(box)
        await rig.insert("eve@evil.example")
        await rig.hide(false)
        #expect(box.stringValue == "")
        #expect(rig.entry(of: "to", on: ActionCards.key("mail")) == nil)
    }

    @Test(
        "words still being composed when the content is hidden are the same in the field and on the card",
        arguments: HiddenPlace.allCases)
    func composing(place: HiddenPlace) async throws {
        let rig = try await HiddenRig([ActionCards.event()], at: place)
        defer { rig.close() }
        let key = ActionCards.key("event")
        let text = try await rig.cardText("Review")
        try await rig.focus(text)
        text.setSelectedRange(NSRange(location: 6, length: 0))
        await rig.compose("ów")
        await rig.hide(true)
        await rig.insert("ZZ")
        await rig.hide(false)
        #expect(rig.value(of: "title", on: key) == .text(text.string), "\(text.string)")
    }

    @Test("words being composed in the box when the content is hidden are the same in it and on the card")
    func composingInBox() async throws {
        let rig = try await HiddenRig([ActionCards.mail()], at: .tab)
        defer { rig.close() }
        let box = try await rig.entryBox()
        try await rig.focus(box)
        await rig.compose("łukasz")
        await rig.hide(true)
        await rig.insert("ZZ")
        await rig.hide(false)
        #expect(rig.entry(of: "to", on: ActionCards.key("mail")) ?? "" == box.stringValue, "\(box.stringValue)")
    }

    @Test("in a narrow window the search field takes its letters while a scrolled tab is hidden")
    func narrowSearch() async throws {
        // Cards enough for the scrolled tab to reach up under the search field.
        let cards = [ActionCards.event()] + (1...8).map { ActionCards.issue("more-\($0)") }
        let rig = try await HiddenRig(cards, at: .tab, size: NSSize(width: 310, height: 600))
        defer { rig.close() }
        try await rig.scrollToEnd(of: try await rig.cardText("Review"))
        await rig.hide(true)
        let search = try rig.searchField()
        try await rig.focus(search)
        await rig.press("a", code: 0)
        #expect(search.stringValue == "a")
    }

    @Test("after a hidden box had the keyboard, the search field types, and so does the box once shown")
    func editorGivenBack() async throws {
        let rig = try await HiddenRig([ActionCards.mail()], at: .tab)
        defer { rig.close() }
        let box = try await rig.entryBox()
        try await rig.focus(box)
        await rig.hide(true)
        let search = try rig.searchField()
        try await rig.focus(search)
        await rig.press("a", code: 0)
        #expect(search.stringValue == "a")
        // And the box, when the content is shown with the keyboard still in it.
        try await rig.focus(box)
        await rig.hide(false)
        await rig.press("b", code: 11)
        #expect(box.stringValue == "b")
    }

    @Test(
        "Tab and Shift-Tab come to the search field from the box and from a text of the card",
        arguments: ["box", "Recap"], [false, true])
    func tabReachesSearch(start: String, shift: Bool) async throws {
        let rig = try await HiddenRig([ActionCards.mail()], at: .tab)
        defer { rig.close() }
        let box = try await rig.entryBox()
        // A whole address: a box that is left adds what it holds, and a hidden card must not.
        let typed = start == "box" ? "bo@example.com" : ""
        if typed.isEmpty {
            try await rig.focus(try await rig.cardText(start))
        } else {
            try await rig.focus(box)
            await rig.insert(typed)
        }
        let search = try rig.searchField()
        await rig.hide(true)

        var reached = false
        for _ in 0..<12 where !reached {
            await rig.press(shift ? "\u{19}" : "\t", code: 48, shift ? .shift : [])
            reached = (rig.responder as? NSTextView)?.delegate === search
        }
        #expect(reached, "the keyboard is on \(String(describing: rig.responder))")
        #expect(box.stringValue == typed && search.stringValue.isEmpty)
        #expect(rig.entry(of: "to", on: ActionCards.key("mail")) == (typed.isEmpty ? nil : typed))
        #expect(await rig.writes() == [])

        await rig.hide(false)
        try await rig.focus(box)
        await rig.press("x", code: 7)
        #expect(box.stringValue.contains("x"), "the box takes letters again")
    }

    @Test("Tab and Shift-Tab leave a hidden card's text and change nothing", arguments: HiddenPlace.allCases)
    func tabLeaves(place: HiddenPlace) async throws {
        let rig = try await HiddenRig([ActionCards.event()], at: place)
        defer { rig.close() }
        let text = try await rig.cardText("Review")
        await rig.hide(true)
        for (characters, flags) in [("\t", NSEvent.ModifierFlags()), ("\u{19}", .shift)] {
            try await rig.focus(text)
            await rig.press(characters, code: 48, flags)
            #expect(rig.responder !== text)
            // Left, it is still only read.
            #expect(!text.isEditable)
        }
        #expect(await rig.writes() == [])
        await rig.hide(false)
        #expect(text.string == "Review")
    }

    @Test("Command-Return from a card's text approves once when shown again", arguments: HiddenPlace.allCases)
    func approveFromText(place: HiddenPlace) async throws {
        let rig = try await HiddenRig([ActionCards.event()], at: place)
        defer { rig.close() }
        try await rig.focus(try await rig.cardText("Review"))
        await rig.hide(true)
        await rig.commandReturn()
        #expect(await rig.writes() == [])
        await rig.hide(false)
        await rig.commandReturn()
        let writes = await rig.writes()
        #expect(writes.count == 1 && Self.isApproval(writes.first), "\(writes)")
    }

    @Test(
        "the box that adds a person takes no key while hidden and keeps what was typed",
        arguments: HiddenPlace.allCases)
    func entryBox(place: HiddenPlace) async throws {
        let rig = try await HiddenRig([ActionCards.mail()], at: place)
        defer { rig.close() }
        let box = try await rig.entryBox()
        try await rig.focus(box)
        for character in "bo@example.co" { await rig.press(String(character), code: 0) }
        let typed = box.stringValue
        #expect(typed == "bo@example.co")

        await rig.hide(true)
        await rig.press("m", code: 46)
        await rig.press("\r", code: 36)
        #expect(await rig.writes() == [])

        await rig.hide(false)
        #expect(box.stringValue == typed)
        await rig.press("\r", code: 36)
        let writes = await rig.writes()
        #expect(writes.count == 1, "\(writes)")
    }

    @Test(
        "an edit shortcut of the menu does not reach a card's text while hidden; hiding's own shortcut does",
        arguments: HiddenPlace.allCases)
    func menuShortcuts(place: HiddenPlace) async throws {
        let rig = try await HiddenRig([ActionCards.event()], at: place)
        defer { rig.close() }
        try await rig.focus(try await rig.cardText("Review"))
        let shortcuts = Shortcuts()
        let before = NSApplication.shared.mainMenu
        NSApplication.shared.mainMenu = shortcuts.menu()
        defer { NSApplication.shared.mainMenu = before }
        func pressAll() async {
            await rig.press("x", code: 7, .command)
            await rig.press("c", code: 8, .command)
            await rig.press("v", code: 9, .command)
            await rig.press("z", code: 6, .command)
            await rig.press("z", code: 6, [.command, .shift])
            await rig.press("a", code: 0, .command)
            await rig.press("h", code: 4, [.command, .shift])
        }

        await rig.hide(true)
        await pressAll()
        #expect(shortcuts.heard == ["hide content"])
        await rig.hide(false)
        await pressAll()
        #expect(shortcuts.heard.count == 8, "\(shortcuts.heard)")
    }

    @Test(
        "a button held on to from before approves nothing while hidden, as Accessibility or a key would press it",
        arguments: HiddenPlace.allCases)
    func approveButton(place: HiddenPlace) async throws {
        let item = ActionCards.event()
        let rig = try await HiddenRig([item], at: place)
        defer { rig.close() }
        let name = try rig.title(of: .approve, item)
        let held = try await rig.button(name)
        await rig.hide(true)
        held.press()
        #expect(await rig.writes() == [])
        await rig.hide(false)
        try await rig.button(name).press()
        let writes = await rig.writes()
        #expect(writes.count == 1 && Self.isApproval(writes.first), "\(writes)")
    }

    @Test("Restore on a dismissed card does nothing while hidden")
    func restoreButton() async throws {
        var item = ActionCards.event()
        item.state = .dismissed
        let rig = try await HiddenRig([ActionCards.mail(), item], at: .tab)
        defer { rig.close() }
        rig.model.actions.toggle(item.key)
        let held = try await rig.button(ActionStrings.buttonRestore)
        await rig.hide(true)
        held.press()
        #expect(await rig.writes() == [])
        await rig.hide(false)
        try await rig.button(ActionStrings.buttonRestore).press()
        #expect(await rig.writes() == [.restore(item.key)])
    }

    @Test("Undo of a countdown that runs goes on working, as before")
    func countdownUndo() async throws {
        var item = ActionCards.event()
        item.state = .holding(until: .distantFuture)
        let rig = try await HiddenRig([ActionCards.mail(), item], at: .tab)
        defer { rig.close() }
        rig.model.actions.toggle(item.key)
        let held = try await rig.button(ActionStrings.buttonUndo)
        await rig.hide(true)
        held.press()
        #expect(await rig.writes() == [.undo(item.key)])
    }

    @Test("VoiceOver reads the card on the Actions tab only while it is shown", arguments: [false, true])
    func voiceOver(hidden: Bool) async throws {
        let rig = try await HiddenRig([ActionCards.event()], at: .tab)
        defer { rig.close() }
        await rig.hide(hidden)
        let read = rig.elements.flatMap(\.names)
        #expect(rig.readsAHeading == !hidden, "\(read)")
        #expect(read.contains { $0.contains("Review") } == !hidden, "\(read)")
    }

    @Test("text that comes with no key changes nothing of the hidden server address")
    func serverAddress() async throws {
        _ = NSApplication.shared
        let model = NotesWorkspaceModel(
            environment: .init(library: NoteLibrary(box: SourceBox([])), pasteboard: RecordingPasteboard()))
        let state = ServerStep.State()
        let host = NSHostingView(rootView: ServerStep(state: state, actions: model.actions))
        let window = NSWindow(
            contentRect: NSRect(x: -20_000, y: -20_000, width: 600, height: 700), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer {
            window.contentView = nil
            window.close()
        }
        func field() -> NSTextField? {
            func find(_ view: NSView) -> NSTextField? {
                if let field = view as? NSTextField, field.isEditable { return field }
                return view.subviews.lazy.compactMap(find).first
            }
            host.layoutSubtreeIfNeeded()
            return find(host)
        }
        func drain() async {
            var turns = 0
            _ = await pollUntil("thirty turns of the run loop", every: .milliseconds(5)) {
                host.layoutSubtreeIfNeeded()
                turns += 1
                return turns >= 30
            }
        }
        // The tab takes the keyboard when it appears; the field is chosen after that.
        _ = await pollUntil("the tab to take the keyboard") {
            host.layoutSubtreeIfNeeded()
            return window.firstResponder !== window && field() != nil
        }
        await drain()
        let box = try #require(field())
        try #require(window.makeFirstResponder(box))
        await drain()
        try #require(window.firstResponder is NSTextView, "the field has the keyboard")

        state.isHidden = true
        await drain()
        // Else the insert below would reach nothing and prove nothing.
        try #require(window.firstResponder is NSTextView, "the hidden field keeps the keyboard")
        (window.firstResponder as? NSTextView)?.insertText(
            ".evil.example", replacementRange: NSRange(location: NSNotFound, length: 0))
        await drain()

        state.isHidden = false
        await drain()
        #expect(box.stringValue == "http://127.0.0.1")
        #expect((window.firstResponder as? NSTextView)?.isEditable == true)
    }

    @Test(
        "after Undo the server that is used is the one the field shows, and hidden, Undo changes nothing",
        arguments: [false, true])
    func serverAddressUndo(hidden: Bool) async throws {
        _ = NSApplication.shared
        let model = NotesWorkspaceModel(
            environment: .init(library: NoteLibrary(box: SourceBox([])), pasteboard: RecordingPasteboard()))
        let state = ServerStep.State()
        let host = NSHostingView(rootView: ServerStep(state: state, actions: model.actions))
        let window = HiddenRig.KeyPanel(
            contentRect: NSRect(x: -20_000, y: -20_000, width: 600, height: 700),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.takesRealKeyboard = true
        window.staysKey = true
        window.contentView = host
        window.showAsKey()
        var other: NSWindow?
        defer {
            window.staysKey = false
            window.resignKey()
            window.contentView = nil
            window.close()
            other?.close()
        }
        func field() -> NSTextField? {
            func find(_ view: NSView) -> NSTextField? {
                if let field = view as? NSTextField, field.isEditable { return field }
                return view.subviews.lazy.compactMap(find).first
            }
            host.layoutSubtreeIfNeeded()
            return find(host)
        }
        func drain() async {
            var turns = 0
            _ = await pollUntil("thirty turns of the run loop", every: .milliseconds(5)) {
                host.layoutSubtreeIfNeeded()
                turns += 1
                return turns >= 30
            }
        }
        _ = await pollUntil("the tab to take the keyboard") {
            host.layoutSubtreeIfNeeded()
            return window.firstResponder !== window && field() != nil
        }
        await drain()
        let box = try #require(field())
        try #require(window.makeFirstResponder(box))
        await drain()
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
        editor.insertText(".test", replacementRange: NSRange(location: NSNotFound, length: 0))
        await drain()

        state.isHidden = hidden
        await drain()
        other = try HiddenRig.anotherKeyWindow()
        HiddenRig.sendFromMenu("undo:", in: window)
        await drain()
        state.isHidden = false
        await drain()

        let shown = box.stringValue
        #expect(shown == (hidden ? "http://127.0.0.1.test" : "http://127.0.0.1"))
        // SwiftUI builds its accessibility tree only while an assistive client asks for it.
        _ = NSApplication.shared.perform(
            NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true as NSNumber,
            with: "AXEnhancedUserInterface" as NSString)
        host.layoutSubtreeIfNeeded()
        let use = try #require(
            StartElement(object: host).andBelow.first {
                $0.role == "AXButton" && $0.names.contains(ActionStrings.writerUseThisServer)
            })
        use.press()
        await drain()
        #expect(state.used == [shown])
    }
}
#endif
