import AppKit
import SwiftUI
import Testing

@testable import LintelUI

/// `lintelHumAllowed`: where Hum may not be drawn, it keeps its place and nothing of it is left to animate.
@MainActor @Suite struct HumAllowedTests {
    private func hosted(allowed: Bool?) -> (NSHostingView<AnyView>, NSWindow) {
        let stack = VStack(spacing: 0) {
            HumView(.idle, size: 84)
            Color.black.frame(width: 10, height: 10)
        }
        let view = NSHostingView(
            rootView: allowed.map { AnyView(stack.environment(\.lintelHumAllowed, $0)) } ?? AnyView(stack))
        // Never ordered in, so a test run shows nothing.
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.borderless], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        return (view, window)
    }

    private func layers(in view: NSView) -> [HumLayerView] {
        view.subviews.flatMap { ($0 as? HumLayerView).map { [$0] } ?? layers(in: $0) }
    }

    @Test func aHumThatIsNotAllowedKeepsItsPlaceAndDrawsNothing() {
        let (unset, first) = hosted(allowed: nil)
        let (allowed, second) = hosted(allowed: true)
        let (hidden, third) = hosted(allowed: false)
        #expect(layers(in: unset).count == 1, "allowed unless someone says no")
        #expect(layers(in: allowed).count == 1)
        #expect(layers(in: hidden).isEmpty)
        #expect(allowed.fittingSize == CGSize(width: 84, height: 94))
        #expect(hidden.fittingSize == allowed.fittingSize)
        withExtendedLifetime((first, second, third)) {}
    }
}
