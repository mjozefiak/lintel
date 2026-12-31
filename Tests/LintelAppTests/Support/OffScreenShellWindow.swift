import AppKit
import LintelTestWindows

@testable import LintelApp

/// The app's `ShellWindow` for a `makeWindow` parameter: off every screen, as `OffScreenWindow`. It has a title bar,
/// so AppKit would move it back onto a screen. It never takes the keyboard: the app code under test may ask for it,
/// which the window only counts (`keyboardRequests`). It is minimised without a flight into the Dock.
final class OffScreenShellWindow: ShellWindow {
    private var isPutAway = false
    /// How often the window was asked to take the keyboard.
    private(set) var keyboardRequests = 0

    static func holding(_ controller: NSViewController) -> ShellWindow {
        let window = OffScreenShellWindow(contentViewController: controller)
        window.setFrameOrigin(OffScreen.origin)
        return window
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    override func center() { setFrameOrigin(OffScreen.origin) }

    override var isMiniaturized: Bool { isPutAway }

    override func miniaturize(_ sender: Any?) {
        orderOut(sender)
        isPutAway = true
    }

    override func orderFront(_ sender: Any?) {
        arrive()
        super.orderFront(sender)
    }

    override func orderFrontRegardless() {
        arrive()
        super.orderFrontRegardless()
    }

    override func makeKey() { keyboardRequests += 1 }

    override func makeKeyAndOrderFront(_ sender: Any?) {
        keyboardRequests += 1
        orderFrontRegardless()
    }

    override func addChildWindow(_ childWin: NSWindow, ordered place: NSWindow.OrderingMode) {
        OffScreen.hide(childWin)
        super.addChildWindow(childWin, ordered: place)
    }

    override func beginSheet(
        _ sheetWindow: NSWindow, completionHandler handler: ((NSApplication.ModalResponse) -> Void)? = nil
    ) {
        OffScreen.hide(sheetWindow)
        super.beginSheet(sheetWindow, completionHandler: handler)
    }

    override func beginCriticalSheet(
        _ sheetWindow: NSWindow, completionHandler handler: ((NSApplication.ModalResponse) -> Void)? = nil
    ) {
        OffScreen.hide(sheetWindow)
        super.beginCriticalSheet(sheetWindow, completionHandler: handler)
    }

    private func arrive() {
        isPutAway = false
        OffScreen.prepare(self)
    }
}
