import AppKit
import LintelUI
import SwiftUI

/// Says whether the view's window is on screen. Closing the main window only orders it out
/// (`isReleasedWhenClosed = false`): SwiftUI ends no `.task` and calls no `onDisappear` for that, so what runs only
/// while it can be seen has to ask the window.
struct StartWindowReader: NSViewRepresentable {
    /// Also "no" while other windows cover the whole window, by the rule of `OnScreenPlace`: for what counts only
    /// once the user could have seen it. The window says when it is uncovered again.
    var countsCover = false
    let changed: @MainActor (Bool) -> Void

    func makeNSView(context: Context) -> StartWindowReaderView {
        StartWindowReaderView(countsCover: countsCover, changed: changed)
    }

    func updateNSView(_ view: StartWindowReaderView, context: Context) { view.changed = changed }
}

final class StartWindowReaderView: NSView {
    var changed: @MainActor (Bool) -> Void
    private let countsCover: Bool
    private var visibility: NSKeyValueObservation?
    private var reported: Bool?

    init(countsCover: Bool, changed: @escaping @MainActor (Bool) -> Void) {
        self.countsCover = countsCover
        self.changed = changed
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        visibility = window?.observe(\.isVisible) { [weak self] _, _ in
            // AppKit orders windows on the main thread.
            MainActor.assumeIsolated { self?.schedule() }
        }
        if countsCover {
            let cover = NSWindow.didChangeOcclusionStateNotification
            NotificationCenter.default.removeObserver(self, name: cover, object: nil)
            if let window {
                NotificationCenter.default.addObserver(
                    self, selector: #selector(coverChanged), name: cover, object: window)
            }
        }
        schedule()
    }

    @objc private func coverChanged() { schedule() }

    /// Not during the view update that moved the view: the answer changes SwiftUI state.
    private func schedule() {
        Task { [weak self] in self?.report() }
    }

    private func report() {
        let isOpen = window.map { $0.isVisible && !$0.isMiniaturized } ?? false
        let onScreen = countsCover ? OnScreenPlace.isShown(self) : isOpen
        guard onScreen != reported else { return }
        reported = onScreen
        changed(onScreen)
    }
}
