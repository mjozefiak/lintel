import AppKit
import LintelKit
import LintelTestSupport
import LintelTestWindows
import SwiftUI
import Testing

@testable import NotesPlugin

/// The Notes section over one recorded meeting with notes, a transcript and action cards, in a window off the screen,
/// over the real store and writer. Keys go through `NSApplication.sendEvent`, buttons are pressed the way VoiceOver
/// presses them.
@MainActor
private final class FullRig {
    /// A mark under the section. SwiftUI applies what changed together, so once the views took a new mark they
    /// show all the model held when it was set.
    @MainActor @Observable
    final class Mark {
        var asked = 0
        @ObservationIgnored var taken = 0
    }

    private struct Probe: NSViewRepresentable {
        let mark: Mark
        let asked: Int
        func makeNSView(context: Context) -> NSView { NSView() }
        func updateNSView(_ view: NSView, context: Context) { mark.taken = asked }
    }

    struct Marked: View {
        let model: NotesWorkspaceModel
        let mark: Mark
        var body: some View { NotesSectionView(model: model).background(Probe(mark: mark, asked: mark.asked)) }
    }

    private final class KeyPanel: OffScreenPanel {
        override var canBecomeKey: Bool { true }
    }

    /// What the revise stub saw when it was asked.
    final class Revised {
        var onActions: Bool?
    }

    let r: ReconRig
    let model: NotesWorkspaceModel
    let source = ScriptedActionSource()
    let pasteboard = RecordingPasteboard()
    let revised = Revised()
    /// The places of the app the section asked for.
    let routes = Routes()
    private let mark = Mark()
    private var window: KeyPanel?
    private var host: NSHostingView<Marked>?

    static let title = "Planning sync"
    /// The key `ReconRig` publishes its meeting under.
    static let key = NoteKey(pluginID: "meetings", id: "m1")
    static let switchNames = ["Notes", "Actions", "My notes", "Transcript"]

    var id: NoteItemID { .live(r.key) }

    /// `cards` of the meeting; `nil` gives a mail and an event, both ready.
    init(
        cards: [ActionItem]? = nil, status: ActionDetectionStatus? = nil, countdown: TestClock? = nil,
        origin: Date = Date()
    )
        async throws
    {
        _ = NSApplication.shared
        r = try ReconRig()
        try #require(r.key == Self.key)
        // A list still being put together when the test ends holds its budget, which ends by itself in the app; the
        // test's clock does not move.
        r.rig.onStop { [library = r.library] in await library.stop() }
        r.publish([
            r.rig.layer("Ship it.", id: "notes", version: "n1"),
            r.rig.layer("I will send the recap.", id: "transcript", version: "t1", author: .stt),
        ])
        var content = try #require(r.source.contents[r.key])
        content.summary.title = Self.title
        r.source.contents[r.key] = content
        r.source.items = [content.summary]
        source.put(
            cards ?? [ActionCards.mail(note: r.key), ActionCards.event(note: r.key)], for: r.key, status: status)

        var environment = NotesWorkspaceModel.Environment(library: r.library, pasteboard: pasteboard)
        environment.registry = r.registry
        // A test that drives a countdown brings the clock it moves.
        if let countdown {
            environment.now = countdown.date(origin: origin)
            environment.clock = countdown
        }
        let store = r.store
        environment.overlayHeads = { item in (try? NoteOverlayContent.heads(for: item, in: store)) ?? [] }
        environment.installHistory(store: { store })
        environment.installComments(store: { store })
        environment.installWriting(
            store: { store }, registry: r.registry, settings: r.rig.harness.settings, clock: r.rig.clock)
        let actions = source
        environment.actionSources = { [actions] }
        let routes = routes
        environment.openRoute = { route in
            routes.all.append(route)
            return true
        }
        let asked = revised
        let box = ModelBox()
        environment.revise = { _ in
            asked.onActions = box.model?.showsFullWindowActions
            return .cancelled
        }
        model = NotesWorkspaceModel(environment: environment)
        box.model = model
        model.animationsDisabled = true
    }

    final class Routes {
        var all: [WorkspaceRoute] = []
    }

    private final class ModelBox {
        weak var model: NotesWorkspaceModel?
    }

