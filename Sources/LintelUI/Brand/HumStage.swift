import SwiftUI

/// One Hum at a time (spec `2026-12-23-hum-pills`, "One Hum at a time"): the pills on the screen right now, and
/// whether the welcome window is open. While there is a pill, Lintel's windows draw no Hum (`HumStageScope`); while
/// the welcome window is open, only that window does. Among several pills, the one that appeared last has it
/// (`HumPillScope`); the others draw their own sign in Hum's place.
///
/// Only the host of a pill reports here, from the `show()` and `hide()` of its panel, never from the life of a view:
/// a panel is kept while it is hidden. A host that does not report `pillLeft` takes Hum from the windows until Lintel
/// quits.
@MainActor @Observable
public final class HumStage {
    /// The app's stage. A test makes its own.
    public static let shared = HumStage()

    /// In the order they appeared, the newest last.
    private var pills: [ObjectIdentifier] = []

    public init() {}

    /// The welcome window that is open.
    private var welcome: ObjectIdentifier?

    /// A window may draw Hum: no pill is on the screen and the welcome window is closed.
    public var windowsMayDrawHum: Bool { pills.isEmpty && welcome == nil }

    /// The welcome window may draw Hum: no pill is on the screen.
    public var welcomeMayDrawHum: Bool { pills.isEmpty }

    /// The welcome window `owner` is open. Said again for the same one, it changes nothing.
    public func welcomeAppeared(_ owner: AnyObject) {
        let id = ObjectIdentifier(owner)
        if welcome != id { welcome = id }
    }

    /// The welcome window `owner` closed; also for one that was never open.
    public func welcomeLeft(_ owner: AnyObject) {
        if welcome == ObjectIdentifier(owner) { welcome = nil }
    }

    /// `pill` is on the screen. Said again for the same pill (a level update about 12 times a second), it changes
    /// nothing, so no window redraws and an older pill takes nothing from a newer one.
    public func pillAppeared(_ pill: AnyObject) {
        let id = ObjectIdentifier(pill)
        guard !pills.contains(id) else { return }
        pills.append(id)
    }

    /// `pill` is gone; also for one that was never on the screen.
    public func pillLeft(_ pill: AnyObject) {
        let id = ObjectIdentifier(pill)
        guard pills.contains(id) else { return }
        pills.removeAll { $0 == id }
    }

    /// `pill` draws Hum: it appeared last. A pill that is not on the screen is not held back, so one that renders
    /// before it reports, a gallery picture or a test draws Hum.
    func allowsHum(_ pill: ObjectIdentifier) -> Bool {
        pills.last == pill || !pills.contains(pill)
    }
}

/// The content of a pill: it has Hum only while no newer pill is on the screen (`lintelHumAllowed`, which
/// `LintelPill` answers with the pill's own sign). The host of a pill wraps its root in it and reports the same
/// `pill` to the stage.
public struct HumPillScope<Content: View>: View {
    private let stage: HumStage
    /// Not the object itself: the host holds this view.
    private let pill: ObjectIdentifier
    private let content: Content

    public init(_ stage: HumStage, pill: AnyObject, @ViewBuilder content: () -> Content) {
        self.stage = stage
        self.pill = ObjectIdentifier(pill)
        self.content = content()
    }

    public var body: some View {
        content.environment(\.lintelHumAllowed, stage.allowsHum(pill))
    }
}

/// The content of a window that has a Hum: it is drawn only while no pill is on the screen and, outside the welcome
/// window, while that window is closed (`lintelHumAllowed`; its place is kept, so nothing moves). The content is
/// built once, so a pill that comes or goes changes only that value.
public struct HumStageScope<Content: View>: View {
    private let stage: HumStage
    private let isWelcome: Bool
    private let content: Content

    /// - Parameter isWelcome: the content of the welcome window.
    public init(_ stage: HumStage, isWelcome: Bool = false, @ViewBuilder content: () -> Content) {
        self.stage = stage
        self.isWelcome = isWelcome
        self.content = content()
    }

    public var body: some View {
        content.environment(\.lintelHumAllowed, isWelcome ? stage.welcomeMayDrawHum : stage.windowsMayDrawHum)
    }
}
