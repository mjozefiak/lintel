import AppKit
import LintelTestSupport
import SwiftUI
import Testing

@testable import LintelUI

/// `HumStage`: a window draws no Hum while a pill is on the screen. Every test has its own stage.
@MainActor @Suite struct HumStageTests {
    private final class Pill {}

    private final class Changes: @unchecked Sendable {
        var count = 0
    }

    private func changes(of stage: HumStage, during action: () -> Void) -> Int {
        let changes = Changes()
        withObservationTracking {
            _ = stage.windowsMayDrawHum
        } onChange: {
            changes.count += 1
        }
        action()
        return changes.count
    }

    @Test func aPillTakesHumFromTheWindowsUntilItLeaves() {
        let stage = HumStage()
        let pill = Pill()
        #expect(stage.windowsMayDrawHum)
        #expect(changes(of: stage) { stage.pillAppeared(pill) } == 1)
        #expect(!stage.windowsMayDrawHum)
        #expect(changes(of: stage) { stage.pillLeft(pill) } == 1)
        #expect(stage.windowsMayDrawHum)
    }

    @Test func aSecondShowOfTheSamePillChangesNothing() {
        let stage = HumStage()
        let pill = Pill()
        stage.pillAppeared(pill)
        #expect(changes(of: stage) { stage.pillAppeared(pill) } == 0)
        stage.pillLeft(pill)
        #expect(stage.windowsMayDrawHum, "one leave is enough after two shows")
    }

    @Test func leavingBeforeAppearingChangesNothing() {
        let stage = HumStage()
        let pill = Pill()
        #expect(changes(of: stage) { stage.pillLeft(pill) } == 0)
        #expect(stage.windowsMayDrawHum)
        stage.pillAppeared(pill)
        #expect(!stage.windowsMayDrawHum)
        stage.pillLeft(pill)
        stage.pillLeft(pill)
        #expect(stage.windowsMayDrawHum)
    }

    @Test func humStaysAwayWhileAnotherPillIsStillThere() {
        let stage = HumStage()
        let (first, second) = (Pill(), Pill())
        stage.pillAppeared(first)
        stage.pillAppeared(second)
        stage.pillLeft(first)
        #expect(!stage.windowsMayDrawHum)
        stage.pillLeft(second)
        #expect(stage.windowsMayDrawHum)
    }

    private func allows(_ stage: HumStage, _ pills: [Pill]) -> [Bool] {
        pills.map { stage.allowsHum(ObjectIdentifier($0)) }
    }

    @Test func thePillThatAppearedLastHasHumAndGivesItBack() {
        let stage = HumStage()
        let pills = [Pill(), Pill(), Pill()]
        for pill in pills { stage.pillAppeared(pill) }
        #expect(allows(stage, pills) == [false, false, true])
        // A level update of an older pill does not take Hum from a newer one.
        stage.pillAppeared(pills[0])
        #expect(allows(stage, pills) == [false, false, true])
        // One in the middle goes: nothing changes for the others.
        stage.pillLeft(pills[1])
        #expect(!stage.allowsHum(ObjectIdentifier(pills[0])))
        #expect(stage.allowsHum(ObjectIdentifier(pills[2])))
        stage.pillLeft(pills[2])
        #expect(stage.allowsHum(ObjectIdentifier(pills[0])))
    }

    @Test func aPillThatGoesAndComesBackIsTheNewest() {
        let stage = HumStage()
        let pills = [Pill(), Pill()]
        for pill in pills { stage.pillAppeared(pill) }
        stage.pillLeft(pills[0])
        stage.pillAppeared(pills[0])
        #expect(allows(stage, pills) == [true, false])
    }

    @Test func aPillThatIsNotOnTheScreenIsNotHeldBack() {
        let stage = HumStage()
        let (shown, hidden) = (Pill(), Pill())
        stage.pillAppeared(shown)
        #expect(stage.allowsHum(ObjectIdentifier(hidden)))
    }

