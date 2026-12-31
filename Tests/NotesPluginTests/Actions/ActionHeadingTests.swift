#if DEBUG
import AppKit
import LintelKit
import LintelTestSupport
import LintelUI
import SwiftUI
import Testing

@testable import NotesPlugin

/// The heading of a card: what will be sent, or was (an event's or a task's title, a mail's subject).
private enum Headed: String, CaseIterable, Sendable {
    case mail, event, task

    static let detected = "Detected zebra"
    static let written = "Written walrus"

    var fieldID: ActionFieldID { ActionFieldID(rawValue: self == .mail ? "subject" : "title") }

    /// The card whose title field holds `value`, under the title of the detection `detected`.
    func card(_ value: ActionValue = .text(Headed.written), detected: String = Headed.detected) -> ActionItem {
        var item: ActionItem =
            switch self {
            case .mail: ActionCards.mail()
            case .event: ActionCards.event()
            case .task: ActionCards.issue()
            }
        item.title = detected
        if let index = item.fields.firstIndex(where: { $0.id == fieldID }) { item.fields[index].value = value }
        return item
    }
}

@MainActor
private func presentation(_ item: ActionItem) -> ActionCardPresentation {
    ActionCardPresentation(item, ActionsFixtures.context("Jira"))
}

/// Everything that draws the heading of a card, over that card.
private enum HeadedView: String, CaseIterable, Sendable {
    case header, card, closedRow, inbox, popover, start

    @MainActor func view(_ item: ActionItem) -> AnyView {
        switch self {
        case .header: AnyView(ActionCardHeader(presentation: presentation(item)))
        case .card: AnyView(ActionCardView(item: item, context: ActionsFixtures.context("Jira")))
        case .closedRow: AnyView(ActionRow(presentation: presentation(item), isOpen: false, handlers: .init()) {})
        case .inbox:
            AnyView(
                ActionsInboxView(
                    content: ActionsInboxContent(
                        groups: [.init(id: item.noteKey, title: "Planning", items: [item])],
                        contexts: [item.key: ActionsFixtures.context("Jira")], selected: item.key)))
        case .popover: AnyView(TaskActionPopover(presentation: presentation(item)))
        case .start:
            AnyView(
                StartActionsView(
                    block: .ready(nil), items: [item], filtered: nil, isNarrow: false,
                    presentation: { presentation($0) }, shown: { $0 }, way: { _ in .draft(isEnabled: true) },
                    addressNote: { _ in nil }, open: { _ in }, openDraft: { _ in }, showAll: {}, openInbox: nil,
                    retry: {}))
        }
    }
}

/// What VoiceOver reads of a view in a window that is never shown.
@MainActor
private func spoken(_ view: AnyView) -> String {
    _ = NSApplication.shared
    _ = NSApplication.shared.perform(
        NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true as NSNumber,
        with: "AXEnhancedUserInterface" as NSString)
    let size = NSSize(width: 800, height: 900)
    let host = NSHostingView(rootView: view)
    let window = NSWindow(
        contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size), styleMask: [.borderless],
        backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    host.frame = NSRect(origin: .zero, size: size)
    host.layoutSubtreeIfNeeded()
    defer {
        window.contentView = nil
        window.close()
    }
    return StartElement(object: host).andBelow.flatMap(\.names).joined(separator: "\n")
}

/// What a view draws: the words on screen, which an element's own label hides from VoiceOver.
@MainActor
private func picture(_ view: AnyView) throws -> Data {
    let renderer = ImageRenderer(content: view.frame(width: 800))
    return try #require(renderer.nsImage?.tiffRepresentation)
}

@MainActor
@Suite("Notes: the heading of an action card follows its title", .serialized, .timeLimit(.minutes(2)))
struct ActionHeadingTests {
    @Test("the heading is the event's or the task's title and the mail's subject", arguments: Headed.allCases)
    private func followsTheField(kind: Headed) {
        #expect(presentation(kind.card()).title == Headed.written)
    }

    @Test(
        "an empty field, or one with spaces alone, leaves the title of the detection", arguments: Headed.allCases,
        [ActionValue.empty, .text(""), .text("   "), .text(" \t\n")])
    private func blank(kind: Headed, value: ActionValue) {
        #expect(presentation(kind.card(value)).title == Headed.detected)
    }

    @Test("only the field of the card's own kind counts, and a card of another kind keeps its title")
    func otherFieldsAndKinds() {
        let other = { (id: String) in
            ActionField(
                id: ActionFieldID(rawValue: id), label: .verbatim(id), type: .text, value: .text("Other otter"))
        }
        for (kind, id) in [(Headed.mail, "title"), (.event, "subject"), (.task, "subject")] {
            var item = kind.card(.empty)
            item.fields.append(other(id))
            #expect(presentation(item).title == Headed.detected, "\(kind)")
        }
        for kind in [ActionKind.message, .tool, .record] {
            var item = Headed.task.card()
            item.kind = kind
            item.fields.append(other("subject"))
            #expect(presentation(item).title == Headed.detected, "\(kind.rawValue)")
        }
    }

    @Test("counting down, sent, failed, dismissed or back after Undo, it is the title the card holds")
    func everyState() {
        let states: [ActionState] = [
            .holding(until: .distantFuture), .running,
            .done(ActionReceiptSummary(line: "Added", completedAt: .distantPast)), .dismissed, .failed(.offline),
            .unknownOutcome, .ready, .needsYou,
        ]
        for state in states {
            var item = Headed.event.card()
            item.state = state
            #expect(presentation(item).title == Headed.written, "\(state)")
        }
    }

