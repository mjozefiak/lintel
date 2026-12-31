import AppKit
import LintelTestSupport
import SwiftUI
import Testing

@testable import LintelUI

/// One element of a window's accessibility tree. SwiftUI's own nodes answer the accessibility methods without
/// declaring `NSAccessibilityProtocol`, so they are asked by name.
@MainActor private struct Element {
    let object: NSObject

    private func ask(_ method: String) -> Any? {
        let selector = NSSelectorFromString(method)
        guard object.responds(to: selector) else { return nil }
        return object.perform(selector)?.takeUnretainedValue()
    }

    var role: String? { ask("accessibilityRole") as? String }
    var value: Any? { ask("accessibilityValue") }
    /// The label, the title or the text, whichever the element has.
    var names: [String] {
        ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"].compactMap { ask($0) as? String }
    }

    /// Not through `ask`: the method answers with a `Bool`, not with an object.
    /// The name a client reads: the label, or the text of the title element.
    var name: String? {
        if let label = ask("accessibilityLabel") as? String, !label.isEmpty { return label }
        return (ask("accessibilityTitleUIElement") as? NSObject).flatMap { Element(object: $0).value as? String }
    }

    /// Whether a client is offered the press.
    var offersPress: Bool {
        let check = NSSelectorFromString("isAccessibilitySelectorAllowed:")
        guard object.responds(to: check) else { return false }
        typealias Function = @convention(c) (NSObject, Selector, Selector) -> Bool
        let function = unsafeBitCast(object.method(for: check), to: Function.self)
        return function(object, check, NSSelectorFromString("accessibilityPerformPress"))
    }

    func press() {
        let selector = NSSelectorFromString("accessibilityPerformPress")
        if object.responds(to: selector) { _ = object.perform(selector) }
    }

    var andBelow: [Element] {
        let children = ask("accessibilityChildren") as? [Any] ?? []
        return [self] + children.compactMap { $0 as? NSObject }.flatMap { Element(object: $0).andBelow }
    }
}

/// SwiftUI builds its accessibility tree only while an assistive client asks for it. This says one does, the way
/// VoiceOver does, for as long as `body` runs.
@MainActor private func withAccessibility<T>(_ body: @MainActor () async throws -> T) async rethrows -> T {
    func set(_ on: Bool) {
        _ = NSApplication.shared.perform(
            NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: on as NSNumber,
            with: "AXEnhancedUserInterface" as NSString)
    }
    set(true)
    defer { set(false) }
    return try await body()
}

@MainActor @Suite("Settings form accessibility", .serialized)
struct SettingsFormAccessibilityTests {
    private func window(_ view: some View) -> (NSWindow, NSHostingView<AnyView>) {
        _ = NSApplication.shared
        let size = NSSize(width: 660, height: 500)
        let host = NSHostingView(rootView: AnyView(view.frame(width: size.width, height: size.height)))
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        return (window, host)
    }

    private func close(_ window: NSWindow) {
        window.contentView = nil
        window.close()
    }

    private struct HeaderWithControls: View {
        var body: some View {
            Form {
                Section {
                    Text(verbatim: "row")
                } header: {
                    Text(verbatim: "Title").settingsSectionHeader()
                    TextField(text: .constant("needle")) { Text(verbatim: "Search") }.labelsHidden()
                    Button("Add") {}
                }
            }
            .formStyle(LintelFormStyle())
        }
    }

    /// A header may hold a search field or buttons (the vocabulary): only its title is a heading.
    @Test func onlyTheTitleOfAHeaderIsAHeading() async throws {
        try await withAccessibility {
            let (window, host) = window(HeaderWithControls())
            defer { close(window) }
            var elements: [Element] = []
            await pollUntil("the form's accessibility tree") {
                elements = Element(object: host).andBelow
                return elements.count > 3
            }
            @MainActor func roles(_ name: String) -> [String] {
                elements.filter { $0.names.contains(name) }.compactMap { $0.role }
            }
            #expect(roles("Title") == ["AXHeading"])
            #expect(roles("needle") == ["AXTextField"])
            #expect(roles("Add") == ["AXButton"])
        }
    }

    private nonisolated final class Pressed: @unchecked Sendable {
        var isOn = false
        var presses = 0
    }

    private struct SwitchAndButton: View {
        let pressed: Pressed
        @State private var isOn = false

        var body: some View {
            Form {
                Section {
                    Toggle(isOn: $isOn) { Text(verbatim: "Keep a history") }
                        .onChange(of: isOn) { pressed.isOn = isOn }
                    LabeledContent {
                        Button("Export") { pressed.presses += 1 }
                    } label: {
                        Text(verbatim: "Notes")
                    }
                }
            }
            .formStyle(LintelFormStyle())
        }
    }

    /// VoiceOver, Voice Control and Switch Control press a row's switch and button by their names (#289: a switch with
    /// a hidden label had no press action).
    @Test func aSwitchAndAButtonOfARowAnswerToAPress() async throws {
        let pressed = Pressed()
        try await withAccessibility {
            let (window, host) = window(SwitchAndButton(pressed: pressed))
            defer { close(window) }
            var elements: [Element] = []
            await pollUntil("the switch and the button in the accessibility tree") {
                elements = Element(object: host).andBelow
                return elements.contains { $0.role == "AXButton" } && elements.contains { $0.role == "AXCheckBox" }
            }
            let toggle = try #require(elements.first { $0.role == "AXCheckBox" })
            #expect(toggle.name == "Keep a history")
            #expect(toggle.offersPress)
            #expect(toggle.value as? Int == 0)
            toggle.press()
            await pollUntil("the switch to turn on") {
                host.layoutSubtreeIfNeeded()
                return pressed.isOn
            }
            #expect(Element(object: host).andBelow.first { $0.role == "AXCheckBox" }?.value as? Int == 1)

            let button = try #require(elements.first { $0.role == "AXButton" })
            #expect(button.name == "Export")
            #expect(button.offersPress)
            button.press()
            await pollUntil("the button to act") { pressed.presses == 1 }
        }
    }
}
