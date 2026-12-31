import AppKit
import LintelKit
import LintelTestSupport
import LintelTestWindows
import LintelUI
import SwiftUI
import Testing

@testable import MeetingsPlugin

/// "Open Settings" of a meeting's Actions tab ends on the Actions card: the card carries the name the shell asks for
/// (the shell's side is `SettingsAnchorScrollTests`).
@MainActor
@Suite("Meetings: the Actions card answers the route to it", .serialized)
struct MeetingActionsAnchorTests {
    @Test func theCardTakesTheScrollTarget() async throws {
        let rig = try ActionsCardRig()
        let target = SettingsScrollTarget()
        target.name = WorkspaceRoute.Kind.showActionsSettings
        let size = NSSize(width: 700, height: 300)
        let panel = OffScreenPanel(
            contentRect: NSRect(origin: NSPoint(x: -10_000, y: -10_000), size: size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        panel.contentView = NSHostingView(
            rootView: ScrollView {
                SettingsPane { MeetingActionsSection(actions: rig.model.card) }
                    .environment(\.lintelSettingsScrollTarget, target)
            }.frame(width: size.width, height: size.height))
        panel.show()
        await pollUntil("the card to take the target") { target.name == nil }
        #expect(target.name == nil)
    }

    /// The whole page, put together from its row views (LIN-147), still holds the card the Actions tab asks for.
    @Test func theWholePaneStillBringsTheCardIntoView() async throws {
        let rig = try SettingsRig()
        let actions = try ActionsCardRig()
        let target = SettingsScrollTarget()
        target.name = WorkspaceRoute.Kind.showActionsSettings
        let size = NSSize(width: 700, height: 300)
        let panel = OffScreenPanel(
            contentRect: NSRect(origin: NSPoint(x: -10_000, y: -10_000), size: size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        panel.contentView = NSHostingView(
            rootView: ScrollView {
                MeetingsSettingsPane(model: rig.model, recorder: nil, isActive: false, actions: actions.model)
                    .environment(\.lintelSettingsScrollTarget, target)
            }.frame(width: size.width, height: size.height))
        panel.show()
        await pollUntil("the card to take the target") { target.name == nil }
        #expect(target.name == nil)
    }
}
