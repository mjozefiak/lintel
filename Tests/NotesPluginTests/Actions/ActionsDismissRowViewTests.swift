#if DEBUG
import AppKit
import LintelKit
import LintelTestSupport
import LintelTestWindows
import LintelUI
import SwiftUI
import Testing

@testable import NotesPlugin

/// The Notes section over one meeting with two closed cards, in a window off the screen. Clicks are real mouse events
/// sent to that window, so what lies over a button takes them.
@MainActor
private final class DismissRig {
    private final class KeyPanel: OffScreenPanel {
        override var canBecomeKey: Bool { true }
    }

    let model: NotesWorkspaceModel
    let source = ScriptedActionSource()
    let clock = TestClock()
    let width: CGFloat
    private let window: KeyPanel
    private let host: NSHostingView<AnyView>

    /// Polish words, the longer of the two languages, in what the cards say.
    static let title = "Przygotować zestawienie poziomów usług dla zespołu"

    static var cards: [ActionItem] {
        var event = ActionCards.event()
        event.title = title
        // The heading of the row is what the title field holds.
        if let field = event.fields.firstIndex(where: { $0.id.rawValue == "title" }) {
            event.fields[field].value = .text(title)
        }
        return [event, ActionCards.mail()]
    }

    let event = ActionCards.key("event")

    init(width: CGFloat, textSize: TextSize, open: ActionKey? = nil) async throws {
        _ = NSApplication.shared
        self.width = width
        let summary = Fixtures.summary("meetings", "one", secondsAgo: 60, title: "Planning")
        let notes = ScriptedNoteSource("meetings", items: [summary])
        notes.contents = [
            summary.id: NoteContent(
                summary: summary,
                layers: [NoteLayer(id: "notes", author: .agent, markdown: "Ship it.", version: "1")])
        ]
        source.put(Self.cards, for: ActionCards.note)
        source.waiting = Self.cards.count
        let actions = source
        model = NotesWorkspaceModel(
            environment: .init(
                library: NoteLibrary(box: SourceBox([notes])), pasteboard: RecordingPasteboard(), now: clock.date(),
                clock: clock, actionSources: { [actions] }))
        model.animationsDisabled = true
        await model.refresh()
        model.select(row: .live(ActionCards.note))
        await model.loadPreview(.live(ActionCards.note))

        let size = NSSize(width: width, height: 2_600)
        host = NSHostingView(rootView: AnyView(NotesSectionView(model: model).lintelTextSize(textSize)))
        host.sizingOptions = []
        window = KeyPanel(
            contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setContentSize(size)
        window.showAsKey()

        let listed = await pollUntil("the meeting's actions") { self.model.actions.loadedNote == ActionCards.note }
        try #require(listed)
        model.actions.selectTab(true)
        if let open {
            if model.actions.openKey != open { model.actions.toggle(open) }
        } else if let first = model.actions.openKey {
            model.actions.toggle(first)
        }
        await drain()
    }

    func close() {
        window.contentView = nil
        window.close()
    }

    func drain() async {
        var turns = 0
        _ = await pollUntil("thirty turns of the run loop", every: .milliseconds(5)) {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            turns += 1
            return turns >= 30
        }
    }

    var elements: [StartElement] {
        _ = NSApplication.shared.perform(
            NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true as NSNumber,
            with: "AXEnhancedUserInterface" as NSString)
        host.layoutSubtreeIfNeeded()
        return StartElement(object: host).andBelow
    }

    var buttons: [StartElement] { elements.filter { $0.role == "AXButton" } }

    func button(_ name: String) async throws -> StartElement {
        var found: StartElement?
        _ = await pollUntil("the button \(name)") {
            found = buttons.first { $0.names.contains(name) }
            return found != nil
        }
        return try #require(found, "\(buttons.map(\.names))")
    }

    /// Where the button is, in the window's points.
    func frame(_ name: String) async throws -> CGRect {
        window.convertFromScreen(try await button(name).frame)
    }

    /// The closed row's own button, which opens the card.
    func openName(_ key: ActionKey) throws -> String {
        let item = try #require(model.actions.content.items.first { $0.key == key })
        return model.actions.content.presentation(of: item).accessibilityRow
    }

    func heading(of card: ActionItem) -> String { model.actions.content.presentation(of: card).title }

    func dismissName(_ title: String) -> String { "\(ActionStrings.buttonDismiss), \(title)" }
    func undoName(_ title: String) -> String { "\(ActionStrings.buttonUndo), \(title)" }

    /// A press and its release with nothing between them, so how long the button is down does not follow the load of
    /// the run: the line beside Dismiss is a tap gesture, and a press held for a second is no tap.
    func click(_ point: CGPoint) async {
        await SharedMouse.hold {
            window.takeKey()
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let event = NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
                {
                    window.sendEvent(event)
                }
            }
            await drain()
        }
    }

