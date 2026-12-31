import AppKit
import LintelKit
import LintelUI
import SwiftUI
import Testing

@testable import NotesPlugin

/// Where the box by a person's address goes when the chips wrap: never on a line with somebody else's chip unless its
/// own person is there too, or the address could be taken for the other one's (question 148 B).
@MainActor @Suite("The box wraps with its person", .serialized)
struct ActionAddressWrapTests {
    // MARK: - The row itself

    /// One child of the row: how wide it is where there is room, and whether it belongs to the one before it.
    private struct Child {
        var name: String
        var width: CGFloat
        var isKept = false
    }

    /// Where a child was put: its left edge and its line, counted from the top.
    private struct Spot: Equatable, CustomStringConvertible {
        var x: CGFloat
        var line: Int
        var description: String { "(x \(x), line \(line))" }
    }

    private struct Mark: NSViewRepresentable {
        let name: String

        func makeNSView(context: Context) -> NSView {
            let view = NSView()
            view.identifier = NSUserInterfaceItemIdentifier(name)
            return view
        }

        func updateNSView(_ view: NSView, context: Context) {}
    }

    private func row(_ children: [Child]) -> some View {
        WrappingRow(spacing: 6, lineSpacing: 6) {
            ForEach(children, id: \.name) { child in
                Mark(name: child.name)
                    // Narrower than it wants where the row is, as words that wrap are.
                    .frame(minWidth: 0, idealWidth: child.width, maxWidth: child.width)
                    .frame(height: 20)
                    .layoutValue(key: WrappingRow.KeptWithPrevious.self, value: child.isKept)
            }
        }
    }

    /// Every child of the row laid out in `width` pt, after checking that the row is as tall as what it placed.
    private func spots(_ children: [Child], width: CGFloat) -> [String: Spot] {
        let size = NSSize(width: width, height: 600)
        let host = NSHostingView(rootView: row(children).frame(width: width, height: 600, alignment: .topLeading))
        let window = offScreen(host, size)
        defer { close(window) }
        var frames: [String: CGRect] = [:]
        for view in views(NSView.self, in: host) {
            if let name = view.identifier?.rawValue, children.contains(where: { $0.name == name }) {
                frames[name] = view.convert(view.bounds, to: host)
            }
        }
        let measured = NSHostingController(rootView: row(children).frame(width: width))
            .sizeThatFits(in: CGSize(width: 10_000, height: 10_000))
        #expect(measured.height == frames.values.map(\.maxY).max(), "the row is as tall as what it places")
        let lines = Set(frames.values.map(\.minY)).sorted()
        return frames.mapValues { Spot(x: $0.minX, line: lines.firstIndex(of: $0.minY) ?? -1) }
    }

    private let box = Child(name: "box", width: 190, isKept: true)

