import AppKit
import LintelKit
import LintelUI
import SwiftUI
import Testing

@testable import LintelApp

/// The single column of the welcome window (spec `2026-12-23-settings-welcome`, "Welcome"): which pages have Hum,
/// and how the window keeps to the screen. No window is made.
@MainActor @Suite struct WelcomeColumnTests {
    @Test func onlyTheFirstPageAndTheLastHaveHum() {
        #expect(WelcomeColumnView.hum(for: WelcomePage(kind: .intro)) == .idle)
        #expect(WelcomeColumnView.hum(for: WelcomePage(kind: .done)) == .done(showsCheck: true))
        #expect(WelcomeColumnView.hum(for: WelcomePage(kind: .shortcut)) == nil)
        let step = OnboardingStep(id: "a", title: "Step", symbolName: "star") { AnyView(EmptyView()) }
        #expect(WelcomeColumnView.hum(for: WelcomePage(kind: .plugin(step))) == nil)
    }

    @Test func theWindowStaysOnTheScreen() {
        let visible = NSRect(x: 0, y: 80, width: 1280, height: 695)
        let inside = NSRect(x: 340, y: 200, width: 600, height: 420)
        #expect(OnboardingController.origin(of: inside, keptIn: visible) == inside.origin)
        // It grew downwards past the Dock.
        let below = NSRect(x: 340, y: -40, width: 600, height: 660)
        #expect(OnboardingController.origin(of: below, keptIn: visible) == NSPoint(x: 340, y: 80))
        // It reaches over the menu bar.
        let above = NSRect(x: 340, y: 300, width: 600, height: 600)
        #expect(OnboardingController.origin(of: above, keptIn: visible) == NSPoint(x: 340, y: 175))
        // Higher than the screen: the top, with the window's buttons, stays.
        let higher = NSRect(x: 340, y: 0, width: 600, height: 800)
        #expect(OnboardingController.origin(of: higher, keptIn: visible) == NSPoint(x: 340, y: -25))
    }

    @Test func aPageLeavesRoomForTheTitleBar() {
        let height = OnboardingController.maxPageHeight(visibleHeight: 700)
        #expect(height < 700)
        #expect(height > 640)
    }
}
