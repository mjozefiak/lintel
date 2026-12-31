import AppKit
import LintelUI
import SwiftUI
import Testing

@testable import MeetingsPlugin

/// What the card draws, read from a window that is never shown.
@Suite("Meetings: the drawn actions card") @MainActor
struct MeetingActionsSettingsViewTests {
    /// Claude finds the actions, on a Mac that can run the model.
    private func claude(_ change: (inout MeetingActionsSettingsState) -> Void) -> MeetingActionsSettingsState {
        var state = MeetingActionsSettingsState()
        state.offers = .download
        state.writer = .claude
        change(&state)
        return state
    }

    @Test("at XL the orange sentence about the download is not smaller than the description above it")
    func theProblemIsNotSmallerThanTheDescription() throws {
        let elements = drawnElements(
            claude {
                $0.localModel = .downloadable
                $0.isChanging = true
                $0.downloadFailure = "Stopped."
            }, .extraLarge)
        // Both are one line, so their heights are the sizes of their type.
        let description = try #require(elements.first { $0.name == "Claude (for actions only)" })
        let problem = try #require(elements.first { $0.name == "Stopped." })
        #expect(problem.frame.height >= description.frame.height, "\(problem.frame) under \(description.frame)")
    }

    @Test(
        "with the model here and Claude chosen, Use This Mac is the only button, also with the choices left open",
        arguments: [false, true])
    func onlyUseThisMac(isChanging: Bool) {
        let buttons = buttonTitles(
            claude {
                $0.localModel = .installed
                $0.isChanging = isChanging
            })
        #expect(buttons == ["Use This Mac"])
    }

    @Test("with the model here and the user's server chosen, Change… still opens the other choices")
    func changeStaysForTheServer() {
        var state = claude { $0.localModel = .installed }
        state.writer = .server("127.0.0.1:11434")
        #expect(buttonTitles(state) == ["Change…", "Use This Mac"])
        state.isChanging = true
        #expect(buttonTitles(state) == ["Use Claude…", "Use This Mac", "Back"])
    }
}

private struct DrawnElement {
    let role: String
    let name: String
    let frame: NSRect
}

/// The buttons the card draws.
@MainActor func buttonTitles(_ state: MeetingActionsSettingsState) -> [String] {
    drawnElements(state, .medium).filter { $0.role == "AXButton" }.map(\.name)
}

/// The card at a text size, read the way VoiceOver does it.
@MainActor private func drawnElements(_ state: MeetingActionsSettingsState, _ textSize: TextSize) -> [DrawnElement] {
    _ = NSApplication.shared
    func assistive(_ on: Bool) {
        _ = NSApplication.shared.perform(
            NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: on as NSNumber,
            with: "AXEnhancedUserInterface" as NSString)
    }
    assistive(true)
    // Tall enough for the whole card: a row outside the window is not built.
    let size = NSSize(width: 700, height: 2_400)
    let card = SettingsPane { MeetingActionsSection(actions: MeetingActionsSettings(state: state)) }
    let host = NSHostingView(rootView: card.lintelTextSize(textSize))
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
        assistive(false)
    }
    // SwiftUI's own nodes answer these without declaring `NSAccessibilityProtocol`, so they are asked by name.
    func ask(_ object: NSObject, _ method: String) -> Any? {
        let selector = NSSelectorFromString(method)
        guard object.responds(to: selector) else { return nil }
        return object.perform(selector)?.takeUnretainedValue()
    }
    func frame(of object: NSObject) -> NSRect {
        let selector = NSSelectorFromString("accessibilityFrame")
        guard object.responds(to: selector) else { return .zero }
        typealias Function = @convention(c) (NSObject, Selector) -> NSRect
        return unsafeBitCast(object.method(for: selector), to: Function.self)(object, selector)
    }
    func collect(_ object: NSObject) -> [DrawnElement] {
        let children = (ask(object, "accessibilityChildren") as? [Any] ?? []).compactMap { $0 as? NSObject }
        let names = ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"]
            .compactMap { ask(object, $0) as? String }
        let own = names.first { !$0.isEmpty }.map {
            DrawnElement(role: ask(object, "accessibilityRole") as? String ?? "", name: $0, frame: frame(of: object))
        }
        return (own.map { [$0] } ?? []) + children.flatMap(collect)
    }
    return collect(host)
}