    /// The window over the list with the meeting chosen, and its actions read.
    func show(size: NSSize = NSSize(width: 1_100, height: 900)) async throws {
        await model.refresh()
        model.select(row: id)
        await model.loadPreview(id)
        let host = NSHostingView(rootView: Marked(model: model, mark: mark))
        host.sizingOptions = []
        let window = KeyPanel(
            contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        // Keys go through `NSApplication.sendEvent`, to the key window of the system.
        window.takesRealKeyboard = true
        window.contentView = host
        window.setContentSize(size)
        window.showAsKey()
        window.takeKey()
        self.window = window
        self.host = host
        let listed = await pollUntil("the meeting's actions") { model.actions.loadedNote == r.key }
        try #require(listed)
        await drawn()
    }

    /// The meeting in the full window, as "Open" shows it.
    func open() async {
        model.open(id)
        await model.loadContent(id)
        await drawn()
    }

    /// The full window on the Actions tab, chosen with its segment.
    func openOnActions() async throws {
        await open()
        try await press("Actions")
        try #require(model.showsFullWindowActions)
    }

    func close() {
        // Before the window goes: a countdown's ticker is not left waiting on a test's clock.
        model.actions.stop()
        window?.contentView = nil
        window?.close()
    }

    func document() throws -> NoteDocumentModel {
        try #require(model.documents[id])
    }

    /// Until `holds`, with the views laid out on the way.
    func wait(_ what: String, until holds: () -> Bool) async {
        _ = await pollUntil(what) {
            host?.layoutSubtreeIfNeeded()
            window?.displayIfNeeded()
            return holds()
        }
    }

    /// Until the views show what the model holds now.
    func drawn() async {
        mark.asked += 1
        let asked = mark.asked
        await wait("the views to show the model") { mark.taken >= asked }
    }

    // MARK: Accessibility

    var elements: [StartElement] {
        // SwiftUI builds its accessibility tree only while an assistive client asks for it, and other tests turn the
        // asking off again when they end.
        _ = NSApplication.shared.perform(
            NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true as NSNumber,
            with: "AXEnhancedUserInterface" as NSString)
        guard let host else { return [] }
        host.layoutSubtreeIfNeeded()
        return StartElement(object: host).andBelow
    }

    func buttons(_ name: String) -> [StartElement] {
        elements.filter { $0.role == "AXButton" && $0.names.contains(name) }
    }

    func button(_ name: String) async throws -> StartElement {
        var found: StartElement?
        _ = await pollUntil("the button \(name)") {
            found = buttons(name).first
            return found != nil
        }
        return try #require(found)
    }

    func press(_ name: String) async throws {
        await drawn()
        try await button(name).press()
        await drawn()
    }

    /// The segments of the full window's switch, in the order they are read.
    var segments: [String] {
        elements.filter { $0.role == "AXButton" }
            .compactMap { element in Self.switchNames.first { element.names.contains($0) } }
    }

    var selectedSegments: [String] {
        Self.switchNames.filter { name in
            buttons(name).contains { element in
                element.object.responds(to: NSSelectorFromString("isAccessibilitySelected"))
                    && element.object.value(forKey: "accessibilitySelected") as? Bool == true
            }
        }
    }

    /// Where the first element whose name holds `words` is drawn now.
    func frameNow(of words: String) -> CGRect? {
        elements.first { $0.names.contains { $0.contains(words) } }.flatMap { element in
            element.object.responds(to: NSSelectorFromString("accessibilityFrame"))
                ? (element.object.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue : nil
        }
    }

    func frame(of words: String) async throws -> CGRect {
        var found: CGRect?
        await wait("the element \(words)") {
            found = frameNow(of: words)
            return found != nil
        }
        return try #require(found)
    }

    /// The heading of this card, which its buttons are named by.
    func heading(of key: ActionKey) throws -> String {
        let item = try #require(model.actions.items.first { $0.key == key })
        return model.actions.content.presentation(of: item).title
    }

    /// "Dismiss" of a closed card.
    func pressDismiss(of key: ActionKey) async throws {
        try await press("\(ActionStrings.buttonDismiss), \(try heading(of: key))")
    }

    // MARK: Keys and texts

    func press(_ characters: String, code: UInt16, _ flags: NSEvent.ModifierFlags = []) async throws {
        let window = try #require(window)
        // Another test's window may have taken it.
        window.takeKey()
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
        NSApplication.shared.sendEvent(event)
        await drawn()
    }

    func escape() async throws { try await press("\u{1B}", code: 53) }

    private func views<View: NSView>(_ type: View.Type, in view: NSView) -> [View] {
        if let found = view as? View { return [found] }
        return view.subviews.flatMap { views(type, in: $0) }
    }

    func view<View: NSView>(_ type: View.Type, _ what: String, where matches: (View) -> Bool) async throws -> View {
        var found: View?
        _ = await pollUntil(what) {
            host?.layoutSubtreeIfNeeded()
            found = host.flatMap { views(type, in: $0).first(where: matches) }
            return found != nil
        }
        return try #require(found)
    }

    /// The card's text that reads `words`.
    func cardText(_ words: String) async throws -> NSTextView {
        try await view(NSTextView.self, "the card's text \(words)") { $0.string == words }
    }

    /// The card's box that adds one more person.
    func entryBox() async throws -> NSTextField {
        try await view(NSTextField.self, "the box that adds a person") {
            $0.isEditable && ($0.placeholderString ?? "").hasPrefix("Add")
        }
    }

    func focus(_ view: NSView) async throws {
        try #require(window?.makeFirstResponder(view) == true)
        await drawn()
    }

    var textHasKeyboard: Bool { window?.firstResponder is NSText }
}

/// The "Akcje" tab of the meeting's full window.
@MainActor
@Suite("Notes: the Actions tab of the full window", .serialized, .finishesRigs, .timeLimit(.minutes(5)))
struct ActionsFullWindowTests {
    // MARK: 1. The tab is where the list has it

    enum Meeting: CaseIterable { case withActions, withoutActions, interrupted }

    @Test("the switch has Actions exactly when the preview beside the list has the tab", arguments: Meeting.allCases)
    func tabWhereTheListHasIt(_ meeting: Meeting) async throws {
        let rig = try await FullRig(
            cards: meeting == .withActions ? nil : [],
            status: meeting == .withActions ? nil : ActionDetectionStatus.none)
        defer { rig.close() }
        rig.source.interrupted = meeting == .interrupted
        try await rig.show()
        let besideTheList = !rig.buttons("Actions").isEmpty
        #expect(besideTheList == (meeting != .withoutActions))

        await rig.open()
        _ = try await rig.button("My notes")
        #expect(
            rig.segments
                == (besideTheList
                    ? ["Notes", "Actions", "My notes", "Transcript"] : ["Notes", "My notes", "Transcript"]))
        #expect(rig.selectedSegments == ["Notes"])
        #expect(!rig.model.showsFullWindowActions)
    }

    @Test("a note you wrote has no Actions segment to offer")
    func noTabForAManualNote() async throws {
        let rig = try await FullRig()
        let key = try rig.r.store.createManualNote(body: "Mine.", now: Date())
        await rig.model.refresh()
        rig.model.open(.live(key))
        await rig.model.loadContent(.live(key))
        let document = try #require(rig.model.currentDocument)
        #expect(rig.model.actionsNote(inFullWindow: document) == nil)
    }

    @Test("Actions is read as the selected segment, like the others")
    func readAsSelected() async throws {
        let rig = try await FullRig()
        defer { rig.close() }
        try await rig.show()
        try await rig.openOnActions()
        #expect(rig.selectedSegments == ["Actions"])
        _ = try await rig.frame(of: "Recap")
    }

    // MARK: 2. Leaving and entering

    @Test("Notes, My notes and Transcript leave Actions", arguments: ["Notes", "My notes", "Transcript"])
    func anotherSegmentLeaves(_ segment: String) async throws {
        let rig = try await FullRig()
        defer { rig.close() }
        try await rig.show()
        try await rig.openOnActions()
        try await rig.press(segment)
        #expect(!rig.model.showsFullWindowActions)
        #expect(!rig.model.actions.isTabSelected)
        #expect(rig.selectedSegments == [segment])
        let document = try rig.document()
        #expect(document.showsMine == (segment == "My notes"))
        if segment != "My notes" { #expect(document.layerID == segment.lowercased()) }
    }

    @Test("entering Actions ends an edit and writes it")
    func enteringEndsTheEdit() async throws {
        let rig = try await FullRig()
        defer { rig.close() }
        try await rig.show()
        await rig.open()
        rig.model.beginEditing(rig.id)
        let editor = try await rig.view(NoteEditorTextView.self, "the editor") { _ in true }
        editor.insertText(" Today.", replacementRange: NSRange(location: (editor.string as NSString).length, length: 0))
        let typed = editor.string

        try await rig.press("Actions")
        #expect(rig.model.showsFullWindowActions)
        #expect(try rig.document().isEditing == false)
        let store = rig.r.store
        let key = rig.r.key
        let written = await pollUntil("the typed text in the store") {
            guard let stored = try? store.liveDocument(key: key, layer: "notes") else { return false }
            return (try? store.headRevision(of: stored.id))?.body == typed
        }
        #expect(written)
    }

    @Test("entering Actions from My notes writes what was typed there")
    func enteringWritesMyNotes() async throws {
        let rig = try await FullRig()
        defer { rig.close() }
        try await rig.show()
        await rig.open()
        try await rig.press("My notes")
        let pad = try #require(try rig.document().myNotes)
        pad.edit(NoteEditorEdit(text: "ask Ola", range: 0..<7, changeInLength: 7))

        try await rig.press("Actions")
        let store = rig.r.store
        let key = rig.r.key
        let written = await pollUntil("My notes in the store") {
            guard let stored = try? store.liveDocument(key: key, layer: NotesStore.mineLayer) else { return false }
            return (try? store.headRevision(of: stored.id))?.body == "ask Ola"
        }
        #expect(written)
    }

    // MARK: 3. Between the list, the full window and Start

    @Test("Open from Actions beside the list shows Actions with the same card, and so does the way back")
    func goesBetweenListAndFullWindow() async throws {
        let rig = try await FullRig()
        defer { rig.close() }
        try await rig.show()
        try await rig.press("Actions")
        let event = ActionCards.key("event")
        if rig.model.actions.openKey != event { rig.model.actions.toggle(event) }
        await rig.drawn()

        try await rig.press("Open")
        await rig.wait("the full window on Actions") { rig.model.showsFullWindowActions }
        await rig.drawn()
        #expect(rig.model.isFullWindow)
        #expect(rig.model.actions.openKey == event)
        #expect(rig.selectedSegments == ["Actions"])
        _ = try await rig.cardText("Review")

        try await rig.press("All notes")
        await rig.wait("the list again") { !rig.model.isFullWindow }
        await rig.drawn()
        #expect(rig.model.actions.isTabSelected)
        #expect(rig.model.actions.openKey == event)
        _ = try await rig.cardText("Review")
    }

    /// Settings, Meetings and the Actions card are the route's: `MainWindowRouterTests` and
    /// `MeetingActionsAnchorTests` take it from there.
    @Test("a meeting nobody searched has its tab here too, and Action Settings asks for the meetings' actions card")
    func aMeetingNobodySearched() async throws {
        let rig = try await FullRig(cards: [], status: ActionDetectionStatus.none)
        defer { rig.close() }
        rig.source.first = ActionFirstSearch(assistant: .anthropic)
        try await rig.show()
        try await rig.openOnActions()
        _ = try await rig.button("Find Actions")

        try await rig.press("Action Settings")

        #expect(rig.routes.all == [.showActionsSettings("meetings")])
        #expect(rig.source.calls.isEmpty && rig.source.seen.isEmpty)
    }

    enum Before: CaseIterable { case actionsBesideTheList, myNotesBesideTheList, actionsInTheFullWindow }

    @Test("a note opened from Start is on Notes, also when it was already chosen", arguments: Before.allCases)
    func startOpensOnNotes(_ before: Before) async throws {
        let rig = try await FullRig()
        defer { rig.close() }
        try await rig.show()
        switch before {
        case .actionsBesideTheList: try await rig.press("Actions")
        case .myNotesBesideTheList: try await rig.press("My notes")
        case .actionsInTheFullWindow: try await rig.openOnActions()
        }

        #expect(rig.model.handle(NoteRoute.route(for: rig.r.key)))
        await rig.wait("the note read") { rig.model.currentDocument?.phase == .loaded }
        await rig.drawn()
        #expect(rig.model.isFullWindow)
        #expect(!rig.model.showsFullWindowActions)
        #expect(!rig.model.actions.isTabSelected)
        #expect(rig.selectedSegments == ["Notes"])
        let document = try rig.document()
        #expect(!document.showsMine)
        #expect(document.layerID == "notes")
    }

    // MARK: 4. The header stays, the cards line up with the text

    @Test("the header stays while the cards scroll, and their left edge is the title's")
    func headerStaysAndEdgesLineUp() async throws {
        let cards = (1...9).map { ActionCards.issue("more-\($0)", note: FullRig.key) }
        let rig = try await FullRig(cards: cards)
        defer { rig.close() }
        try await rig.show(size: NSSize(width: 880, height: 500))
        try await rig.openOnActions()

        let title = try await rig.frame(of: FullRig.title)
        let header = try await rig.frame(of: "Check each one")
        #expect(abs(title.minX - header.minX) <= 1, "title \(title), cards \(header)")

        let text = try await rig.cardText("Export")
        let scroll = try #require(text.enclosingScrollView)
        let document = try #require(scroll.documentView)
        let end = document.frame.height - scroll.contentView.bounds.height
        try #require(end > 0)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: document.isFlipped ? end : 0))
        scroll.reflectScrolledClipView(scroll.contentView)
        await rig.wait("the cards to move") { rig.frameNow(of: "Check each one") != header }
        #expect(try await rig.frame(of: FullRig.title) == title)
    }

    // MARK: 5. The bar

    private static func text(of write: RecordingPasteboard.Write) -> String {
        write.items.flatMap(\.representations).map { String(decoding: $0.data, as: UTF8.self) }.joined()
    }

    @Test("on Actions the bar has no pen, no copy and no save, only the side panel's button")
    func barHasOnlyThePanel() async throws {
        let rig = try await FullRig()
        defer { rig.close() }
        try await rig.show()
        rig.model.setInspectorVisible(false)
        await rig.open()
        let text = ["Edit", "Copy Markdown", "Save .md…"]
        for name in text { _ = try await rig.button(name) }
        try await rig.press("c", code: 8, [.command, .shift])
        await rig.wait("the copy of the notes") { rig.pasteboard.writes.count >= 1 }
        #expect(rig.pasteboard.writes.count == 1, "⌘⇧C copies on Notes")

        try await rig.press("Actions")
        for name in text { #expect(rig.buttons(name).isEmpty, "\(name)") }
        _ = try await rig.button("Show the inspector")
        try await rig.press("c", code: 8, [.command, .shift])
        // A copy made on Actions would be in the pasteboard before this one.
        try await rig.press("Transcript")
        try await rig.press("c", code: 8, [.command, .shift])
        await rig.wait("the copy of the transcript") {
            rig.pasteboard.writes.last.map { Self.text(of: $0).contains("I will send the recap.") } == true
        }
        #expect(rig.pasteboard.writes.count == 2, "and nothing on Actions")
    }

    // MARK: 6. Nothing acts on text that is not shown

    enum TextAction: CaseIterable {
        case compare, restore, apply, comment, pen, sourceAction, retry, revise, transcript
    }

    @Test("what shows or changes the note's text leaves Actions first", arguments: TextAction.allCases)
    func textActionsLeave(_ action: TextAction) async throws {
        let rig = try await FullRig()
        defer { rig.close() }
        // An edited note with a version set aside, so History has something to compare, restore and apply.
        let doc = try rig.r.rig.seededDocument(rig.r.rig.layer("Ship it.", id: "notes", version: "n1"))
        let writer = rig.r.rig.writer(.existing(docID: doc.id))
        writer.submit("Ship it on Friday.")
        try await writer.flush(closingSession: true)
        let proposal = try await writer.appendProposal(author: .agent, body: "Ship it on Monday.")
        let seed = try #require(try rig.r.store.revisions(of: doc.id).first)
        let performed = CountLatch()
        rig.r.source.setActions([
            NoteSourceAction(id: "regenerate", title: "Regenerate", symbolName: "arrow.clockwise") {
                performed.increment()
            }
        ])

        try await rig.show()
        await rig.open()
        if action == .revise {
            rig.model.beginEditing(rig.id)
            let range = ("Ship it on Friday." as NSString).range(of: "Friday")
            #expect(await rig.model.addComment(body: "Which one?", selection: range, buffer: "Ship it on Friday."))
            try rig.document().leaveEditing()
            await rig.drawn()
        }
        try await rig.press("Actions")
        try #require(rig.model.showsFullWindowActions)
        let document = try rig.document()
        await rig.model.loadHistory(for: rig.id)

        switch action {
        case .compare:
            await rig.model.showCompare(revisionID: proposal)
            #expect(document.compare != nil)
        case .restore:
            await rig.model.restore(revisionID: seed.id)
            #expect(try rig.r.rig.head(doc.id).body == "Ship it.")
        case .apply:
            await rig.model.applyProposal(revisionID: proposal)
            #expect(try rig.r.rig.head(doc.id).body == "Ship it on Monday.")
        case .comment:
            rig.model.selectThread(7, of: document)
            #expect(document.selectedThreadID == 7)
        case .pen:
            rig.model.toggleEditing()
            await rig.wait("the editor") { document.isEditing }
        case .sourceAction:
            await rig.model.perform("doc.regenerate")
            await performed.wait(atLeast: 1)
        case .retry:
            await rig.model.perform("source.retry")
        case .revise:
            await rig.model.revise()
            #expect(rig.revised.onActions == false, "the run starts with the text shown")
        case .transcript:
            rig.model.showPreviewTranscript(at: ActionQuote(text: "I will send the recap."))
            #expect(document.layerID == NoteDocumentModel.transcriptLayerID)
            #expect(rig.model.isFullWindow)
        }
        await rig.drawn()
        #expect(!rig.model.showsFullWindowActions)
        #expect(!rig.model.actions.isTabSelected)
        #expect(!document.showsMine)
    }

    @Test("a card's Show in Transcript shows the Transcript of the same window")
    func showInTranscript() async throws {
        // A quote with a time is one the transcript can show.
        let plain = ActionCards.mail(note: FullRig.key)
        let card = ActionItem(
            key: plain.key, noteKey: plain.noteKey, kind: plain.kind, connectorID: plain.connectorID,
            title: plain.title, quote: ActionQuote(text: "I will send the recap.", startMs: 5_000),
            speaker: ActionSpeaker(name: "You", role: .self), fields: plain.fields, layout: plain.layout,
            viaLine: plain.viaLine,
            revision: plain.revision, state: plain.state, createdAt: plain.createdAt)
        let rig = try await FullRig(cards: [card])
        defer { rig.close() }
        try await rig.show()
        // My notes beside the list, under the tab: the Transcript still comes up.
        try await rig.press("My notes")
        try await rig.press("Actions")
        await rig.open()
        try #require(rig.model.showsFullWindowActions)
        try await rig.press("Show in Transcript")
        let document = try rig.document()
        await rig.wait("the Transcript") { document.layerID == NoteDocumentModel.transcriptLayerID }
        await rig.drawn()
        #expect(rig.model.isFullWindow)
        #expect(!document.showsMine)
        #expect(document.layerID == NoteDocumentModel.transcriptLayerID)
        #expect(rig.selectedSegments == ["Transcript"])

        // Back on the Notes, a reload (an edit that ended, a comment that was sent) stays on them.
        try await rig.press("Notes")
        await rig.wait("the Notes") { document.layerID == "notes" }
        // Said by itself too: a newer read of the note may win over the one below, which then applies nothing.
        #expect(document.preferredLayerID == nil)
        await rig.model.loadContent(rig.id)
        await rig.drawn()
        #expect(document.layerID == "notes")
        #expect(rig.selectedSegments == ["Notes"])
    }

    @Test("the editor is not opened again under Actions")
    func noEditorUnderActions() async throws {
        let rig = try await FullRig()
        defer { rig.close() }
        try await rig.show()
        try await rig.openOnActions()
        rig.model.beginEditing(rig.id)
        #expect(try rig.document().isEditing == false)
        // The same call does open the editor once the text is shown.
        try await rig.press("Notes")
        rig.model.beginEditing(rig.id)
        let document = try rig.document()
        await rig.wait("the editor") { document.isEditing }
    }

    @Test("a reload never puts another layer under the open editor")
    func reloadKeepsTheEditorsLayer() async throws {
        let rig = try await FullRig()
        defer { rig.close() }
        try await rig.show()
        await rig.open()
        let document = try rig.document()
        try #require(document.layerID == "notes")
        rig.model.beginEditing(rig.id)
        await rig.wait("the editor") { document.isEditing }
        document.preferredLayerID = NoteDocumentModel.transcriptLayerID
        await rig.model.loadContent(rig.id)
        #expect(document.isEditing)
        #expect(document.layerID == "notes")
    }

    @Test("on Actions the hidden transcript takes no undo of a speaker's name")
    func noSpeakerUndoOnActions() async throws {
        let rig = try await FullRig()
        defer { rig.close() }
        try await rig.show()
        await rig.open()
        try await rig.press("Transcript")
        #expect(rig.model.shownTranscript != nil)
        try await rig.press("Actions")
        #expect(rig.model.shownTranscript == nil)
    }

    // MARK: 7. Esc, ⌘[

    enum Field: CaseIterable { case text, box }

    @Test("Esc leaves a card's field first and then the note", arguments: Field.allCases)
    func escapeLeavesTheFieldFirst(_ field: Field) async throws {
        let rig = try await FullRig()
        defer { rig.close() }
        try await rig.show()
        try await rig.openOnActions()
        let key = ActionCards.key(field == .text ? "event" : "mail")
        if rig.model.actions.openKey != key { rig.model.actions.toggle(key) }
        await rig.drawn()
        let view: NSView = field == .text ? try await rig.cardText("Review") : try await rig.entryBox()
        try await rig.focus(view)
        try #require(rig.textHasKeyboard)

        try await rig.escape()
        #expect(rig.model.isFullWindow)
        #expect(!rig.textHasKeyboard)
        try await rig.escape()
        await rig.wait("the list again") { !rig.model.isFullWindow }
        #expect(rig.model.actions.isTabSelected, "the preview beside the list is on Actions")
    }

    @Test("with no field open Esc goes back at once")
    func escapeGoesBack() async throws {
        let rig = try await FullRig()
        defer { rig.close() }
        try await rig.show()
        try await rig.openOnActions()
        try await rig.escape()
        await rig.wait("the list again") { !rig.model.isFullWindow }
    }

    @Test("⌘[ goes back at once, also from a card's field")
    func commandBracketGoesBack() async throws {
        let rig = try await FullRig()
        defer { rig.close() }
        try await rig.show()
        try await rig.openOnActions()
        if rig.model.actions.openKey != ActionCards.key("event") {
            rig.model.actions.toggle(ActionCards.key("event"))
        }
        try await rig.focus(try await rig.cardText("Review"))
        try await rig.press("[", code: 33, .command)
        await rig.wait("the list again") { !rig.model.isFullWindow }
    }

    // MARK: 8. Hidden content

    @Test("while content is hidden no key and no held button approves, dismisses or changes a card")
    func hiddenCardsTakeNothing() async throws {
        let rig = try await FullRig()
        defer { rig.close() }
        try await rig.show()
        try await rig.openOnActions()
        if rig.model.actions.openKey != ActionCards.key("event") {
            rig.model.actions.toggle(ActionCards.key("event"))
        }
        await rig.drawn()
        let item = try #require(rig.model.actions.items.first { $0.key == ActionCards.key("event") })
        let presentation = rig.model.actions.content.presentation(of: item)
        let approve = try await rig.button(try #require(presentation.buttons.first { $0.id == .approve }?.title))
        let dismiss = try await rig.button(try #require(presentation.buttons.first { $0.id == .dismiss }?.title))

        rig.model.toggleHideContent()
        await rig.drawn()
        try await rig.press("\r", code: 36, .command)
        try await rig.press("\u{7F}", code: 51, .command)
        try await rig.press("\r", code: 36)
        try await rig.press(" ", code: 49)
        approve.press()
        dismiss.press()
        await rig.drawn()
        #expect(rig.model.showsFullWindowActions)

        rig.model.toggleHideContent()
        // What the keys or the buttons had done while hidden would be recorded before this.
        let mail = ActionCards.key("mail")
        try await rig.pressDismiss(of: mail)
        await rig.wait("the mail dismissed") { rig.source.calls.contains(.dismiss(mail)) }
        #expect(rig.source.calls == [.dismiss(mail)])
        try await rig.press("\r", code: 36, .command)
        await rig.wait("the event approved") { rig.source.calls.count >= 2 }
        guard case .approve(ActionCards.key("event"), _, _)? = rig.source.calls.last, rig.source.calls.count == 2
        else {
            Issue.record("\(rig.source.calls)")
            return
        }
    }

    @Test("while content is hidden a digit names nobody on a card that asks who")
    func hiddenQuestionTakesNoDigit() async throws {
        let assignee = ActionFieldID(rawValue: "assignee")
        var task = ActionCards.issue("task", note: FullRig.key)
        task.fields = [ActionField(id: assignee, label: .verbatim("Assignee"), type: .people, value: .empty)]
        task.questions = [
            ActionQuestion(
                kind: .owner, field: assignee, candidates: [ActionSpeaker.Candidate(id: "1", name: "Ola Nowak")])
        ]
        task.state = .needsYou
        let rig = try await FullRig(cards: [task, ActionCards.mail(note: FullRig.key)])
        defer { rig.close() }
        try await rig.show()
        try await rig.openOnActions()
        if rig.model.actions.openKey != task.key { rig.model.actions.toggle(task.key) }
        await rig.drawn()

        rig.model.toggleHideContent()
        await rig.drawn()
        try await rig.press("1", code: 18)
        rig.model.toggleHideContent()
        let mail = ActionCards.key("mail")
        try await rig.pressDismiss(of: mail)
        await rig.wait("the mail dismissed") { rig.source.calls.contains(.dismiss(mail)) }
        #expect(rig.source.calls == [.dismiss(mail)])

        try await rig.press("1", code: 18)
        await rig.wait("the person named") { rig.source.calls.count >= 2 }
        let person = ActionPerson(name: "Ola Nowak", speakerID: "1")
        #expect(rig.source.calls == [.dismiss(mail), .edit(task.key, assignee, .people([person]))])
    }

    // MARK: A countdown on the way over

    @Test("a countdown started beside the list goes on in the full window, with one write")
    func countdownGoesToTheFullWindow() async throws {
        let event = ActionCards.key("event")
        let clock = TestClock()
        let origin = Date()
        let rig = try await FullRig(
            cards: [ActionCards.event(note: FullRig.key), ActionCards.mail(note: FullRig.key)], countdown: clock,
            origin: origin)
        defer { rig.close() }
        rig.source.holdDeadline = origin.addingTimeInterval(8)
        try await rig.show()
        try await rig.press("Actions")
        if rig.model.actions.openKey != event { rig.model.actions.toggle(event) }
        await rig.drawn()
        let item = try #require(rig.model.actions.items.first { $0.key == event })
        let presentation = rig.model.actions.content.presentation(of: item)
        try await rig.press(try #require(presentation.buttons.first { $0.id == .approve }?.title))
        func isHolding() -> Bool {
            guard case .holding = rig.model.actions.items.first(where: { $0.key == event })?.state else { return false }
            return true
        }
        await rig.wait("the countdown") { isHolding() }

        try await rig.press("Open")
        await rig.wait("the full window on Actions") { rig.model.showsFullWindowActions }
        _ = try await rig.button(ActionStrings.buttonUndo)
        #expect(isHolding())
        // After a click the next card opens; back on the one that counts down, where a key has nothing to approve.
        if rig.model.actions.openKey != event { rig.model.actions.toggle(event) }
        await rig.drawn()
        try await rig.press("\r", code: 36, .command)
        await clock.waitForSleepers(1, dueWithin: .seconds(1))
        clock.advance(by: .seconds(30))
        // A second write of the event would be recorded before this.
        let mail = ActionCards.key("mail")
        try await rig.pressDismiss(of: mail)
        await rig.wait("the mail dismissed") { rig.source.calls.contains(.dismiss(mail)) }
        guard case .approve(event, _, _)? = rig.source.calls.first, rig.source.calls.dropFirst() == [.dismiss(mail)]
        else {
            Issue.record("\(rig.source.calls)")
            return
        }
    }

    @Test("a closed card's Dismiss and its Undo work in the full window, and Dismiss not while content is hidden")
    func closedCardDismissAndUndo() async throws {
        let rig = try await FullRig()
        defer { rig.close() }
        try await rig.show()
        try await rig.openOnActions()
        if let open = rig.model.actions.openKey { rig.model.actions.toggle(open) }
        await rig.drawn()
        let event = ActionCards.key("event")
        let title = try rig.heading(of: event)
        let dismiss = try await rig.button("\(ActionStrings.buttonDismiss), \(title)")

        rig.model.toggleHideContent()
        await rig.drawn()
        dismiss.press()
        rig.model.toggleHideContent()
        // A dismissal made while hidden would be recorded before this one.
        let mail = ActionCards.key("mail")
        try await rig.pressDismiss(of: mail)
        await rig.wait("the mail dismissed") { rig.source.calls.contains(.dismiss(mail)) }
        #expect(rig.source.calls == [.dismiss(mail)])

        try await rig.press("\(ActionStrings.buttonDismiss), \(title)")
        await rig.wait("the event dismissed") { rig.source.calls.count >= 2 }
        try await rig.press("\(ActionStrings.buttonUndo), \(title)")
        await rig.wait("the event back") { rig.source.calls.count >= 3 }
        #expect(rig.source.calls == [.dismiss(mail), .dismiss(event), .restore(event)])
        #expect(rig.model.showsFullWindowActions)
        #expect(rig.model.actions.openKey == nil, "the card stayed closed")
    }

    @Test("Undo of a countdown goes on working while content is hidden")
    func hiddenCountdownKeepsUndo() async throws {
        var item = ActionCards.event(note: FullRig.key)
        item.state = .holding(until: .distantFuture)
        let rig = try await FullRig(cards: [ActionCards.mail(note: FullRig.key), item])
        defer { rig.close() }
        try await rig.show()
        try await rig.openOnActions()
        rig.model.actions.toggle(item.key)
        await rig.drawn()
        let undo = try await rig.button(ActionStrings.buttonUndo)
        rig.model.toggleHideContent()
        await rig.drawn()
        undo.press()
        await rig.wait("the Undo") { !rig.source.calls.isEmpty }
        #expect(rig.source.calls == [.undo(item.key)])
    }
}