    func state(_ key: ActionKey) -> ActionState? { model.actions.content.items.first { $0.key == key }?.state }

    /// The writes asked of the calendar, mail and tracker stand-ins, far past every countdown, second by second.
    func writes() async -> [ScriptedActionSource.Call] {
        await drain()
        for _ in 0..<12 {
            clock.advance(by: .seconds(1))
            await drain()
        }
        return source.calls
    }

    func hide() async {
        model.hidesContent = true
        _ = await pollUntil("the cards drawn hidden") {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            return !elements.flatMap(\.names).contains { $0.contains(Self.title) }
        }
        await drain()
    }
}

extension StartElement {
    /// In the screen's points, the origin at the bottom.
    fileprivate var frame: CGRect {
        (object as? any NSAccessibilityElementProtocol)?.accessibilityFrame() ?? .null
    }
}

extension CGRect {
    fileprivate var middle: CGPoint { CGPoint(x: midX, y: midY) }
}

/// Where the section is drawn: beside a rail in a 600 pt window, beside the sidebar in an 880 pt one, and in a window
/// a tiling window manager made about 310 pt wide.
struct DismissPlace: Sendable, CustomTestStringConvertible {
    let width: CGFloat
    let textSize: TextSize
    var testDescription: String { "\(Int(width)) pt, \(textSize.rawValue)" }

    static let all = [544, 660, 254].flatMap { width in
        [TextSize.medium, .extraLarge].map { DismissPlace(width: CGFloat(width), textSize: $0) }
    }
}

@MainActor
@Suite("Notes: Dismiss on a closed action card, drawn (LIN-144)", .serialized, .timeLimit(.minutes(3)))
struct ActionsDismissRowViewTests {
    @Test(
        "one click dismisses, the second in the same place does nothing, and no row moves",
        arguments: DismissPlace.all)
    func clickTwice(place: DismissPlace) async throws {
        let rig = try await DismissRig(width: place.width, textSize: place.textSize)
        defer { rig.close() }
        let title = DismissRig.title
        let dismiss = try await rig.frame(rig.dismissName(title))
        let next = try await rig.frame(rig.openName(ActionCards.key("mail")))
        let openName = try rig.openName(rig.event)

        await rig.click(dismiss.middle)
        #expect(await pollUntil("the card dismissed") { rig.state(rig.event) == .dismissed })
        let undo = try await rig.frame(rig.undoName(title))
        #expect(!undo.contains(dismiss.middle), "Undo \(undo) stands where Dismiss was \(dismiss)")
        #expect(try await rig.frame(rig.openName(ActionCards.key("mail"))) == next, "the next row moved")
        #expect(!rig.buttons.contains { $0.names.contains(openName) })

        await rig.click(dismiss.middle)
        #expect(rig.model.actions.openKey == nil)
        #expect(await rig.writes() == [.dismiss(rig.event)])

        await rig.click(undo.middle)
        #expect(await pollUntil("the card back") { rig.state(rig.event) == .ready })
        #expect(rig.model.actions.openKey == nil, "closed, as it was")
        #expect(try await rig.frame(rig.dismissName(title)) == dismiss)
        #expect(try await rig.frame(rig.openName(ActionCards.key("mail"))) == next)
        #expect(await rig.writes() == [.dismiss(rig.event), .restore(rig.event)])
    }

