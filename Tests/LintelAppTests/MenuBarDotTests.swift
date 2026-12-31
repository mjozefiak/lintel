import LintelKit
import Testing

@testable import LintelApp

/// One dot for two things (spec `2026-12-09-post-meeting-actions`, D10): an update that waits and actions that wait.
@MainActor
@Suite("The menu bar dot")
struct MenuBarDotTests {
    @Test func eitherShowsItAndNeitherTakesTheOthersAway() {
        var dot = MenuBarDot()
        #expect(!dot.isShown)
        dot.actionsWait = true
        #expect(dot.isShown)
        dot.updateWaits = true
        dot.actionsWait = false
        #expect(dot.isShown)
        dot.actionsWait = true
        dot.updateWaits = false
        #expect(dot.isShown)
        dot.actionsWait = false
        #expect(!dot.isShown)
    }

    /// Only the update has words of its own so far.
    @Test func theLabelSaysTheUpdate() {
        #expect(MenuBarDot().label == "Lintel")
        #expect(MenuBarDot(actionsWait: true).label == "Lintel")
        #expect(MenuBarDot(updateWaits: true, actionsWait: true).label.contains("Lintel"))
        #expect(MenuBarDot(updateWaits: true).label != MenuBarDot().label)
    }

    @Test func aPluginsContextReachesTheShell() throws {
        let test = try TestEnvironment()
        let asked = Asked()
        let context = test.environment.makeContext(
            for: AlphaPlugin.manifest, setMenuBarAttention: { asked.values.append($0) })
        context.setMenuBarAttention(.actionsWaiting)
        context.setMenuBarAttention(.none)
        #expect(asked.values == [.actionsWaiting, .none])
    }

    @MainActor private final class Asked {
        var values: [MenuBarAttention] = []
    }
}
