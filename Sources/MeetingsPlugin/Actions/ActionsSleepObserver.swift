import AppKit

/// Hears that the Mac is going to sleep, on the thread that says so and before that call returns, so what the handler
/// voids is void before anything else happens. Exists only while the plugin is on and actions are released.
@MainActor final class ActionsSleepObserver {
    private let center: NotificationCenter
    private var token: (any NSObjectProtocol)?

    /// `center`: `NSWorkspace`'s own in the app (`MeetingsSystem.live`).
    init(center: NotificationCenter, _ willSleep: @escaping @Sendable () -> Void) {
        self.center = center
        token = center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: nil) { _ in
            willSleep()
        }
    }

    /// Stops observing; the handler is not called again.
    func stop() {
        if let token { center.removeObserver(token) }
        token = nil
    }
}