    @Test func theOlderPillLosesItsHumWhileTheNewerOneIsThere() async {
        let stage = HumStage()
        let (older, newer) = (Pill(), Pill())
        stage.pillAppeared(older)
        let content = PillContent(glyph: .person, text: "Meeting", accessibilityLabel: "Meeting")
        let view = NSHostingView(rootView: HumPillScope(stage, pill: older) { LintelPill(content) })
        // Never ordered in, so a test run shows nothing.
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 60), styleMask: [.borderless], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view

        func settled(at count: Int) async -> Bool {
            await pollUntil("the pill has \(count) Hum", guard: .seconds(10)) {
                view.layoutSubtreeIfNeeded()
                return hums(in: view).count == count
            }
        }
        #expect(await settled(at: 1))
        stage.pillAppeared(newer)
        #expect(await settled(at: 0))
        stage.pillLeft(newer)
        #expect(await settled(at: 1))
        withExtendedLifetime(window) {}
    }

    @Test func theWelcomeWindowHasTheWindowsHumWhileItIsOpen() {
        let stage = HumStage()
        let (welcome, pill) = (Pill(), Pill())
        #expect(changes(of: stage) { stage.welcomeAppeared(welcome) } == 1)
        #expect(!stage.windowsMayDrawHum)
        #expect(stage.welcomeMayDrawHum)
        #expect(changes(of: stage) { stage.welcomeAppeared(welcome) } == 0)
        stage.pillAppeared(pill)
        #expect(!stage.welcomeMayDrawHum, "a pill takes Hum from the welcome window too")
        stage.pillLeft(pill)
        stage.welcomeLeft(pill)
        #expect(!stage.windowsMayDrawHum, "only the welcome window takes its own leave")
        stage.welcomeLeft(welcome)
        #expect(stage.windowsMayDrawHum)
    }

    @Test func withTheWelcomeOpenOnlyItsWindowDrawsHum() {
        let stage = HumStage()
        let welcome = Pill()
        stage.welcomeAppeared(welcome)
        let main = NSHostingView(rootView: HumStageScope(stage) { HumView(.idle, size: 84) })
        let greeting = NSHostingView(
            rootView: HumStageScope(stage, isWelcome: true) { HumView(.idle, size: 112) })
        // Never ordered in, so a test run shows nothing.
        let windows = [main, greeting].map { view in
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.borderless],
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = view
            view.layoutSubtreeIfNeeded()
            return window
        }
        #expect(hums(in: main).count == 0)
        #expect(hums(in: greeting).count == 1)
        #expect(main.fittingSize == NSSize(width: 84, height: 84), "Hum's place is kept")
        withExtendedLifetime(windows) {}
    }

    private func hums(in view: NSView) -> [HumLayerView] {
        view.subviews.flatMap { ($0 as? HumLayerView).map { [$0] } ?? hums(in: $0) }
    }

    @Test func humLeavesTheWindowForThePillAndComesBackAfterIt() async {
        let stage = HumStage()
        let pill = Pill()
        let view = NSHostingView(
            rootView: HumStageScope(stage) {
                VStack(spacing: 0) {
                    HumView(.idle, size: 84)
                    Color.black.frame(width: 10, height: 10)
                }
            })
        // Never ordered in, so a test run shows nothing.
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.borderless], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        let size = view.fittingSize
        #expect(hums(in: view).count == 1)

        func settled(at count: Int) async -> Bool {
            await pollUntil("the window has \(count) Hum", guard: .seconds(10)) {
                view.layoutSubtreeIfNeeded()
                return hums(in: view).count == count
            }
        }
        stage.pillAppeared(pill)
        #expect(await settled(at: 0))
        #expect(view.fittingSize == size, "Hum's place is kept")
        stage.pillLeft(pill)
        #expect(await settled(at: 1))
        withExtendedLifetime(window) {}
    }
}
