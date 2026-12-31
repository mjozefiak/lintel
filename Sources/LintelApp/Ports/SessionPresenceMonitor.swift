import AppKit
import CoreGraphics
import Foundation
import LintelKit

/// Turns the system's sleep, lock and user-switch notifications into one answer: can the user see this session
/// (`WorkspaceClient.isUserAway`).
///
/// - Sleep and wake: `NSWorkspace.willSleepNotification` / `didWakeNotification`.
/// - Another user on screen: `sessionDidResignActiveNotification` / `sessionDidBecomeActiveNotification`.
/// - The screen lock has no public notification. `com.apple.screenIsLocked` / `screenIsUnlocked` are what apps use,
///   undocumented and free to change. They arrive only with `.deliverImmediately`: AppKit holds distributed
///   notifications back for an app that is not active, which Lintel never is. On a wake the lock is also read from
///   the session's dictionary (`CGSSessionScreenIsLocked`, also undocumented), so a wake with a password prompt is not
///   taken for the user being back. Should Apple remove them, a lock alone is no longer noticed; dictation then still
///   does not paste into the lock screen (another app is in front there, and Secure Event Input is on).
@MainActor
final class SessionPresenceMonitor: NSObject {
    private var asleep = false
    private var locked = false
    private var switchedOut = false
    private var reported = false
    private var handlers: [Int: @MainActor @Sendable (Bool) -> Void] = [:]
    private var nextHandler = 0
    private var tokens: [any NSObjectProtocol] = []
    private let readsLock: @MainActor () -> Bool

    static let lockedName = Notification.Name("com.apple.screenIsLocked")
    static let unlockedName = Notification.Name("com.apple.screenIsUnlocked")

    /// - Parameters:
    ///   - workspace: the workspace's own notification centre (sleep and session changes).
    ///   - distributed: where the lock notifications arrive; a test passes a plain centre.
    ///   - readsLock: whether the screen is locked right now.
    init(
        workspace: NotificationCenter = NSWorkspace.shared.notificationCenter,
        distributed: NotificationCenter = DistributedNotificationCenter.default(),
        readsLock: @escaping @MainActor () -> Bool = { SessionPresenceMonitor.screenIsLocked() }
    ) {
        self.readsLock = readsLock
        super.init()
        observe(NSWorkspace.willSleepNotification, on: workspace) { $0.asleep = true }
        observe(NSWorkspace.didWakeNotification, on: workspace) {
            $0.asleep = false
            $0.locked = $0.locked || $0.readsLock()
        }
        observe(NSWorkspace.sessionDidResignActiveNotification, on: workspace) { $0.switchedOut = true }
        observe(NSWorkspace.sessionDidBecomeActiveNotification, on: workspace) {
            $0.switchedOut = false
            $0.locked = $0.readsLock()
        }
        observeDistributed(Self.lockedName, on: distributed, selector: #selector(screenLocked))
        observeDistributed(Self.unlockedName, on: distributed, selector: #selector(screenUnlocked))
        locked = readsLock()
        reported = isAway
    }

    var isAway: Bool { asleep || locked || switchedOut }

    func observe(_ handler: @escaping @MainActor @Sendable (Bool) -> Void) -> UserAwayObservation {
        nextHandler += 1
        let id = nextHandler
        handlers[id] = handler
        return UserAwayObservation { [weak self] in _ = self?.handlers.removeValue(forKey: id) }
    }

    /// The lock state the session's dictionary reports; `false` when it cannot be read.
    static func screenIsLocked() -> Bool {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return session?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    // MARK: Notifications

    private func observe(
        _ name: Notification.Name, on center: NotificationCenter,
        change: @escaping @MainActor (SessionPresenceMonitor) -> Void
    ) {
        // On the main queue: posted there, the block runs before the post returns.
        tokens.append(
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    change(self)
                    self.report()
                }
            })
    }

    private func observeDistributed(_ name: Notification.Name, on center: NotificationCenter, selector: Selector) {
        if let center = center as? DistributedNotificationCenter {
            center.addObserver(
                self, selector: selector, name: name, object: nil, suspensionBehavior: .deliverImmediately)
        } else {
            center.addObserver(self, selector: selector, name: name, object: nil)
        }
    }

    /// Distributed notifications are delivered on the main thread.
    @objc private func screenLocked(_ notification: Notification) {
        locked = true
        report()
    }

    @objc private func screenUnlocked(_ notification: Notification) {
        // A screen that is unlocked belongs to a Mac that is awake, also when the wake was not heard.
        asleep = false
        locked = false
        report()
    }

    private func report() {
        let away = isAway
        guard away != reported else { return }
        reported = away
        for handler in handlers.values { handler(away) }
    }
}
