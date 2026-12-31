import AppKit
import LintelTestSupport
import SwiftUI
import Testing

/// One element of a window's accessibility tree. SwiftUI's own nodes answer the accessibility methods without
/// declaring `NSAccessibilityProtocol`, so they are asked by name.
struct ProbeElement {
    let object: NSObject

    private func ask(_ method: String) -> Any? {
        let selector = NSSelectorFromString(method)
        guard object.responds(to: selector) else { return nil }
        return object.perform(selector)?.takeUnretainedValue()
    }

    var role: String? { ask("accessibilityRole") as? String }
    var identifier: String? { ask("accessibilityIdentifier") as? String }
    var value: String? { ask("accessibilityValue") as? String }

    /// The label, the title, the text, or the text of the title element: whichever a client would read.
    var name: String? {
        for method in ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"] {
            if let text = ask(method) as? String, !text.isEmpty { return text }
        }
        return (ask("accessibilityTitleUIElement") as? NSObject).flatMap { ProbeElement(object: $0).name }
    }

    /// Whether a client is offered the press. Not through `ask`: the method answers with a `Bool`.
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

    var andBelow: [ProbeElement] {
        let children = ask("accessibilityChildren") as? [Any] ?? []
        return [self] + children.compactMap { $0 as? NSObject }.flatMap { ProbeElement(object: $0).andBelow }
    }
}

/// What one element said while its window was open. A name that comes from a neighbouring text (a switch's) is gone
/// once the window closes, so nothing is asked later.
struct ProbeReading {
    let role: String?
    let name: String?
    let identifier: String?
    let offersPress: Bool
}

/// What a settings pane offers to VoiceOver, Voice Control and Switch Control.
struct PaneAccessibility {
    /// The roles a person presses.
    static let pressedRoles: Set<String> = ["AXButton", "AXCheckBox", "AXPopUpButton", "AXMenuButton"]

    let elements: [ProbeReading]

    /// Every name an element says: titles, help lines, values and the names of the controls.
    var names: [String] { elements.compactMap(\.name) }

    /// The names of the switches, buttons and menus.
    var pressable: [String] {
        elements.filter { Self.pressedRoles.contains($0.role ?? "") }.compactMap(\.name)
    }

    /// The switches, buttons and menus that have no name or no press, as "role name".
    var broken: [String] {
        elements.filter { Self.pressedRoles.contains($0.role ?? "") && ($0.name == nil || !$0.offersPress) }
            .map { "\($0.role ?? "?") \($0.name ?? "<no name>")" }
    }

    var headings: [String] { elements.filter { $0.role == "AXHeading" }.compactMap(\.name) }

    /// How many windows are being read now: the last one to finish says that no client is left.
    private static var readers = 0

    /// Draws `pane` off screen, `width` wide, and reads its tree once `ready` accepts it. SwiftUI builds the tree
    /// only while an assistive client asks for it, so this says one does.
    ///
    /// - Parameter opensFolds: presses every collapsed section line first ("Advanced"), so its rows are read too.
    static func read(
        _ pane: some View, width: CGFloat = 660, height: CGFloat = 1_400, opensFolds: Bool = false,
        ready: @escaping @MainActor (PaneAccessibility) -> Bool
    ) async -> PaneAccessibility {
        func enhanced(_ on: Bool) {
            _ = NSApplication.shared.perform(
                NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: on as NSNumber,
                with: "AXEnhancedUserInterface" as NSString)
        }
        _ = NSApplication.shared
        readers += 1
        enhanced(true)
        defer {
            readers -= 1
            if readers == 0 { enhanced(false) }
        }
        let size = NSSize(width: width, height: height)
        let host = NSHostingView(rootView: AnyView(pane.frame(width: width, height: height, alignment: .top)))
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        defer {
            window.contentView = nil
            window.close()
        }
        var pressed: Set<ObjectIdentifier> = []
        var read = PaneAccessibility(elements: [])
        await pollUntil("the pane's accessibility tree") {
            // Another reader may have said meanwhile that its client is gone.
            enhanced(true)
            host.layoutSubtreeIfNeeded()
            let elements = ProbeElement(object: host).andBelow
            if opensFolds {
                let folded = elements.filter { $0.identifier == "settings.disclosure" && $0.value == "Collapsed" }
                if !folded.isEmpty {
                    for line in folded where pressed.insert(ObjectIdentifier(line.object)).inserted {
                        line.press()
                    }
                    return false
                }
            }
            read = PaneAccessibility(
                elements: elements.map {
                    ProbeReading(
                        role: $0.role, name: $0.name, identifier: $0.identifier, offersPress: $0.offersPress)
                })
            return ready(read)
        }
        return read
    }
}