    @Test("the person and their box go to the next line together, and who follows may stand after them")
    func wrapTogether() {
        let ola = Child(name: "Ola", width: 150)
        let marek = Child(name: "Marek", width: 70)
        let kasia = Child(name: "Kasia", width: 60)
        let add = Child(name: "add", width: 130)
        // Marek would fit beside Ola; Marek and the box do not.
        #expect(
            spots([ola, marek, box, kasia, add], width: 340) == [
                "Ola": Spot(x: 0, line: 0), "Marek": Spot(x: 0, line: 1), "box": Spot(x: 76, line: 1),
                "Kasia": Spot(x: 272, line: 1), "add": Spot(x: 0, line: 2),
            ])
    }

    @Test("the box by the last person takes them with it")
    func byTheLast() {
        let ola = Child(name: "Ola", width: 80)
        let marek = Child(name: "Marek", width: 70)
        let add = Child(name: "add", width: 130)
        #expect(
            spots([ola, marek, box, add], width: 300) == [
                "Ola": Spot(x: 0, line: 0), "Marek": Spot(x: 0, line: 1), "box": Spot(x: 76, line: 1),
                "add": Spot(x: 0, line: 2),
            ])
    }

    @Test(
        "a name too long to share any line with the box has it underneath, and who follows starts a new line",
        // Wider than the row, so its words wrap; and narrower than the row, but not with the box.
        arguments: [CGFloat(400), 250])
    func longName(width: CGFloat) {
        let ola = Child(name: "Ola", width: 30)
        let long = Child(name: "long", width: width)
        // Short enough for the line of the box.
        let kasia = Child(name: "Kasia", width: 60)
        #expect(
            spots([ola, long, box, kasia], width: 300) == [
                "Ola": Spot(x: 0, line: 0), "long": Spot(x: 0, line: 1), "box": Spot(x: 0, line: 2),
                "Kasia": Spot(x: 0, line: 3),
            ])
        #expect(
            spots([long, box, kasia], width: 300) == [
                "long": Spot(x: 0, line: 0), "box": Spot(x: 0, line: 1), "Kasia": Spot(x: 0, line: 2),
            ])
    }

    @Test("where everything fits one line, nothing moves")
    func oneLine() {
        let children = [
            Child(name: "Ola", width: 150), Child(name: "Marek", width: 70), box, Child(name: "Kasia", width: 60),
        ]
        #expect(
            spots(children, width: 600) == [
                "Ola": Spot(x: 0, line: 0), "Marek": Spot(x: 156, line: 0), "box": Spot(x: 232, line: 0),
                "Kasia": Spot(x: 428, line: 0),
            ])
        // Exactly as wide as the person and the box: they still share the line.
        #expect(
            spots([Child(name: "Marek", width: 70), box], width: 266) == [
                "Marek": Spot(x: 0, line: 0), "box": Spot(x: 76, line: 0),
            ])
    }

    // MARK: - The field of a card

    private static let long = "Aleksandra Wiśniewska-Kowalczyk z działu zakupów"

    /// The field of a mail's "To" or an event's guests as wide as a card of a window `window` pt wide leaves it.
    private func form(_ kind: ActionKind, window: CGFloat, _ size: TextSize, _ people: [ActionPerson]) -> some View {
        let id = kind == .mail ? "to" : "guests"
        let item = ActionsFixtures.item(
            "wrap", kind: kind, connector: "google", title: "Recap", quote: "Recap.", speaker: ActionsFixtures.you,
            fields: [ActionsFixtures.field(id, "To", "Do", .people, .people(people), required: true)], via: "Sends.")
        let presentation = ActionCardPresentation(item, ActionsFixtures.mailContext())
        return ActionFieldsForm(presentation: presentation, handlers: ActionCardHandlers())
            .lintelTextSize(size)
            .frame(width: window - 32 - 2 * LintelSpacing.l * size.scale)
    }

    @Test(
        "in a card of any width the box stands after its person, or under them with their line to itself",
        arguments: [ActionKind.mail, .event], [TextSize.medium, .extraLarge])
    func inTheCard(kind: ActionKind, size: TextSize) throws {
        assistive(true)
        defer { assistive(false) }
        let ola = ActionPerson(name: "Ola", address: "ola.sund@example.com")
        let lists = [
            [ola, ActionPerson(name: "Marek"), ActionPerson(name: "Kasia")],
            [ola, ActionPerson(name: Self.long), ActionPerson(name: "Kasia")],
        ]
        for people in lists {
            var beside = 0
            var under = 0
            for window in stride(from: CGFloat(330), through: 1_200, by: 10) {
                let host = NSHostingView(rootView: form(kind, window: window, size, people))
                let panel = offScreen(host, NSSize(width: 1_200, height: 900))
                defer { close(panel) }
                let field = try #require(
                    views(NSTextField.self, in: host).first {
                        $0.placeholderString == ActionStrings.fieldEnterAddress
                    })
                let box = panel.convertToScreen(field.convert(field.bounds, to: nil))
                let read = elements(under: host)
                let owner = try #require(read.first { $0.name == people[1].name }).frame
                let kasia = try #require(read.first { $0.name == "Kasia" }).frame
                let others = [try #require(read.first { $0.name == "Ola" }).frame, kasia]
                let at = "\(people[1].name), \(window) pt: the box \(box), its person \(owner), Kasia \(kasia)"
                if sameLine(owner, box) {
                    beside += 1
                    #expect(owner.maxX <= box.minX, "\(at)")
                } else {
                    under += 1
                    // Screen coordinates: up is more. The box is straight under its person, and Kasia under the box.
                    #expect(box.maxY <= owner.minY + 1 && abs(box.minX - owner.minX) <= 3, "\(at)")
                    #expect(others.allSatisfy { !sameLine($0, box) }, "\(at)")
                    #expect(kasia.maxY <= box.minY + 1, "\(at)")
                }
            }
            // Both ways were looked at.
            #expect(beside > 0 && under > 0, "\(people[1].name): \(beside) beside, \(under) under")
        }
    }

    private func sameLine(_ one: CGRect, _ other: CGRect) -> Bool {
        min(one.maxY, other.maxY) - max(one.minY, other.minY) > 4
    }

    // MARK: - The words of the closed card

    @Test("the count of people without an address does not end a line alone, in both languages")
    func countKeepsItsWords() throws {
        var root = URL(filePath: #filePath)
        for _ in 0..<4 { root.deleteLastPathComponent() }
        let data = try Data(contentsOf: root.appending(path: "Resources/Localizable.xcstrings"))
        let catalog = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try #require(catalog["strings"] as? [String: Any])
        let entry = try #require(strings["actions.mail.withoutAddress"] as? [String: Any])
        let localizations = try #require(entry["localizations"] as? [String: Any])
        for language in ["en", "pl"] {
            let unit = (localizations[language] as? [String: Any])?["stringUnit"] as? [String: Any]
            let value = try #require(unit?["value"] as? String)
            // A non-breaking space after the number.
            #expect(value.contains("(%2$lld\u{a0}"), "\(language): \(value)")
        }
    }

    // MARK: - A window off the screen

    private func offScreen(_ host: NSView, _ size: NSSize) -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        return window
    }

    private func close(_ window: NSWindow) {
        window.contentView = nil
        window.close()
    }

    private func views<View: NSView>(_ type: View.Type, in view: NSView) -> [View] {
        ((view as? View).map { [$0] } ?? []) + view.subviews.flatMap { views(type, in: $0) }
    }

    /// SwiftUI builds its accessibility tree only while an assistive client asks for it. This says one does.
    private func assistive(_ on: Bool) {
        _ = NSApplication.shared.perform(
            NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: on as NSNumber,
            with: "AXEnhancedUserInterface" as NSString)
    }

    /// Every element of a view with what it is called and where it is on the screen.
    private func elements(under object: NSObject) -> [(name: String, frame: CGRect)] {
        func ask(_ method: String) -> Any? {
            let selector = NSSelectorFromString(method)
            guard object.responds(to: selector) else { return nil }
            return object.perform(selector)?.takeUnretainedValue()
        }
        let name = ["accessibilityValue", "accessibilityLabel"].lazy
            .compactMap { ask($0) as? String }.first { !$0.isEmpty }
        var found: [(name: String, frame: CGRect)] = []
        if let name, object.responds(to: NSSelectorFromString("accessibilityFrame")),
            let frame = object.value(forKey: "accessibilityFrame") as? NSValue
        {
            found.append((name, frame.rectValue))
        }
        let below = (ask("accessibilityChildren") as? [Any] ?? []).compactMap { $0 as? NSObject }
        return found + below.flatMap { elements(under: $0) }
    }
}