    @Test(
        "the row's two buttons stay inside the window, apart, and Dismiss is at least a button high",
        arguments: DismissPlace.all)
    func layout(place: DismissPlace) async throws {
        let rig = try await DismissRig(width: place.width, textSize: place.textSize)
        defer { rig.close() }
        for card in DismissRig.cards {
            let open = try await rig.frame(rig.openName(card.key))
            let dismiss = try await rig.frame(rig.dismissName(rig.heading(of: card)))
            for frame in [open, dismiss] {
                #expect(frame.minX >= 0 && frame.maxX <= place.width, "\(frame) in \(place.width)")
            }
            #expect(open.intersection(dismiss).width < 1 || open.intersection(dismiss).height < 1, "\(open) \(dismiss)")
            #expect(dismiss.height >= LintelButtonMetrics.height(place.textSize) - 1, "\(dismiss)")
            // Beside the header it is at the right of it; on its own line under it, at the right end.
            if dismiss.maxY <= open.minY + 1 {
                #expect(abs(dismiss.maxX - open.maxX) <= 2, "\(open) \(dismiss)")
            } else {
                #expect(dismiss.minX >= open.maxX - 1, "\(open) \(dismiss)")
            }
        }
    }

    @Test("a click on the line beside Dismiss opens the card: no dead strip")
    func theRest() async throws {
        let rig = try await DismissRig(width: 660, textSize: .medium)
        defer { rig.close() }
        let open = try await rig.frame(rig.openName(rig.event))
        let dismiss = try await rig.frame(rig.dismissName(DismissRig.title))
        // Between the two, where only the thin line is drawn.
        await rig.click(CGPoint(x: (open.maxX + dismiss.minX) / 2, y: open.midY))
        #expect(rig.model.actions.openKey == rig.event)
        #expect(await rig.writes() == [])
    }

    @Test("with the content hidden Dismiss does nothing, clicked or pressed by a held element")
    func hidden() async throws {
        let rig = try await DismissRig(width: 660, textSize: .medium)
        defer { rig.close() }
        let held = try await rig.button(rig.dismissName(DismissRig.title))
        let dismiss = try await rig.frame(rig.dismissName(DismissRig.title))
        await rig.hide()
        held.press()
        await rig.click(dismiss.middle)
        #expect(await rig.writes() == [])
        #expect(rig.state(rig.event) == .ready)
    }

    @Test(
        "on an open card Dismiss is at the right end, or under the other buttons with room between",
        arguments: DismissPlace.all)
    func openCard(place: DismissPlace) async throws {
        let rig = try await DismissRig(width: place.width, textSize: place.textSize, open: ActionCards.key("event"))
        defer { rig.close() }
        let item = try #require(rig.model.actions.content.items.first { $0.key == rig.event })
        let buttons = rig.model.actions.content.presentation(of: item).buttons
        let approveTitle = try #require(buttons.first { $0.id == .approve }?.title)
        let approve = try await rig.frame(approveTitle)
        let dismiss = try await rig.frame(ActionStrings.buttonDismiss)
        #expect(dismiss.minX >= 0 && dismiss.maxX <= place.width, "\(dismiss) in \(place.width)")
        #expect(approve.minX >= 0 && approve.maxX <= place.width, "\(approve) in \(place.width)")
        if abs(dismiss.midY - approve.midY) < 2 {
            #expect(dismiss.minX - approve.maxX >= 24, "\(approve) \(dismiss)")
        } else {
            // The window's origin is at the bottom: under is smaller.
            #expect(approve.minY - dismiss.maxY >= 24, "\(approve) \(dismiss)")
            #expect(dismiss.minX - approve.minX > 0, "\(approve) \(dismiss)")
        }
    }

    @Test("VoiceOver reads the card before its Dismiss, named after the card")
    func voiceOverOrder() async throws {
        let rig = try await DismissRig(width: 660, textSize: .medium)
        defer { rig.close() }
        let names = [
            try rig.openName(rig.event), rig.dismissName(DismissRig.title),
            try rig.openName(ActionCards.key("mail")), rig.dismissName("Recap"),
        ]
        _ = try await rig.button(names[3])
        let read = rig.buttons.compactMap { button in names.first { button.names.contains($0) } }
        #expect(read == names)
    }
}
#endif
