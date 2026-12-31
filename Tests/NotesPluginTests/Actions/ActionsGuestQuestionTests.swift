import AppKit
import Foundation
import LintelKit
import LintelUI
import SwiftUI
import Testing

@testable import NotesPlugin

/// An event with nobody on it asks who it is with (LIN-124): where the card says it, how it is answered and taken
/// back, and that the button that approves answers nothing.
@MainActor
@Suite("Notes: an event that asks who it is with", .serialized, .timeLimit(.minutes(1)))
struct ActionsGuestQuestionTests {
    private let key = ActionCards.key("event")
    private let when = ActionFieldID(rawValue: "when")
    private let guests = ActionFieldID(rawValue: "guests")

    /// A calendar event with no guests, as the source gives it: asking, or with the answer "No guests".
    private func event(asksDay: Bool = false, answered: Bool = false, leftOut: [String] = []) -> ActionItem {
        let start = Date(timeIntervalSinceReferenceDate: 3_600)
        var item = ActionItem(
            key: key, noteKey: ActionCards.note, kind: .event, connectorID: ConnectorID(rawValue: "calendar.mac"),
            title: "Review", quote: ActionQuote(text: "Let us look at it."),
            speaker: ActionSpeaker(name: "You", role: .self),
            fields: [
                ActionField(
                    id: when, label: .verbatim("When"), type: .timeRange,
                    value: .timeRange(ActionTimeRange(start: start, end: start + 1_800)), isRequired: true),
                ActionField(id: guests, label: .verbatim("Guests"), type: .people, value: .people([])),
            ],
            layout: .native(.event), viaLine: "Via", revision: "1", state: .needsYou,
            createdAt: Date(timeIntervalSinceReferenceDate: 0))
        var questions: [ActionQuestion] = []
        if !answered { questions.append(ActionQuestion(kind: .emptyGuestList, field: guests, leftOut: leftOut)) }
        if asksDay { questions.append(ActionQuestion(kind: .unconfirmedDate, field: when)) }
        item.questions = questions
        item.hasNoGuestsAnswer = answered
        item.state = questions.isEmpty ? .ready : .needsYou
        return item
    }

    private func presentation(_ item: ActionItem) -> ActionCardPresentation {
        ActionCardPresentation(item, ActionsModel().context(of: item))
    }

    private func open(_ item: ActionItem) async -> (ActionsRig, Task<Void, Never>) {
        let rig = ActionsRig()
        rig.source.put([item], for: ActionCards.note)
        let task = await rig.follow(ActionCards.note)
        await rig.model.selectTab(true)?.value
        return (rig, task)
    }

    @Test("while it asks, nothing on the card or in the list says No guests")
    func saysNoGuestsNowhere() {
        let asking = presentation(event())
        #expect(asking.guestsLine == nil)
        #expect(asking.subline.hasSuffix(ActionStrings.guestsWhomShort))
        #expect(asking.spokenSubline.hasSuffix(ActionStrings.guestsWhomShort))
        #expect(!asking.subline.contains(ActionStrings.noGuests))
        #expect(asking.accessibilityRow.contains(ActionStrings.guestsWhomShort))

        let answered = presentation(event(answered: true))
        #expect(answered.guestsLine == ActionStrings.noGuests)
        #expect(answered.subline.hasSuffix(ActionStrings.noGuests))
        #expect(!answered.subline.contains(ActionStrings.guestsWhomShort))
    }

    @Test("the question stands at the guests, after whom Lintel left out, with its answer under it")
    func askedAtTheField() {
        let context = ActionsModel().context(of: event(asksDay: true))
        #expect(context.fieldQuestions[guests] == ActionStrings.guestsWhom)
        #expect(context.fieldQuestions[when] != nil)
        #expect(context.noGuestsFields == [guests])
        #expect(context.confirmableFields.contains(guests) == false)

        let named = ActionsModel().context(of: event(leftOut: ["Kasia"]))
        #expect(
            named.fieldQuestions[guests] == "\(ActionStrings.guestsLeftOut("Kasia")) \(ActionStrings.guestsWhom)")
    }

    @Test("the button that approves answers nothing: the click goes to the guests and sends nothing")
    func approvingAnswersNothing() async throws {
        let (rig, task) = await open(event())
        rig.model.cardHandlers(key).approve()
        #expect(rig.model.content.contexts[key]?.askedClick?.field == guests)
        #expect(rig.source.calls.isEmpty)
        task.cancel()
    }

    @Test("No Guests and its undo are the source's answer, and the card takes what comes back")
    func answeredAndTakenBack() async throws {
        let (rig, task) = await open(event())
        await rig.model.answerNoGuests(true, on: key)?.value
        #expect(rig.model.items.first?.hasNoGuestsAnswer == true)
        #expect(rig.model.items.first?.state == .ready)
        await rig.model.answerNoGuests(false, on: key)?.value
        #expect(rig.model.items.first?.questions.map(\.kind) == [.emptyGuestList])
        #expect(rig.source.calls == [.answerNoGuests(key, true), .answerNoGuests(key, false)])
        task.cancel()
    }

    @Test("No Guests and the cross that takes it back are buttons of the card", arguments: [false, true])
    func theButtons(hidden: Bool) throws {
        for answered in [false, true] {
            var said: [Bool] = []
            var handlers = ActionCardHandlers()
            handlers.answerNoGuests = { said.append($0) }
            let shown = presentation(event(answered: answered))
            let name = answered ? ActionStrings.guestsNoneUndo : ActionStrings.guestsNoneAnswer
            let other = answered ? ActionStrings.guestsNoneAnswer : ActionStrings.guestsNoneUndo
            let names = press(name, on: shown, handlers: handlers, hidden: hidden)
            #expect(!names.contains(other), "answered \(answered)")
            // Hidden content takes no answer, whatever presses the button.
            #expect(said == (hidden ? [] : [!answered]), "answered \(answered)")
        }
    }

    /// Presses the button called `name` as VoiceOver does; answers every name the card's body has. Drawn and read in
    /// one turn of the main actor: the flag is the process's, so no other suite can take it back in between.
    private func press(
        _ name: String, on presentation: ActionCardPresentation, handlers: ActionCardHandlers, hidden: Bool
    ) -> [String] {
        func assistive(_ on: Bool) {
            _ = NSApplication.shared.perform(
                NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: on as NSNumber,
                with: "AXEnhancedUserInterface" as NSString)
        }
        assistive(true)
        defer { assistive(false) }
        let host = NSHostingView(
            rootView: ActionCardBody(presentation: presentation, handlers: handlers)
                .environment(\.notesContentHidden, hidden))
        let window = NSWindow(
            contentRect: NSRect(x: -20_000, y: -20_000, width: 600, height: 1_200), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer {
            window.contentView = nil
            window.close()
        }
        host.layoutSubtreeIfNeeded()
        let elements = StartElement(object: host).andBelow
        let buttons = elements.filter { $0.names.contains(name) }
        #expect(!buttons.isEmpty, "no button \(name)")
        buttons.first?.press()
        return elements.flatMap(\.names)
    }
}
