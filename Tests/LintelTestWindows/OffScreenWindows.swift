import AppKit

/// Windows for tests. They are never on a screen, they do not take the keyboard from another app, and what they
/// present stays invisible. A test that orders a window in or makes one key does it through these classes
/// (`TestWindowSourceTests` scans the test sources for that).
///
/// Views lay out, draw and take events as in any window, and `cacheDisplay` pictures are the same.
@MainActor
public enum OffScreen {
    /// The bottom-left corner of a test window: far from every screen.
    public static let origin = NSPoint(x: -20_000, y: -20_000)

    /// Makes `window` invisible: for a window AppKit places by itself, which may be on a screen.
    public static func hide(_ window: NSWindow) { window.alphaValue = 0 }

    /// Moves a window that would be on a screen off all of them.
    public static func keepOffScreen(_ window: NSWindow) {
        if NSScreen.screens.contains(where: { $0.frame.intersects(window.frame) }) {
            window.setFrameOrigin(origin)
        }
    }

    /// From the first call on, no popover animates in, and every popover and sheet is made invisible.
    public static func watchPresentations() { _ = PresentationWatcher.shared }

    /// What a test window gets before it is ordered in: off every screen, and invisible, because AppKit can still
    /// move it onto one later (it moves a window to show its sheet).
    public static func prepare(_ window: NSWindow) {
        watchPresentations()
        keepOffScreen(window)
        hide(window)
    }
}

/// AppKit puts sheets and popovers where it wants, and no subclass of a test's reaches their windows: a popover is
/// hidden once it is there, a sheet too when its parent is not one of the windows below.
@MainActor
private final class PresentationWatcher: NSObject {
    static let shared: PresentationWatcher = {
        let watcher = PresentationWatcher()
        watcher.observe()
        return watcher
    }()

