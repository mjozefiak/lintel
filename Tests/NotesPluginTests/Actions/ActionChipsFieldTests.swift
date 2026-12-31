import AppKit
import LintelKit
import LintelUI
import SwiftUI
import Testing

@testable import NotesPlugin

/// The field of a card that holds its people as chips (LIN-147).
@MainActor @Suite("Action card chips field", .serialized)
struct ActionChipsFieldTests {
    private static let usual = "ola.sund@example.com"
    private static let long = "aleksandra.wisniewska-kowalczyk@przedsiebiorstwo-handlowe-nordlys.example"

    /// A form with one people field, as wide as a card of a window `window` pt wide leaves it: the gallery's 16 pt
    /// on each side and the card's own padding.
    private func form(window: CGFloat, _ size: TextSize, _ people: [ActionPerson]) -> some View {
        let item = ActionsFixtures.item(
            "chips", kind: .mail, connector: "google", title: "Recap", quote: "Recap.",
            speaker: ActionsFixtures.you,
            fields: [ActionsFixtures.field("to", "To", "Do", .people, .people(people), required: true)],
            via: "Sends.")
        let presentation = ActionCardPresentation(item, ActionsFixtures.mailContext())
        return ActionFieldsForm(presentation: presentation, handlers: ActionCardHandlers())
            .lintelTextSize(size)
            .frame(width: window - 32 - 2 * LintelSpacing.l * size.scale)
    }

    /// The height the view takes when it is offered `offered` pt of it.
    private func height(_ view: some View, offered: CGFloat = 10_000) -> CGFloat {
        NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: 10_000, height: offered)).height
    }

    /// A column offers a flexible row less than it needs; a box that accepted it let the chips stick out of it.
    @Test(
        "the box is as tall as its chips, also where it is offered less",
        arguments: [CGFloat(330), 600], [TextSize.medium, .extraLarge])
    func theBoxHoldsItsChips(window: CGFloat, size: TextSize) {
        let chosen: [[ActionPerson]] = [
            [ActionPerson(name: "Jonas Vik")],
            [
                ActionPerson(name: "Ola Sund", address: Self.usual), ActionPerson(name: "Jonas Vik"),
                ActionPerson(name: Self.long, address: Self.long),
            ],
        ]
        for people in chosen {
            let view = form(window: window, size, people)
            let whole = height(view)
            for offered in [0, 24, whole / 2] {
                #expect(height(view, offered: offered) == whole, "\(people.count) chips, offered \(offered) pt")
            }
        }
    }

    /// The lines an address takes in `width` pt: its height over the height of one line.
    private func lines(of address: String, width: CGFloat, _ size: TextSize) -> Int {
        func tall(_ view: ActionAddressText) -> CGFloat {
            height(view.font(size.lintelFont(.supporting)).lintelTextSize(size).frame(width: width))
        }
        let one = tall(ActionAddressText(address: "a@b", form: .whole))
        return Int((tall(ActionAddressText(address: address)) / one).rounded())
    }

    /// "@example.com" in the supporting font is about 86 pt wide at Medium and 112 pt at Extra Large.
    @Test(
        "an address takes one line, two, or more for a domain longer than the line",
        arguments: [TextSize.medium, .extraLarge])
    func addressLines(size: TextSize) {
        let scale = size.scale
        #expect(lines(of: Self.usual, width: 400, size) == 1)
        #expect(lines(of: Self.usual, width: 110 * scale, size) == 2)
        // Narrower than the domain: it breaks before its dot and is not cut.
        #expect(lines(of: Self.usual, width: 70 * scale, size) == 3)
        // Only the part before "@" is cut, however long it is.
        #expect(lines(of: "\(String(repeating: "long.", count: 20))end@b.co", width: 110 * scale, size) == 2)
    }

    @Test("a domain breaks only before a dot")
    func domainPieces() {
        #expect(ActionAddressText.pieces(of: "@example.co.uk") == ["@example", ".co", ".uk"])
        #expect(ActionAddressText.pieces(of: "@localhost") == ["@localhost"])
    }

    @Test("VoiceOver reads the whole address, also where the card cuts it")
    func voiceOverReadsTheWholeAddress() {
        assistive(true)
        defer { assistive(false) }
        for address in [Self.usual, Self.long] {
            for window in [CGFloat(330), 600] {
                let people = [ActionPerson(name: "Ola Sund", address: address)]
                let read = texts(of: form(window: window, .extraLarge, people))
                #expect(read.contains(address), "at \(window) pt VoiceOver reads \(read)")
            }
        }
    }

    @Test("an address is shown once only where the name is that address, letter for letter")
    func nameAndAddress() {
        assistive(true)
        defer { assistive(false) }
        for window in [CGFloat(330), 600] {
            func chip(_ name: String) -> some View {
                form(window: window, .medium, [ActionPerson(name: name, address: Self.usual)])
            }
            // Also where the card sets its two parts apart.
            for address in [Self.usual, Self.long] {
                let typed = [ActionPerson(name: address, address: address)]
                let once = texts(of: form(window: window, .extraLarge, typed))
                #expect(once.filter { $0 == address }.count == 1, "at \(window) pt VoiceOver reads \(once)")
            }
            // One letter or one capital is a difference: both show.
            for name in ["ola.sunb@example.com", "Ola.sund@example.com"] {
                let both = texts(of: chip(name))
                #expect(both.contains(name) && both.contains(Self.usual), "at \(window) pt VoiceOver reads \(both)")
                #expect(height(chip(name)) > height(chip(Self.usual)))
            }
        }
    }

    // MARK: - The accessibility tree

    /// SwiftUI builds its accessibility tree only while an assistive client asks for it. This says one does.
    private func assistive(_ on: Bool) {
        _ = NSApplication.shared.perform(
            NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: on as NSNumber,
            with: "AXEnhancedUserInterface" as NSString)
    }

    /// The labels and texts of a view in a window that is never shown.
    private func texts(of view: some View) -> [String] {
        let size = NSSize(width: 600, height: 600)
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
        return texts(under: host)
    }

    /// SwiftUI's own nodes answer the accessibility methods without declaring the protocol, so they are asked by name.
    private func texts(under object: NSObject) -> [String] {
        func ask(_ method: String) -> Any? {
            let selector = NSSelectorFromString(method)
            guard object.responds(to: selector) else { return nil }
            return object.perform(selector)?.takeUnretainedValue()
        }
        // One text per element, whichever it answers with.
        let own = ["accessibilityValue", "accessibilityLabel"].lazy
            .compactMap { ask($0) as? String }.first { !$0.isEmpty }
        let below = (ask("accessibilityChildren") as? [Any] ?? []).compactMap { $0 as? NSObject }
        return (own.map { [$0] } ?? []) + below.flatMap { texts(under: $0) }
    }
}
