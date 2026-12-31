import AppKit
import SwiftUI
import Testing

@testable import LintelUI

/// Whether the place that says something is on screen. Every doubt answers no. No window here is ever shown.
@MainActor
@Suite struct OnScreenPlaceTests {
    @Test func onlyAShownUncoveredWindowCounts() {
        func shown(
            visible: Bool = true, miniaturised: Bool = false, occlusion: NSWindow.OcclusionState = .visible,
            hidden: Bool = false
        ) -> Bool {
            OnScreenPlace.isShown(visible: visible, miniaturised: miniaturised, occlusion: occlusion, hidden: hidden)
        }
        #expect(shown())
        #expect(!shown(visible: false))
        #expect(!shown(miniaturised: true))
        #expect(!shown(occlusion: []))
        #expect(!shown(hidden: true))
    }

    @Test func aPlaceNothingMarkedOrInAClosedWindowIsNotOnScreen() {
        let place = OnScreenPlace()
        #expect(!place.isOnScreen)

        let window = NSWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 100, height: 100), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Color.clear.background(OnScreenMarker(place)))
        window.contentView?.layoutSubtreeIfNeeded()
        defer {
            window.contentView = nil
            window.close()
        }
        #expect(place.view?.window === window)
        #expect(!place.isOnScreen)
    }
}