    @Test("the row VoiceOver reads names the card by its heading", arguments: Headed.allCases)
    private func accessibilityRow(kind: Headed) {
        let row = presentation(kind.card()).accessibilityRow
        #expect(row.contains(Headed.written), "\(row)")
        #expect(!row.contains(Headed.detected), "\(row)")
    }

    @Test(
        "every view draws the heading, not the title of the detection", arguments: HeadedView.allCases,
        Headed.allCases)
    private func drawn(view: HeadedView, kind: Headed) throws {
        #expect(
            try picture(view.view(kind.card(detected: "Detected zebra")))
                == picture(view.view(kind.card(detected: "Quite another ibis"))))
        // The same two titles do change the picture where the field is empty: the view draws a heading at all.
        #expect(
            try picture(view.view(kind.card(.empty, detected: "Detected zebra")))
                != picture(view.view(kind.card(.empty, detected: "Quite another ibis"))))
    }

    @Test("VoiceOver hears the heading in every view", arguments: HeadedView.allCases, Headed.allCases)
    private func heard(view: HeadedView, kind: Headed) {
        let words = spoken(view.view(kind.card()))
        #expect(words.contains(Headed.written), "\(words)")
        #expect(!words.contains(Headed.detected), "\(words)")
    }

    @Test("Dismiss of a closed row is named by the heading", arguments: Headed.allCases)
    private func dismissButton(kind: Headed) {
        let words = spoken(HeadedView.closedRow.view(kind.card()))
        #expect(words.contains("\(ActionStrings.buttonDismiss), \(Headed.written)"), "\(words)")
    }

    @Test("Undo of a row dismissed in place is named by the heading", arguments: Headed.allCases)
    private func undoButton(kind: Headed) {
        var item = kind.card()
        item.state = .dismissed
        let row = ActionRow(
            presentation: presentation(item), isOpen: false, handlers: .init(), before: presentation(kind.card())
        ) {}
        let words = spoken(AnyView(row))
        #expect(words.contains("\(ActionStrings.buttonUndo), \(Headed.written)"), "\(words)")
    }

    @Test("Start's button that opens the draft says the subject")
    func startDraftButton() {
        let words = spoken(HeadedView.start.view(Headed.mail.card()))
        #expect(words.contains("\(ActionStrings.buttonOpenAsDraft), \(Headed.written)"), "\(words)")
    }

    @Test("the mark after a task says the heading")
    func taskMark() {
        let item = Headed.task.card()
        let words = spoken(AnyView(TaskActionMark(presentation: presentation(item))))
        let status = presentation(item).status.text
        #expect(words.contains(ActionStrings.markLabel(title: Headed.written, status: status)), "\(words)")
    }

    @Test("Hide content masks the heading on Start, on screen and for VoiceOver")
    func hiddenOnStart() throws {
        let view = { (item: ActionItem) in
            AnyView(
                StartActionsView(
                    block: .ready(nil), items: [item], filtered: nil, isNarrow: false,
                    presentation: { presentation($0) }, shown: { _ in "••••••" },
                    way: { _ in .draft(isEnabled: true) }, addressNote: { _ in nil }, open: { _ in },
                    openDraft: { _ in }, showAll: {}, openInbox: nil, retry: {}))
        }
        #expect(!spoken(view(Headed.mail.card())).contains(Headed.written))
        #expect(
            try picture(view(Headed.mail.card()))
                == picture(view(Headed.mail.card(.text("Quite another ibis")))))
    }

    @Test("while the title is typed the heading follows, and no card moves or closes")
    func typing() async {
        let rig = ActionsRig()
        let cards = [Headed.mail.card(), Headed.event.card(), Headed.task.card()]
        rig.source.put(cards, for: ActionCards.note)
        let task = await rig.follow(ActionCards.note)
        defer { task.cancel() }
        rig.model.selectTab(true)
        let key = cards[1].key
        if rig.model.content.openKey != key { rig.model.toggle(key) }
        let gate = Gate()
        gate.hold(next: 1)
        rig.source.saveGate = gate
        let heading = { rig.model.content.items.first { $0.key == key }.map { presentation($0).title } }

        let title = Headed.event.fieldID
        let saving = rig.model.change(key, .field(title, .text("Typed tapir")))
        #expect(heading() == "Typed tapir", "before it is stored")
        rig.model.change(key, .field(title, .empty))
        #expect(heading() == Headed.detected)
        rig.model.change(key, .field(title, .text("Typed heron")))
        #expect(heading() == "Typed heron")
        #expect(rig.model.content.items.map(\.key) == cards.map(\.key))
        #expect(rig.model.content.openKey == key)

        // The save must have reached the gate, or the release finds nobody to let through.
        await gate.held.wait(atLeast: 1)
        gate.release()
        await saving?.value
        #expect(heading() == "Typed heron")
    }

    @Test("a change that was never stored does not rename a card that went out elsewhere")
    func sentElsewhere() async {
        let rig = ActionsRig()
        rig.source.put([Headed.event.card()], for: ActionCards.note)
        let task = await rig.follow(ActionCards.note)
        defer { task.cancel() }
        let key = Headed.event.card().key
        rig.source.failingEdits = [Headed.event.fieldID]
        await rig.model.change(key, .field(Headed.event.fieldID, .text("Never sent newt")))?.value
        let heading = { rig.model.content.items.first.map { presentation($0).title } }
        #expect(heading() == "Never sent newt", "it is still to be stored")

        rig.source.changeElsewhere(key) {
            $0.state = .done(ActionReceiptSummary(line: "Added", completedAt: .distantPast))
        }
        await waitUntil { if case .done? = rig.model.content.items.first?.state { true } else { false } }
        #expect(heading() == Headed.written)
    }
}
#endif