    private func observe() {
        let center = NotificationCenter.default
        center.addObserver(
            self, selector: #selector(popoverWillShow), name: NSPopover.willShowNotification, object: nil)
        center.addObserver(
            self, selector: #selector(popoverDidShow), name: NSPopover.didShowNotification, object: nil)
        center.addObserver(
            self, selector: #selector(sheetWillBegin), name: NSWindow.willBeginSheetNotification, object: nil)
        center.addObserver(
            self, selector: #selector(windowDidBecomeKey), name: NSWindow.didBecomeKeyNotification, object: nil)
    }

    /// Logs a window the system made key. A test window that only says it is key is not one.
    @objc private func windowDidBecomeKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if let own = window as? any PretendsKey, !own.takesRealKeyboard { return }
        note("real key \(String(reflecting: type(of: window)))", window)
    }

    @objc private func popoverWillShow(_ notification: Notification) {
        (notification.object as? NSPopover)?.animates = false
    }

    @objc private func popoverDidShow(_ notification: Notification) {
        guard let window = (notification.object as? NSPopover)?.contentViewController?.view.window else { return }
        note("popover", window)
        OffScreen.hide(window)
    }

    @objc private func sheetWillBegin(_ notification: Notification) {
        guard let parent = notification.object as? NSWindow else { return }
        // The sheet is attached when the call that begins it returns. A run loop timer also fires in a nested loop.
        perform(#selector(hideSheets), with: parent, afterDelay: 0, inModes: [.common])
    }

    @objc private func hideSheets(_ parent: NSWindow) {
        for sheet in parent.sheets {
            note("sheet", sheet)
            OffScreen.hide(sheet)
        }
    }

    /// With `LINTEL_TEST_WINDOWS_LOG` set, prints what AppKit did with a window behind the helper's back.
    private func note(_ kind: String, _ window: NSWindow) {
        guard ProcessInfo.processInfo.environment["LINTEL_TEST_WINDOWS_LOG"] != nil else { return }
        let onScreen = NSScreen.screens.contains { $0.frame.intersects(window.frame) }
        print("test window: \(kind) frame=\(window.frame) alpha=\(window.alphaValue) onScreen=\(onScreen)")
    }
}

/// Which test window says it is key. The system is not asked.
@MainActor
private enum PretendKey {
    static weak var holder: NSWindow?
}

@MainActor
private protocol PretendsKey: NSWindow {
    var saysKey: Bool { get set }
    var takesRealKeyboard: Bool { get }
}

extension PretendsKey {
    fileprivate func takePretendKey() {
        guard canBecomeKey, !saysKey else { return }
        PretendKey.holder?.resignKey()
        saysKey = true
        PretendKey.holder = self
        // What AppKit calls on a window that became key: the notification and the first responder follow.
        becomeKey()
    }

    fileprivate func dropPretendKey() {
        if saysKey { resignKey() }
    }
}

/// An `NSWindow` that stays off every screen and is never seen.
open class OffScreenWindow: NSWindow, PretendsKey {
    /// `false`: `makeKey` makes this window say it is key, and the system is not asked. `true`: the real keyboard,
    /// taken from whatever app has it. Only for a test that cannot do without it; `TestWindowSourceTests` lists them.
    public var takesRealKeyboard = false
    fileprivate var saysKey = false

    /// A window over `controller`, for a `makeWindow` parameter of the app.
    public static func holding(_ controller: NSViewController) -> OffScreenWindow {
        let window = OffScreenWindow(contentViewController: controller)
        window.setFrameOrigin(OffScreen.origin)
        return window
    }

    /// Orders the window in.
    public func show() { orderFrontRegardless() }

    /// Orders the window in and makes it key.
    public func showAsKey() { makeKeyAndOrderFront(nil) }

    /// Makes the window key.
    public func takeKey() { makeKey() }

    override open var isKeyWindow: Bool { takesRealKeyboard ? super.isKeyWindow : saysKey }

    override open func makeKey() {
        if takesRealKeyboard { super.makeKey() } else { takePretendKey() }
    }

    override open func makeKeyAndOrderFront(_ sender: Any?) {
        OffScreen.prepare(self)
        if takesRealKeyboard {
            super.makeKeyAndOrderFront(sender)
        } else {
            orderFrontRegardless()
            takePretendKey()
        }
    }

    override open func resignKey() {
        saysKey = false
        super.resignKey()
    }

    override open func orderFront(_ sender: Any?) {
        OffScreen.prepare(self)
        super.orderFront(sender)
    }

    override open func orderFrontRegardless() {
        OffScreen.prepare(self)
        super.orderFrontRegardless()
    }

    override open func orderOut(_ sender: Any?) {
        dropPretendKey()
        super.orderOut(sender)
    }

    override open func close() {
        dropPretendKey()
        super.close()
    }

    /// AppKit moves a window with a title bar back onto a screen.
    override open func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    override open func center() { setFrameOrigin(OffScreen.origin) }

    override open func addChildWindow(_ childWin: NSWindow, ordered place: NSWindow.OrderingMode) {
        OffScreen.hide(childWin)
        super.addChildWindow(childWin, ordered: place)
    }

    override open func beginSheet(
        _ sheetWindow: NSWindow, completionHandler handler: ((NSApplication.ModalResponse) -> Void)? = nil
    ) {
        OffScreen.hide(sheetWindow)
        super.beginSheet(sheetWindow, completionHandler: handler)
    }

    override open func beginCriticalSheet(
        _ sheetWindow: NSWindow, completionHandler handler: ((NSApplication.ModalResponse) -> Void)? = nil
    ) {
        OffScreen.hide(sheetWindow)
        super.beginCriticalSheet(sheetWindow, completionHandler: handler)
    }
}

/// An `NSPanel` that stays off every screen; otherwise as `OffScreenWindow`.
open class OffScreenPanel: NSPanel, PretendsKey {
    public var takesRealKeyboard = false
    fileprivate var saysKey = false

    public func show() { orderFrontRegardless() }

    public func showAsKey() { makeKeyAndOrderFront(nil) }

    public func takeKey() { makeKey() }

    override open var isKeyWindow: Bool { takesRealKeyboard ? super.isKeyWindow : saysKey }

    override open func makeKey() {
        if takesRealKeyboard { super.makeKey() } else { takePretendKey() }
    }

    override open func makeKeyAndOrderFront(_ sender: Any?) {
        OffScreen.prepare(self)
        if takesRealKeyboard {
            super.makeKeyAndOrderFront(sender)
        } else {
            orderFrontRegardless()
            takePretendKey()
        }
    }

    override open func resignKey() {
        saysKey = false
        super.resignKey()
    }

    override open func orderFront(_ sender: Any?) {
        OffScreen.prepare(self)
        super.orderFront(sender)
    }

    override open func orderFrontRegardless() {
        OffScreen.prepare(self)
        super.orderFrontRegardless()
    }

    override open func orderOut(_ sender: Any?) {
        dropPretendKey()
        super.orderOut(sender)
    }

    override open func close() {
        dropPretendKey()
        super.close()
    }

    override open func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    override open func center() { setFrameOrigin(OffScreen.origin) }

    override open func addChildWindow(_ childWin: NSWindow, ordered place: NSWindow.OrderingMode) {
        OffScreen.hide(childWin)
        super.addChildWindow(childWin, ordered: place)
    }

    override open func beginSheet(
        _ sheetWindow: NSWindow, completionHandler handler: ((NSApplication.ModalResponse) -> Void)? = nil
    ) {
        OffScreen.hide(sheetWindow)
        super.beginSheet(sheetWindow, completionHandler: handler)
    }

    override open func beginCriticalSheet(
        _ sheetWindow: NSWindow, completionHandler handler: ((NSApplication.ModalResponse) -> Void)? = nil
    ) {
        OffScreen.hide(sheetWindow)
        super.beginCriticalSheet(sheetWindow, completionHandler: handler)
    }
}
